import Foundation

// MARK: - 本地语音模型目录与官方 SHA-256 强校验清单

/// 单个模型文件的精确描述（相对路径 + 期望字节数 + 官方 SHA-256 摘要）。
public struct LocalVoiceModelFileSpec: Codable, Hashable, Sendable {
    public let relativePath: String
    public let expectedBytes: Int64
    /// 小写 64 位十六进制 SHA-256；非空时下载与本地导入均强制校验，不匹配立即删文件报错。
    public let expectedSHA256: String?
    public let isRequired: Bool

    public init(
        relativePath: String,
        expectedBytes: Int64,
        expectedSHA256: String?,
        isRequired: Bool = true
    ) {
        self.relativePath = relativePath
        self.expectedBytes = max(0, expectedBytes)
        self.expectedSHA256 = expectedSHA256?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.isRequired = isRequired
    }

    /// 展示用文件名（保留 `.mlmodelc` 所属子包名以便进度提示清晰）。
    public var displayFilename: String {
        let parts = relativePath.split(separator: "/")
        if parts.count >= 2 {
            return "\(parts.first!)/\(parts.last!)"
        }
        return relativePath
    }
}

/// 单个模型下载镜像源描述。
public struct LocalVoiceModelMirror: Codable, Hashable, Sendable {
    public let label: String
    public let baseURL: String
    public let requiresHFToken: Bool
    public let isOfficial: Bool

    public init(
        label: String,
        baseURL: String,
        requiresHFToken: Bool,
        isOfficial: Bool
    ) {
        self.label = label
        var normalized = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !normalized.isEmpty && !normalized.hasSuffix("/") {
            normalized.append("/")
        }
        self.baseURL = normalized
        self.requiresHFToken = requiresHFToken
        self.isOfficial = isOfficial
    }

    /// 拼接目标文件的完整下载 URL（自动编码嵌套路径分段）。
    public func fileURL(for relativePath: String) -> URL? {
        guard !baseURL.isEmpty, var root = URL(string: baseURL) else { return nil }
        for segment in relativePath.split(separator: "/") {
            root.appendPathComponent(String(segment))
        }
        return root
    }
}

/// 单个可管理本地语音模型的完整元数据与校验清单。
public struct LocalVoiceModelDescriptor: Identifiable, Hashable, Sendable {
    public let id: LocalVoiceModelID
    public let kind: LocalVoiceModelKind
    public let displayName: String
    public let versionTag: String
    public let summary: String
    public let licenseSummary: String
    public let storageSubdirectory: String
    public let files: [LocalVoiceModelFileSpec]
    public let officialSource: LocalVoiceModelMirror
    public let publicMirrors: [LocalVoiceModelMirror]
    /// 删除模型时需同步清理的运行时派生缓存文件后缀（如 NeuTTS 的 `.neutts-tiles` / `.neutts-sme`）。
    public let auxiliaryCacheSuffixes: [String]

    public init(
        id: LocalVoiceModelID,
        kind: LocalVoiceModelKind,
        displayName: String,
        versionTag: String,
        summary: String,
        licenseSummary: String,
        storageSubdirectory: String,
        files: [LocalVoiceModelFileSpec],
        officialSource: LocalVoiceModelMirror,
        publicMirrors: [LocalVoiceModelMirror],
        auxiliaryCacheSuffixes: [String] = []
    ) {
        self.id = id
        self.kind = kind
        self.displayName = displayName
        self.versionTag = versionTag
        self.summary = summary
        self.licenseSummary = licenseSummary
        self.storageSubdirectory = storageSubdirectory
        self.files = files
        self.officialSource = officialSource
        self.publicMirrors = publicMirrors
        self.auxiliaryCacheSuffixes = auxiliaryCacheSuffixes
    }

    public var totalExpectedBytes: Int64 {
        files.reduce(0) { $0 + $1.expectedBytes }
    }

    public var requiredFiles: [LocalVoiceModelFileSpec] {
        files.filter(\.isRequired)
    }

    /// 面向 UI 展示的精确十进制 MB 容量描述（如 `78.5 MB` / `239.5 MB`）。
    public var formattedSizeMB: String {
        let mb = Double(totalExpectedBytes) / 1_000_000.0
        if mb >= 100 {
            return String(format: "%.1f MB", mb)
        }
        return String(format: "%.2f MB", mb)
    }

