import CryptoKit
import Foundation
import XCTest
@testable import InkBridgeKit

private final class LocalVoiceMockURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var routes: [String: (statusCode: Int, data: Data)] = [:]
    private nonisolated(unsafe) static var recordedAuthHeaders: [String: String] = [:]

    static func reset() {
        lock.withLock {
            routes.removeAll()
            recordedAuthHeaders.removeAll()
        }
    }

    static func register(url: String, statusCode: Int = 200, data: Data) {
        lock.withLock {
            routes[url] = (statusCode, data)
        }
    }

    static func authHeader(for url: String) -> String? {
        lock.withLock { recordedAuthHeaders[url] }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let key = url.absoluteString
        let (entry, auth) = Self.lock.withLock { () -> ((statusCode: Int, data: Data)?, String?) in
            let header = request.value(forHTTPHeaderField: "Authorization")
            if let header { Self.recordedAuthHeaders[key] = header }
            return (Self.routes[key], header)
        }
        _ = auth

        guard let entry else {
            let response = HTTPURLResponse(
                url: url,
                statusCode: 404,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Length": "0"]
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
            return
        }

        let response = HTTPURLResponse(
            url: url,
            statusCode: entry.statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Length": "\(entry.data.count)"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !entry.data.isEmpty {
            client?.urlProtocol(self, didLoad: entry.data)
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@MainActor
final class LocalVoiceModelStoreTests: XCTestCase {

    override func tearDown() {
        LocalVoiceMockURLProtocol.reset()
        super.tearDown()
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalVoiceModelStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    private func makeMockSessionConfiguration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LocalVoiceMockURLProtocol.self]
        return config
    }

    private func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func makeMockNeuTTSDescriptor(
        backboneData: Data,
        decoderData: Data,
        officialBase: String = "https://huggingface.co/neuphonic/neutts-mini-1/resolve/mock/",
        mirrorBase: String = "https://mirror.example.test/neutts-mini-1/"
    ) -> LocalVoiceModelDescriptor {
        LocalVoiceModelDescriptor(
            id: .neuTTSMiniCore,
            kind: .tts,
            displayName: "NeuTTS Mini 1 Test",
            versionTag: "test",
            summary: "test",
            licenseSummary: "test",
            storageSubdirectory: LocalVoiceModelID.neuTTSMiniCore.storageSubdirectory,
            files: [
                LocalVoiceModelFileSpec(
                    relativePath: "neutts-backbone-q8_0.gguf",
                    expectedBytes: Int64(backboneData.count),
                    expectedSHA256: sha256Hex(backboneData)
                ),
                LocalVoiceModelFileSpec(
                    relativePath: "neutts-decoder-q8_0.gguf",
                    expectedBytes: Int64(decoderData.count),
                    expectedSHA256: sha256Hex(decoderData)
                )
            ],
            officialSource: LocalVoiceModelMirror(
                label: "Official",
                baseURL: officialBase,
                requiresHFToken: true,
                isOfficial: true
            ),
            publicMirrors: [
                LocalVoiceModelMirror(
                    label: "Mirror",
                    baseURL: mirrorBase,
                    requiresHFToken: false,
                    isOfficial: false
                )
            ],
            auxiliaryCacheSuffixes: [".neutts-tiles", ".neutts-sme"]
        )
    }

    // MARK: 1. 官方目录清单与校验摘要核验

    func testCatalogContainsExactOfficialManifestsAndSHA256() throws {
        let core = LocalVoiceModelCatalog.descriptor(for: .neuTTSMiniCore)
        XCTAssertEqual(core.files.count, 2)
        XCTAssertEqual(core.totalExpectedBytes, 54_083_840 + 24_452_704)
        XCTAssertEqual(core.files[0].relativePath, "neutts-backbone-q8_0.gguf")
        XCTAssertEqual(core.files[0].expectedSHA256, "03385d49ed39ff33cb560cb996b4d687c2bd504d9f9cc4bc1e829ee6deb7c119")
        XCTAssertEqual(core.files[1].relativePath, "neutts-decoder-q8_0.gguf")
        XCTAssertEqual(core.files[1].expectedSHA256, "3d08dd4dc9ba827b15aa14dc6e3f84bf5fee78d72f4e70ceb204090025bdc72d")
        XCTAssertEqual(core.auxiliaryCacheSuffixes, [".neutts-tiles", ".neutts-sme"])

        let ane = LocalVoiceModelCatalog.descriptor(for: .neuTTSMiniANE)
        XCTAssertEqual(ane.files.count, 45)
        XCTAssertEqual(ane.storageSubdirectory, core.storageSubdirectory)
        XCTAssertTrue(ane.files.allSatisfy { ($0.expectedSHA256?.count ?? 0) == 64 && $0.expectedBytes > 0 })

        let sv = LocalVoiceModelCatalog.descriptor(for: .senseVoiceSmallInt8)
        XCTAssertEqual(sv.files.count, 2)
        XCTAssertEqual(sv.files[0].relativePath, "model.int8.onnx")
        XCTAssertEqual(sv.files[0].expectedBytes, 239_233_841)
        XCTAssertEqual(sv.files[0].expectedSHA256, "c71f0ce00bec95b07744e116345e33d8cbbe08cef896382cf907bf4b51a2cd51")
        XCTAssertEqual(sv.files[1].relativePath, "tokens.txt")
        XCTAssertEqual(sv.files[1].expectedBytes, 315_894)
        XCTAssertEqual(sv.files[1].expectedSHA256, "f449eb28dc567533d7fa59be34e2abca8784f771850c78a47fb731a31429a1dc")

        // 无 HF Token 时 NeuTTS 默认直走公开校验镜像，有 Token 时优先官方源
        let mirrorsNoToken = try LocalVoiceModelCatalog.resolveCandidateMirrors(
            for: .neuTTSMiniCore,
            source: .verifiedMirror,
            hasHFToken: false
        )
        XCTAssertEqual(mirrorsNoToken.first?.baseURL, LocalVoiceModelCatalog.neuTTSPrimaryPublicMirrorBaseURL)
        XCTAssertFalse(mirrorsNoToken.contains(where: \.isOfficial))

        let mirrorsWithToken = try LocalVoiceModelCatalog.resolveCandidateMirrors(
            for: .neuTTSMiniCore,
            source: .verifiedMirror,
            hasHFToken: true
        )
        XCTAssertEqual(mirrorsWithToken.first?.baseURL, LocalVoiceModelCatalog.neuTTSOfficialBaseURL)
        XCTAssertEqual(mirrorsWithToken.count, 3)
    }

    // MARK: 2. 随包内置 Silero VAD 资源定位与 SHA-256 完整性

    func testBundledSileroVADModelExistsAndMatchesSHA256() throws {
        let vadURL = try XCTUnwrap(LocalVoiceBundledResources.sileroVADModelURL())
        XCTAssertTrue(FileManager.default.fileExists(atPath: vadURL.path))
        let attrs = try FileManager.default.attributesOfItem(atPath: vadURL.path)
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        XCTAssertEqual(size, LocalVoiceBundledResources.sileroVADExpectedBytes)
        let hash = try LocalVoiceModelStore.sha256Hex(ofFileAt: vadURL)
        XCTAssertEqual(hash, LocalVoiceBundledResources.sileroVADExpectedSHA256)

        #if !targetEnvironment(macCatalyst)
        XCTAssertTrue(LocalVoiceRuntimeSupport.isNeuTTSAvailable)
        let neuTTSVersion = try XCTUnwrap(LocalVoiceRuntimeSupport.neuTTSVersion)
        XCTAssertTrue(neuTTSVersion.hasPrefix("2.1"), "Expected NeuTTS 2.1.x, got \(neuTTSVersion)")
        XCTAssertTrue(LocalVoiceRuntimeSupport.isSherpaOnnxAvailable)
        let version = try XCTUnwrap(LocalVoiceRuntimeSupport.sherpaOnnxVersion)
        XCTAssertTrue(version.hasPrefix("2.0"), "Expected sherpa-onnx 2.0.x, got \(version)")
        #endif
    }

    // MARK: 3. 下载校验通过 + 原子落盘 + 鉴权头注入

    func testDownloadSuccessVerifiesSHA256AndInstallsAtomically() async throws {
        let root = try makeTempDir()
        let backbone = Data("neutts-backbone-payload-v2.1.0".utf8)
        let decoder = Data("neutts-decoder-payload-v2.1.0".utf8)
        let descriptor = makeMockNeuTTSDescriptor(backboneData: backbone, decoderData: decoder)

        LocalVoiceMockURLProtocol.register(
            url: "https://huggingface.co/neuphonic/neutts-mini-1/resolve/mock/neutts-backbone-q8_0.gguf",
            data: backbone
        )
        LocalVoiceMockURLProtocol.register(
            url: "https://huggingface.co/neuphonic/neutts-mini-1/resolve/mock/neutts-decoder-q8_0.gguf",
            data: decoder
        )

        let store = LocalVoiceModelStore(
            rootDirectory: root,
            sessionConfiguration: makeMockSessionConfiguration(),
            hfTokenProvider: { "hf_test_token_only_in_memory" },
            descriptorProvider: { id in
                id == .neuTTSMiniCore ? descriptor : LocalVoiceModelCatalog.descriptor(for: id)
            }
        )

        XCTAssertFalse(store.isInstalled(.neuTTSMiniCore))
        let installedDir = try await store.download(.neuTTSMiniCore, source: .verifiedMirror)

        XCTAssertTrue(store.isInstalled(.neuTTSMiniCore))
        XCTAssertEqual(store.installedDirectoryIfReady(for: .neuTTSMiniCore), installedDir)
        XCTAssertEqual(
            LocalVoiceMockURLProtocol.authHeader(
                for: "https://huggingface.co/neuphonic/neutts-mini-1/resolve/mock/neutts-backbone-q8_0.gguf"
            ),
            "Bearer hf_test_token_only_in_memory"
        )
        XCTAssertEqual(
            try Data(contentsOf: store.fileURL(for: .neuTTSMiniCore, relativePath: "neutts-backbone-q8_0.gguf")),
            backbone
        )
        // 验证 staging 临时目录已清理干净
        let stagingDir = root.appendingPathComponent(".staging")
        let remainingStaging = (try? FileManager.default.contentsOfDirectory(atPath: stagingDir.path)) ?? []
        XCTAssertTrue(remainingStaging.isEmpty)
    }

    // MARK: 4. 篡改数据 SHA-256 强制拦截并立即删临时文件

    func testDownloadRejectsTamperedSHA256AndLeavesNoCorruptFiles() async throws {
        let root = try makeTempDir()
        let validBackbone = Data("valid-backbone-bytes-12345".utf8)
        let tamperedBackbone = Data("TAMPR-backbone-bytes-12345".utf8) // 同字节长度但内容被篡改
        XCTAssertEqual(validBackbone.count, tamperedBackbone.count)
        let validDecoder = Data("valid-decoder-bytes-67890".utf8)
        let descriptor = makeMockNeuTTSDescriptor(backboneData: validBackbone, decoderData: validDecoder)

        LocalVoiceMockURLProtocol.register(
            url: "https://mirror.example.test/neutts-mini-1/neutts-backbone-q8_0.gguf",
            data: tamperedBackbone
        )
        LocalVoiceMockURLProtocol.register(
            url: "https://mirror.example.test/neutts-mini-1/neutts-decoder-q8_0.gguf",
            data: validDecoder
        )

        let store = LocalVoiceModelStore(
            rootDirectory: root,
            sessionConfiguration: makeMockSessionConfiguration(),
            descriptorProvider: { id in
                id == .neuTTSMiniCore ? descriptor : LocalVoiceModelCatalog.descriptor(for: id)
            }
        )

        do {
            _ = try await store.download(.neuTTSMiniCore, source: .verifiedMirror)
            XCTFail("篡改文件应当触发 SHA-256 校验失败")
        } catch let error as LocalVoiceError {
            if case .checksumMismatch(let file, _, _) = error {
                XCTAssertEqual(file, "neutts-backbone-q8_0.gguf")
            } else {
                XCTFail("期望 checksumMismatch，实际：\(error)")
            }
        }

        XCTAssertFalse(store.isInstalled(.neuTTSMiniCore))
        XCTAssertNil(store.installedDirectoryIfReady(for: .neuTTSMiniCore))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.modelDirectory(for: .neuTTSMiniCore).path))
        let stagingContents = (try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(".staging").path)) ?? []
        XCTAssertTrue(stagingContents.isEmpty)
    }

    // MARK: 5. 本地离线目录导入 + 删除时同步清理 .neutts-tiles 与 .neutts-sme 缓存

    func testLocalImportAndDeleteCleansAuxiliaryCaches() async throws {
        let root = try makeTempDir()
        let auxCacheDir = try makeTempDir()
        let importDir = try makeTempDir()
        let nestedDir = importDir.appendingPathComponent("neutts-mini-1", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)

        let backbone = Data("local-import-backbone-content".utf8)
        let decoder = Data("local-import-decoder-content".utf8)
        try backbone.write(to: nestedDir.appendingPathComponent("neutts-backbone-q8_0.gguf"))
        try decoder.write(to: nestedDir.appendingPathComponent("neutts-decoder-q8_0.gguf"))

        let descriptor = makeMockNeuTTSDescriptor(backboneData: backbone, decoderData: decoder)
        let store = LocalVoiceModelStore(
            rootDirectory: root,
            auxiliaryCachesDirectory: auxCacheDir,
            descriptorProvider: { id in
                id == .neuTTSMiniCore ? descriptor : LocalVoiceModelCatalog.descriptor(for: id)
            }
        )

        // 导入（传入外层父目录，应自动定位嵌套模型文件夹）
        let installedDir = try await store.importLocalModel(.neuTTSMiniCore, from: importDir)
        XCTAssertTrue(store.isInstalled(.neuTTSMiniCore))

        // 模拟运行时在模型目录和缓存目录中生成 .neutts-tiles 和 .neutts-sme 文件
        let tilesFile = installedDir.appendingPathComponent("neutts-backbone-q8_0.gguf.neutts-tiles")
        let smeFile = installedDir.appendingPathComponent("neutts-backbone-q8_0.gguf.neutts-sme")
        let auxSmeFile = auxCacheDir.appendingPathComponent("cached.neutts-sme")
        try Data(repeating: 0xAA, count: 1024).write(to: tilesFile)
        try Data(repeating: 0xBB, count: 2048).write(to: smeFile)
        try Data(repeating: 0xCC, count: 512).write(to: auxSmeFile)

        XCTAssertEqual(
            store.diskBytes(for: .neuTTSMiniCore),
            Int64(backbone.count + decoder.count + 1024 + 2048 + 512)
        )

        // 删除模型：权重 + .neutts-tiles + .neutts-sme 全部清理干净
        try store.deleteModel(.neuTTSMiniCore)
        XCTAssertFalse(store.isInstalled(.neuTTSMiniCore))
        XCTAssertFalse(FileManager.default.fileExists(atPath: tilesFile.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: smeFile.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: auxSmeFile.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: installedDir.path))
    }

    // MARK: 6. UnifiedAIServiceStore 向后兼容编解码与 Keychain HF Token 隔离

    func testUnifiedAIServiceStoreLocalVoiceBackwardCompatibilityAndHFToken() throws {
        let dir = try makeTempDir()
        let storageURL = dir.appendingPathComponent("UnifiedAIProfiles.v1.json")
        let keychain = InMemoryAIKeychainStore()

        // 1) 写入不含 `localVoice` 字段的旧版 5 槽位快照，验证 100% 无损向后兼容解码
        let legacyJSON = """
        {
          "schemaVersion": 1,
          "profiles": [],
          "bindings": {
            "recognition": { "isEnabled": true },
            "authoring": {},
            "critic": {},
            "realtimeVoice": { "allowPaidCloudTTS": false },
            "teaching": { "isEnabled": true }
          },
          "migration": {
            "schemaVersion": 1,
            "bucketAMigrated": true,
            "bucketBMigrated": true,
            "migratedLegacyRecognitionIDs": []
          }
        }
        """
        try Data(legacyJSON.utf8).write(to: storageURL)

        let store = UnifiedAIServiceStore(storageURL: storageURL, unifiedKeychain: keychain)
        XCTAssertFalse(store.hasCorruptDiskSnapshot)
        XCTAssertTrue(store.bindings.localVoice.preferLocalNeuTTS)
        XCTAssertEqual(store.bindings.localVoice.preferredNeuTTSVoiceID, "neutts:lin")
        XCTAssertTrue(store.bindings.localVoice.enableMathLetterSpeechNormalization)
        XCTAssertTrue(store.bindings.localVoice.preferLocalSenseVoiceASR)
        XCTAssertEqual(store.bindings.localVoice.asrLanguageMode, .auto)
        XCTAssertTrue(store.bindings.localVoice.enableASRMathPostProcessing)
        XCTAssertTrue(store.bindings.localVoice.fallbackToSystemVoiceWhenModelMissing)
        XCTAssertEqual(store.bindings.localVoice.preferredDownloadSource, .verifiedMirror)
        XCTAssertNil(store.bindings.localVoice.customModelMirrorBaseURL)

        // 2) 更新本地语音配置并保存 HF Token，确认 Token 仅进 Keychain 绝不落盘 JSON
        var callbackCount = 0
        store.onLocalVoiceBindingChanged = { callbackCount += 1 }
        store.updateLocalVoiceBinding { binding in
            binding.preferredNeuTTSVoiceID = "neutts:jun"
            binding.asrLanguageMode = .zh
            binding.customModelMirrorBaseURL = "https://my-mirror.example.com/models/"
            binding.preferredDownloadSource = .customBaseURL("https://my-mirror.example.com/models/")
            binding.fallbackToSystemVoiceWhenModelMissing = false
        }
        try store.saveHuggingFaceToken("hf_secret_never_written_to_json")

        XCTAssertEqual(callbackCount, 2)
        XCTAssertTrue(store.hasHuggingFaceToken())
        XCTAssertEqual(try store.loadHuggingFaceToken(), "hf_secret_never_written_to_json")

        let persistedText = try String(contentsOf: storageURL, encoding: .utf8)
        XCTAssertFalse(persistedText.contains("hf_secret_never_written_to_json"))

        // 3) 重新加载持久化 JSON，确认新字段完整保留
        let reloaded = UnifiedAIServiceStore(storageURL: storageURL, unifiedKeychain: keychain)
        XCTAssertEqual(reloaded.bindings.localVoice.preferredNeuTTSVoiceID, "neutts:jun")
        XCTAssertEqual(reloaded.bindings.localVoice.asrLanguageMode, .zh)
        XCTAssertEqual(
            reloaded.bindings.localVoice.preferredDownloadSource,
            .customBaseURL("https://my-mirror.example.com/models/")
        )
        XCTAssertFalse(reloaded.bindings.localVoice.fallbackToSystemVoiceWhenModelMissing)
        XCTAssertEqual(try reloaded.loadHuggingFaceToken(), "hf_secret_never_written_to_json")

        // 4) 删除 HF Token
        try reloaded.deleteHuggingFaceToken()
        XCTAssertFalse(reloaded.hasHuggingFaceToken())
        XCTAssertNil(try reloaded.loadHuggingFaceToken())
    }

    // MARK: 7. 镜像 404 自动回退备选镜像 + 缺失文件导入拦截 + Float32→PCM16 量化

    func testMirrorFallbackIncompleteImportAndFloat32Quantization() async throws {
        let root = try makeTempDir()
        let backbone = Data("fallback-backbone-bytes".utf8)
        let decoder = Data("fallback-decoder-bytes".utf8)
        let descriptor = makeMockNeuTTSDescriptor(
            backboneData: backbone,
            decoderData: decoder,
            officialBase: "https://huggingface.co/neuphonic/neutts-mini-1/resolve/mock/",
            mirrorBase: "https://mirror-ok.example.test/neutts/"
        )

        // 官方源返回 401，自动回退到强校验公开镜像并成功落盘
        LocalVoiceMockURLProtocol.register(
            url: "https://huggingface.co/neuphonic/neutts-mini-1/resolve/mock/neutts-backbone-q8_0.gguf",
            statusCode: 401,
            data: Data()
        )
        LocalVoiceMockURLProtocol.register(
            url: "https://mirror-ok.example.test/neutts/neutts-backbone-q8_0.gguf",
            statusCode: 200,
            data: backbone
        )
        LocalVoiceMockURLProtocol.register(
            url: "https://mirror-ok.example.test/neutts/neutts-decoder-q8_0.gguf",
            statusCode: 200,
            data: decoder
        )

        let store = LocalVoiceModelStore(
            rootDirectory: root,
            sessionConfiguration: makeMockSessionConfiguration(),
            hfTokenProvider: { "hf_expired_token" },
            descriptorProvider: { id in
                id == .neuTTSMiniCore ? descriptor : LocalVoiceModelCatalog.descriptor(for: id)
            }
        )

        _ = try await store.download(.neuTTSMiniCore, source: .verifiedMirror)
        XCTAssertTrue(store.isInstalled(.neuTTSMiniCore))

        // 缺少 decoder 文件的本地导入必须明确报 incompleteLocalImport
        let incompleteDir = try makeTempDir()
        try backbone.write(to: incompleteDir.appendingPathComponent("neutts-backbone-q8_0.gguf"))
        try store.deleteModel(.neuTTSMiniCore)
        do {
            _ = try await store.importLocalModel(.neuTTSMiniCore, from: incompleteDir)
            XCTFail("缺少必需文件时应抛出 incompleteLocalImport")
        } catch let error as LocalVoiceError {
            XCTAssertEqual(error, .incompleteLocalImport(missingFiles: ["neutts-decoder-q8_0.gguf"]))
        }

        // LocalTTSAudioChunk Float32 → Int16 LE 量化边界校验
        let chunk = LocalTTSAudioChunk.fromFloat32([-1.5, -1.0, 0.0, 1.0, 1.5], sampleRate: 24_000, chunkIndex: 2)
        XCTAssertEqual(chunk.sampleRate, 24_000)
        XCTAssertEqual(chunk.frameCount, 5)
        XCTAssertEqual(chunk.pcm16Data.count, 10)
        let decoded = chunk.pcm16Data.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)).map(Int16.init(littleEndian:)) }
        XCTAssertEqual(decoded, [-32767, -32767, 0, 32767, 32767])
    }
}
