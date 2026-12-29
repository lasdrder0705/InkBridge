import Foundation
import XCTest
@testable import InkBridgeKit

@MainActor
final class AIRecognitionProfilesTests: XCTestCase {
    private func sandbox() throws -> (UserDefaults, URL) {
        let name = "AIRecognitionProfilesTests-\(UUID().uuidString)"
        let directory = FileManager.default.temporaryDirectory.appending(path: name, directoryHint: .isDirectory)
        addTeardownBlock {
            UserDefaults(suiteName: name)?.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: directory)
        }
        return (try XCTUnwrap(UserDefaults(suiteName: name)), directory.appending(path: "profiles.json"))
    }

    private func request(_ key: String, provider: AIProviderKind = .geminiNative) throws -> URLRequest {
        try AIVisionClient().buildListModelsURLRequest(configuration: AIConfiguration(provider: provider), apiKey: key)
    }

    private func cacheResponse(_ request: URLRequest, in cache: URLCache, status: Int = 200, responseURL: URL? = nil) throws {
        let url = try XCTUnwrap(responseURL ?? request.url)
        let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                                    headerFields: ["Cache-Control": "max-age=600"]))
        cache.storeCachedResponse(CachedURLResponse(response: response, data: Data("{}".utf8),
                                                    storagePolicy: .allowedInMemoryOnly), for: request)
        XCTAssertEqual(cache.cachedResponse(for: request)?.response.url, url)
    }

    func testFirstLaunchPersistsTemplateIDsAndSelection() throws {
        let (defaults, backup) = try sandbox()
        let first = AIRecognitionProfiles(defaults: defaults, backupURL: backup).catalog
        XCTAssertFalse(first.presets.isEmpty)
        XCTAssertEqual(first.activePresetID, first.presets.first?.id)
        XCTAssertEqual(try JSONDecoder().decode(AIConfigurationCatalog.self, from: Data(contentsOf: backup)), first)
        XCTAssertEqual(AIRecognitionProfiles(defaults: defaults, backupURL: nil).catalog, first)
        XCTAssertEqual(AIRecognitionProfiles(defaults: defaults, backupURL: backup).catalog, first)
    }

    func testMissingOrCorruptPrimaryRecoversExactSelectionAndAccountFromBackup() throws {
        let (defaults, backup) = try sandbox()
        let current = AIConfiguration(presetName: "课堂", baseURL: "https://recognition.invalid/custom/v1", model: "board")
        let catalog = AIConfigurationCatalog(presets: [AIConfiguration(), current], activePresetID: current.id)
        let keychain = InMemoryAIKeychainStore(initialValues: [current.keychainAccount: "fixture-current"])
        AIRecognitionProfiles(defaults: defaults, backupURL: backup).save(catalog)
        for damaged in [nil, Data("not-json".utf8)] as [Data?] {
            defaults.set(damaged, forKey: AIRecognitionProfiles.defaultsKey)
            let restored = AIRecognitionProfiles(defaults: defaults, backupURL: backup)
            let selected = try XCTUnwrap(restored.catalog.activeConfiguration)
            XCTAssertEqual(restored.catalog, catalog)
            XCTAssertEqual(selected.id, current.id)
            XCTAssertEqual(selected.baseURL, current.baseURL)
            XCTAssertEqual(try keychain.loadAPIKey(for: selected.keychainAccount), "fixture-current")
            XCTAssertEqual(AIRecognitionProfiles(defaults: defaults, backupURL: nil).catalog, catalog)
        }
    }

    func testTwoDamagedCopiesAreNotReplacedByTemplates() throws {
        let (defaults, backup) = try sandbox()
        let primary = Data("damaged primary".utf8), secondary = Data("damaged backup".utf8)
        defaults.set(primary, forKey: AIRecognitionProfiles.defaultsKey)
        try FileManager.default.createDirectory(at: backup.deletingLastPathComponent(), withIntermediateDirectories: true)
        try secondary.write(to: backup)
        _ = AIRecognitionProfiles(defaults: defaults, backupURL: backup)
        XCTAssertEqual(defaults.data(forKey: AIRecognitionProfiles.defaultsKey), primary)
        XCTAssertEqual(try Data(contentsOf: backup), secondary)
    }

    func testOnlySuccessfulGeminiCacheWithExactlyMatchingURLCanLinkAnAccount() throws {
        let (defaults, backup) = try sandbox()
        let profiles = AIRecognitionProfiles(defaults: defaults, backupURL: backup)
        let original = profiles.catalog
        let cache = URLCache(memoryCapacity: 1_048_576, diskCapacity: 0, directory: nil)
        let account = AIConfiguration(), candidates = [account.id: Date()]
        let keychain = InMemoryAIKeychainStore(initialValues: [account.keychainAccount: "fixture-orphan"])
        let expected = try request("fixture-orphan")
        let different = try request("other-key")
        XCTAssertNotEqual(expected.url, different.url)

        try cacheResponse(try request("fixture-orphan", provider: .openAICompatible), in: cache)
        try cacheResponse(different, in: cache)
        profiles.recoverKnownProfiles(candidates, keychain: keychain, cache: cache)
        XCTAssertEqual(profiles.catalog, original)
        try cacheResponse(expected, in: cache, responseURL: different.url)
        profiles.recoverKnownProfiles(candidates, keychain: keychain, cache: cache)
        XCTAssertEqual(profiles.catalog, original)
        try cacheResponse(expected, in: cache, status: 403)
        profiles.recoverKnownProfiles(candidates, keychain: keychain, cache: cache)
        XCTAssertEqual(profiles.catalog, original)
        XCTAssertTrue(profiles.restoredIDs.isEmpty)

        try cacheResponse(expected, in: cache)
        profiles.recoverKnownProfiles(candidates, keychain: keychain, cache: cache)
        let recovered = try XCTUnwrap(profiles.catalog.activeConfiguration)
        XCTAssertEqual(recovered.id, account.id)
        XCTAssertEqual(recovered.provider, .geminiNative)
        XCTAssertEqual(recovered.triggerMode, .manualOnly)
        XCTAssertEqual(profiles.restoredIDs, [account.id])
        profiles.recoverKnownProfiles(candidates, keychain: keychain, cache: cache)
        XCTAssertEqual(profiles.catalog.presets.count, original.presets.count + 1)
        XCTAssertEqual(AIRecognitionProfiles(defaults: defaults, backupURL: backup).catalog, profiles.catalog)
    }

    func testRecoveryPreservesExistingConfiguredSelection() throws {
        let (defaults, backup) = try sandbox()
        let profiles = AIRecognitionProfiles(defaults: defaults, backupURL: backup)
        let selected = AIConfiguration(presetName: "新方案", baseURL: "https://recognition.invalid/v1")
        let old = AIConfiguration(), unmatched = AIConfiguration()
        let keychain = InMemoryAIKeychainStore(initialValues: [
            selected.keychainAccount: "fixture-new", old.keychainAccount: "fixture-old",
            unmatched.keychainAccount: "fixture-unmatched"
        ])
        profiles.save(AIConfigurationCatalog(presets: [selected]))
        let cache = URLCache(memoryCapacity: 1_048_576, diskCapacity: 0, directory: nil)
        try cacheResponse(try request("fixture-old"), in: cache)
        profiles.recoverKnownProfiles([selected.id: .now, old.id: .distantPast, unmatched.id: .now],
                                      keychain: keychain, cache: cache)
        XCTAssertEqual(profiles.restoredIDs, [old.id])
        XCTAssertEqual(profiles.catalog.presets.map(\.id), [selected.id, old.id])
        XCTAssertEqual(profiles.catalog.activeConfiguration, selected)
        XCTAssertEqual(AIRecognitionProfiles(defaults: defaults, backupURL: backup).catalog.activeConfiguration, selected)
    }
    func testCustomSelectionWithoutKeySurvivesRecovery() throws {
        let (defaults, backup) = try sandbox()
        let profiles = AIRecognitionProfiles(defaults: defaults, backupURL: backup)
        let selected = AIConfiguration(presetName: "自定义", baseURL: "https://recognition.invalid/v1")
        let old = AIConfiguration()
        let keychain = InMemoryAIKeychainStore(initialValues: [old.keychainAccount: "fixture-old"])
        profiles.save(AIConfigurationCatalog(presets: [selected]))
        let cache = URLCache(memoryCapacity: 1_048_576, diskCapacity: 0, directory: nil)
        try cacheResponse(try request("fixture-old"), in: cache)
        profiles.recoverKnownProfiles([old.id: .now], keychain: keychain, cache: cache)
        XCTAssertEqual(profiles.restoredIDs, [old.id])
        XCTAssertEqual(profiles.catalog.activeConfiguration, selected)
    }
}