    /// 面向 UI 展示的二进制 MiB 容量描述（如 `74.9 MiB` / `228.5 MiB`）。
    public var formattedSizeMiB: String {
        let mib = Double(totalExpectedBytes) / 1_048_576.0
        return String(format: "%.2f MiB", mib)
    }

    /// 提取顶层需删除的路径条目（对 `.mlmodelc/...` 返回顶层 `.mlmodelc` 目录，普通文件返回文件名）。
    public var topLevelOwnedEntries: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for file in files {
            let first = file.relativePath.split(separator: "/").first.map(String.init) ?? file.relativePath
            if seen.insert(first).inserted {
                result.append(first)
            }
        }
        return result
    }
}

// MARK: - 官方已核实模型目录（全部锁版本与 SHA-256，零硬编码密钥）

public enum LocalVoiceModelCatalog {
    public static let neuTTSOfficialRevision = "0d00c58515ae2063ef41a9781a64005a0bab6ed0"

    public static let neuTTSOfficialBaseURL =
        "https://huggingface.co/neuphonic/neutts-mini-1/resolve/\(neuTTSOfficialRevision)/"
    public static let neuTTSPrimaryPublicMirrorBaseURL =
        "https://huggingface.co/lunahr/neutts-mini-1-ungated/resolve/main/"
    public static let neuTTSSecondaryPublicMirrorBaseURL =
        "https://huggingface.co/sivasub987/nekospeak-neutts-mini-1/resolve/main/"

    public static let senseVoiceOfficialBaseURL =
        "https://huggingface.co/csukuangfj/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17/resolve/main/"
    public static let senseVoiceHFMirrorBaseURL =
        "https://hf-mirror.com/csukuangfj/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17/resolve/main/"

    /// NeuTTS Mini 1 核心推理权重（78,536,544 B ≈ 78.54 MB，纯 CPU 即可本地实时流式发声）。
    public static let neuTTSMiniCore = LocalVoiceModelDescriptor(
        id: .neuTTSMiniCore,
        kind: .tts,
        displayName: "NeuTTS Mini 1 核心语音包",
        versionTag: "v2.1.0 (\(String(neuTTSOfficialRevision.prefix(8))))",
        summary: "约 78.5 MB 轻量端侧神经语音合成，原生 24kHz 中英文自然发声，彻底告别机械念字母。",
        licenseSummary: "NeuTTS Open License v1.1（内含 Qwen3-TTS Apache-2.0 组件）",
        storageSubdirectory: LocalVoiceModelID.neuTTSMiniCore.storageSubdirectory,
        files: [
            LocalVoiceModelFileSpec(
                relativePath: "neutts-backbone-q8_0.gguf",
                expectedBytes: 54_083_840,
                expectedSHA256: "03385d49ed39ff33cb560cb996b4d687c2bd504d9f9cc4bc1e829ee6deb7c119"
            ),
            LocalVoiceModelFileSpec(
                relativePath: "neutts-decoder-q8_0.gguf",
                expectedBytes: 24_452_704,
                expectedSHA256: "3d08dd4dc9ba827b15aa14dc6e3f84bf5fee78d72f4e70ceb204090025bdc72d"
            )
        ],
        officialSource: LocalVoiceModelMirror(
            label: "Hugging Face 官方源（neuphonic/neutts-mini-1）",
            baseURL: neuTTSOfficialBaseURL,
            requiresHFToken: true,
            isOfficial: true
        ),
        publicMirrors: [
            LocalVoiceModelMirror(
                label: "公开校验镜像 #1（lunahr/neutts-mini-1-ungated）",
                baseURL: neuTTSPrimaryPublicMirrorBaseURL,
                requiresHFToken: false,
                isOfficial: false
            ),
            LocalVoiceModelMirror(
                label: "公开校验镜像 #2（nekospeak-neutts-mini-1）",
                baseURL: neuTTSSecondaryPublicMirrorBaseURL,
                requiresHFToken: false,
                isOfficial: false
            )
        ],
        auxiliaryCacheSuffixes: [".neutts-tiles", ".neutts-sme"]
    )

    /// NeuTTS Mini 1 可选 Apple Neural Engine CoreML 加速包（约 122 MB，与 Core 存同目录自动生效）。
    public static let neuTTSMiniANE = LocalVoiceModelDescriptor(
        id: .neuTTSMiniANE,
        kind: .tts,
        displayName: "NeuTTS Mini 1 神经网络加速包（可选）",
        versionTag: "v2.1.0 CoreML ANE",
        summary: "约 122 MB 可选 CoreML 加速权重，在真机 iPad/iPhone 上启用 Apple Neural Engine，进一步降低首音延迟与功耗。",
        licenseSummary: "NeuTTS Open License v1.1",
        storageSubdirectory: LocalVoiceModelID.neuTTSMiniANE.storageSubdirectory,
        files: neuTTSMiniANEFiles,
        officialSource: LocalVoiceModelMirror(
            label: "Hugging Face 官方源（neuphonic/neutts-mini-1）",
            baseURL: neuTTSOfficialBaseURL,
            requiresHFToken: true,
            isOfficial: true
        ),
        publicMirrors: [
            LocalVoiceModelMirror(
                label: "公开校验镜像（lunahr/neutts-mini-1-ungated）",
                baseURL: neuTTSPrimaryPublicMirrorBaseURL,
                requiresHFToken: false,
                isOfficial: false
            )
        ],
        auxiliaryCacheSuffixes: [".neutts-tiles", ".neutts-sme"]
    )

    /// 阿里 FunASR SenseVoice-Small int8（严格锁定 2024-07-17 官方原版，239,549,735 B ≈ 228.45 MiB）。
    /// 注意：严禁替换为 2025-09-09 第三方粤语微调版（会导致普通话/英语数字退化）。
    public static let senseVoiceSmallInt8 = LocalVoiceModelDescriptor(
        id: .senseVoiceSmallInt8,
        kind: .asr,
        displayName: "SenseVoice-Small 抗口音识别",
        versionTag: "2024-07-17 int8",
        summary: "约 228.5 MiB 本地离线多语种识别模型，支持带地方口音普通话与中英混排，自带数字/标点还原与词级时间戳。",
        licenseSummary: "FunASR Model License v1.1（允许商用）· 运行时 sherpa-onnx Apache-2.0",
        storageSubdirectory: LocalVoiceModelID.senseVoiceSmallInt8.storageSubdirectory,
        files: [
            LocalVoiceModelFileSpec(
                relativePath: "model.int8.onnx",
                expectedBytes: 239_233_841,
                expectedSHA256: "c71f0ce00bec95b07744e116345e33d8cbbe08cef896382cf907bf4b51a2cd51"
            ),
            LocalVoiceModelFileSpec(
                relativePath: "tokens.txt",
                expectedBytes: 315_894,
                expectedSHA256: "f449eb28dc567533d7fa59be34e2abca8784f771850c78a47fb731a31429a1dc"
            )
        ],
        officialSource: LocalVoiceModelMirror(
            label: "Hugging Face 官方源（SenseVoice 2024-07-17）",
            baseURL: senseVoiceOfficialBaseURL,
            requiresHFToken: false,
            isOfficial: true
        ),
        publicMirrors: [
            LocalVoiceModelMirror(
                label: "HF-Mirror 加速镜像（强 SHA-256 校验）",
                baseURL: senseVoiceHFMirrorBaseURL,
                requiresHFToken: false,
                isOfficial: false
            )
        ],
        auxiliaryCacheSuffixes: []
    )

    public static let allDescriptors: [LocalVoiceModelDescriptor] = [
        neuTTSMiniCore,
        senseVoiceSmallInt8,
        neuTTSMiniANE
    ]

    public static func descriptor(for id: LocalVoiceModelID) -> LocalVoiceModelDescriptor {
        switch id {
        case .neuTTSMiniCore: return neuTTSMiniCore
        case .neuTTSMiniANE: return neuTTSMiniANE
        case .senseVoiceSmallInt8: return senseVoiceSmallInt8
        }
    }

    /// 根据用户偏好与是否已配置 HF Token 解析有序候选下载源列表。
    public static func resolveCandidateMirrors(
        for id: LocalVoiceModelID,
        source: LocalVoiceDownloadSource,
        hasHFToken: Bool
    ) throws -> [LocalVoiceModelMirror] {
        let desc = descriptor(for: id)
        switch source {
        case .localImport:
            return []

        case .huggingFaceOfficial:
            return [desc.officialSource]

        case .customBaseURL(let rawURL):
            let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
            guard UnifiedAIServiceStore.isValidBaseURL(trimmed) else {
                throw LocalVoiceError.invalidSourceURL(rawURL)
            }
            return [
                LocalVoiceModelMirror(
                    label: "自定义镜像源",
                    baseURL: trimmed,
                    requiresHFToken: false,
                    isOfficial: false
                )
            ]

        case .verifiedMirror:
            // 若官方源免鉴权（如 SenseVoice）或用户已配置 HF Token（如 NeuTTS），优先官方源并自动回退公开强校验镜像；
            // 若官方源为 gated 且用户未填 HF Token，直接优先 SHA-256 强校验公开镜像，实现开箱零门槛一键下载。
            if !desc.officialSource.requiresHFToken || hasHFToken {
                return [desc.officialSource] + desc.publicMirrors
            }
            return desc.publicMirrors
        }
    }

    // MARK: - NeuTTS Mini 1 CoreML ANE 官方 45 文件精确清单（源自官方 0d00c585 SHA256SUMS）

    private static let sharedSeanetWeightSHA256 =
        "74946fb20cc51d0cdc2d9234df35a7e5aef7b968eec78b470a7f92a049459cbd"

    private static let neuTTSMiniANEFiles: [LocalVoiceModelFileSpec] = [
        // 1. Backbone prefill CoreML bundle (~58.04 MB)
        .init(relativePath: "neutts-backbone-q8_0.prefill.mlmodelc/analytics/coremldata.bin", expectedBytes: 243, expectedSHA256: "6b24c6dc41a8f7f69edd5d2da456a59ff666cfdc7df42d8771cf9bd5b6723347"),
        .init(relativePath: "neutts-backbone-q8_0.prefill.mlmodelc/coremldata.bin", expectedBytes: 674, expectedSHA256: "2dc9daf2cb70f6216559fb04bf622ef28b1f54c09f5b70fce9af24b1e064e409"),
        .init(relativePath: "neutts-backbone-q8_0.prefill.mlmodelc/metadata.json", expectedBytes: 14_719, expectedSHA256: "c0ad327935c5b6fd65c970c2dee848bc33182ed02a4caee000d85965e130c7a6"),
        .init(relativePath: "neutts-backbone-q8_0.prefill.mlmodelc/model.mil", expectedBytes: 1_127_683, expectedSHA256: "0989bdd63998aaca7fd92670e4af8cbb0ee1ed9d549ed889d5fc6f3bddf19ba4"),
        .init(relativePath: "neutts-backbone-q8_0.prefill.mlmodelc/weights/weight.bin", expectedBytes: 56_896_320, expectedSHA256: "ebbf029e1ea9be9fba60c12e8b8f895e8e3caf299ab5e5e7da9e15f2160a9b56"),

        // 2. Decoder SEANet CoreML bundles (seanet1, seanet2, seanet4, seanet8, seanetp1, seanetp2, seanetp4, seanetp8)
        .init(relativePath: "neutts-decoder-q8_0.seanet1.mlmodelc/analytics/coremldata.bin", expectedBytes: 243, expectedSHA256: "8b98d6a60a9583e365e569c22d09d9756a09a98785930565b9a8d91e26cd4117"),
        .init(relativePath: "neutts-decoder-q8_0.seanet1.mlmodelc/coremldata.bin", expectedBytes: 934, expectedSHA256: "025d3a9154c718c7f686c461b17069583c70e419e1f1a037a55a58e02a84ce12"),
        .init(relativePath: "neutts-decoder-q8_0.seanet1.mlmodelc/metadata.json", expectedBytes: 12_610, expectedSHA256: "9e0add74a868c68c3867788e88de5f078a1f6dc285d6b3a88753719e4c953114"),
        .init(relativePath: "neutts-decoder-q8_0.seanet1.mlmodelc/model.mil", expectedBytes: 124_477, expectedSHA256: "961ae0c0140e3f872beb158cde7f4a2af131bb1ad15f14f7027b8d050671b339"),
        .init(relativePath: "neutts-decoder-q8_0.seanet1.mlmodelc/weights/weight.bin", expectedBytes: 7_822_144, expectedSHA256: sharedSeanetWeightSHA256),

        .init(relativePath: "neutts-decoder-q8_0.seanet2.mlmodelc/analytics/coremldata.bin", expectedBytes: 243, expectedSHA256: "b5b7837fcd8b233d8bc6cb76a34ad20a48f2da3130081a03a3a0531ebc2bef47"),
        .init(relativePath: "neutts-decoder-q8_0.seanet2.mlmodelc/coremldata.bin", expectedBytes: 934, expectedSHA256: "9417c45f268d5f79c8e02bf61eed2286892bda8c32d36aa8bac65b7a07d9a3a9"),
        .init(relativePath: "neutts-decoder-q8_0.seanet2.mlmodelc/metadata.json", expectedBytes: 12_610, expectedSHA256: "6e223783e05e315dccb078b2f0b7edfc7bc1d4acc75154c22612747190c9a35b"),
        .init(relativePath: "neutts-decoder-q8_0.seanet2.mlmodelc/model.mil", expectedBytes: 124_540, expectedSHA256: "e5d58a3d6f6f6273a3f00af73aafe53f85c5933c86cc4b897c46615b2d01e952"),
        .init(relativePath: "neutts-decoder-q8_0.seanet2.mlmodelc/weights/weight.bin", expectedBytes: 7_822_144, expectedSHA256: sharedSeanetWeightSHA256),

        .init(relativePath: "neutts-decoder-q8_0.seanet4.mlmodelc/analytics/coremldata.bin", expectedBytes: 243, expectedSHA256: "7f80d31ddae50c322927ad7a5bd20cf7f95571c257de133e66b2dca3aee3d26a"),
        .init(relativePath: "neutts-decoder-q8_0.seanet4.mlmodelc/coremldata.bin", expectedBytes: 934, expectedSHA256: "e8b9ee6e28edc674e56b3a38a871f57e7313a27c3b136c5fc19426ea1a7158cc"),
        .init(relativePath: "neutts-decoder-q8_0.seanet4.mlmodelc/metadata.json", expectedBytes: 12_610, expectedSHA256: "c2fab494f444de03abcc4d41842dada6d9c32f1ad7148674fa724579d3105b04"),
        .init(relativePath: "neutts-decoder-q8_0.seanet4.mlmodelc/model.mil", expectedBytes: 124_609, expectedSHA256: "6bf4f1a805ad780f18be2f3e7d2d73d9d245e22f7ca89a1b2909c1fface042f5"),
        .init(relativePath: "neutts-decoder-q8_0.seanet4.mlmodelc/weights/weight.bin", expectedBytes: 7_822_144, expectedSHA256: sharedSeanetWeightSHA256),

        .init(relativePath: "neutts-decoder-q8_0.seanet8.mlmodelc/analytics/coremldata.bin", expectedBytes: 243, expectedSHA256: "2b436d0a47c2360f0ec6b3f697347e1a906eb6c534839a68da796ee4db9fb93a"),
        .init(relativePath: "neutts-decoder-q8_0.seanet8.mlmodelc/coremldata.bin", expectedBytes: 934, expectedSHA256: "2324941749ccdfd780e1ab2ae853a4f2f6c075efb7e71f5b2d70b96e6eee9b21"),
        .init(relativePath: "neutts-decoder-q8_0.seanet8.mlmodelc/metadata.json", expectedBytes: 12_614, expectedSHA256: "56c309f03b0c8697e447307298b3c336a3c2e30454608b52cc43a7f24de67555"),
        .init(relativePath: "neutts-decoder-q8_0.seanet8.mlmodelc/model.mil", expectedBytes: 124_758, expectedSHA256: "a8f0d5d46c4605b9268ea0e5dbeed09a279782034923d0ccb1c7b9851a482b87"),
        .init(relativePath: "neutts-decoder-q8_0.seanet8.mlmodelc/weights/weight.bin", expectedBytes: 7_822_144, expectedSHA256: sharedSeanetWeightSHA256),

        .init(relativePath: "neutts-decoder-q8_0.seanetp1.mlmodelc/analytics/coremldata.bin", expectedBytes: 243, expectedSHA256: "644f4b9a5f9fdc3b4047acf1e3b7e204ceb4456a47d0f71521673854e6b9d842"),
        .init(relativePath: "neutts-decoder-q8_0.seanetp1.mlmodelc/coremldata.bin", expectedBytes: 934, expectedSHA256: "025d3a9154c718c7f686c461b17069583c70e419e1f1a037a55a58e02a84ce12"),
        .init(relativePath: "neutts-decoder-q8_0.seanetp1.mlmodelc/metadata.json", expectedBytes: 12_639, expectedSHA256: "5018d3c79d35b3db8a27505624afc86a7cc3a18cbaacf14fd718ff4aa56c2639"),
        .init(relativePath: "neutts-decoder-q8_0.seanetp1.mlmodelc/model.mil", expectedBytes: 216_047, expectedSHA256: "998db9a130d0d15515997997960128e725bd1d32f06927d310423848b00d88ab"),
        .init(relativePath: "neutts-decoder-q8_0.seanetp1.mlmodelc/weights/weight.bin", expectedBytes: 7_822_144, expectedSHA256: sharedSeanetWeightSHA256),

        .init(relativePath: "neutts-decoder-q8_0.seanetp2.mlmodelc/analytics/coremldata.bin", expectedBytes: 243, expectedSHA256: "ab127ef8f1820c1a30ff5c0eca49925223d4e2586504e303b00672ec1b96d08c"),
        .init(relativePath: "neutts-decoder-q8_0.seanetp2.mlmodelc/coremldata.bin", expectedBytes: 934, expectedSHA256: "9417c45f268d5f79c8e02bf61eed2286892bda8c32d36aa8bac65b7a07d9a3a9"),
        .init(relativePath: "neutts-decoder-q8_0.seanetp2.mlmodelc/metadata.json", expectedBytes: 12_639, expectedSHA256: "e19a3882f333bf4d90f4745664f56481ec32a635a0d9cc46a9918169b30c7b77"),
        .init(relativePath: "neutts-decoder-q8_0.seanetp2.mlmodelc/model.mil", expectedBytes: 216_201, expectedSHA256: "7acd655465c08d7968008c799e7919c431909aa1814ea7cc4307255a652147f8"),
        .init(relativePath: "neutts-decoder-q8_0.seanetp2.mlmodelc/weights/weight.bin", expectedBytes: 7_822_144, expectedSHA256: sharedSeanetWeightSHA256),

        .init(relativePath: "neutts-decoder-q8_0.seanetp4.mlmodelc/analytics/coremldata.bin", expectedBytes: 243, expectedSHA256: "1aa88cbed0d16996cc51c6acb9dffca5fa28d7c724fb1f0334c0b694d3aea65b"),
        .init(relativePath: "neutts-decoder-q8_0.seanetp4.mlmodelc/coremldata.bin", expectedBytes: 934, expectedSHA256: "e8b9ee6e28edc674e56b3a38a871f57e7313a27c3b136c5fc19426ea1a7158cc"),
        .init(relativePath: "neutts-decoder-q8_0.seanetp4.mlmodelc/metadata.json", expectedBytes: 12_639, expectedSHA256: "1069175826bd1709d5a85df868ac287b7bfa15e6c810f8588fb24540f2d71c53"),
        .init(relativePath: "neutts-decoder-q8_0.seanetp4.mlmodelc/model.mil", expectedBytes: 216_361, expectedSHA256: "f31d15e59da0c319bf6df5e0c33041412867a772943f42f0129fe45dea36e35b"),
        .init(relativePath: "neutts-decoder-q8_0.seanetp4.mlmodelc/weights/weight.bin", expectedBytes: 7_822_144, expectedSHA256: sharedSeanetWeightSHA256),

        .init(relativePath: "neutts-decoder-q8_0.seanetp8.mlmodelc/analytics/coremldata.bin", expectedBytes: 243, expectedSHA256: "b4bbd78ca648cbc2f977f5b3c8d437df923963be8de5dd869263ae3db2ea19e1"),
        .init(relativePath: "neutts-decoder-q8_0.seanetp8.mlmodelc/coremldata.bin", expectedBytes: 934, expectedSHA256: "2324941749ccdfd780e1ab2ae853a4f2f6c075efb7e71f5b2d70b96e6eee9b21"),
        .init(relativePath: "neutts-decoder-q8_0.seanetp8.mlmodelc/metadata.json", expectedBytes: 12_643, expectedSHA256: "442c610b72f5e5f411f0983671fc29f57ae81b518495679c216ac9d5ce8b152b"),
        .init(relativePath: "neutts-decoder-q8_0.seanetp8.mlmodelc/model.mil", expectedBytes: 216_705, expectedSHA256: "72587dce61b8b3fd243097bc4c3d91498c114cde679b6db45a9899a3dc7c5986"),
        .init(relativePath: "neutts-decoder-q8_0.seanetp8.mlmodelc/weights/weight.bin", expectedBytes: 7_822_144, expectedSHA256: sharedSeanetWeightSHA256)
    ]
}
