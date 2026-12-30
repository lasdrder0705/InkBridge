import Foundation
import XCTest
@testable import InkBridgeKit

@MainActor
final class TeachingAccessTests: XCTestCase {
    func testDefaultRecognitionUsesInjectedKeychainOffMainAndNeverCaches() async throws {
        let keys = TeachingKeychainProbe()
        let store = UnifiedAIServiceStore(storageURL: nil, unifiedKeychain: keys)
        let profile = AIServiceProfile(name: "识别")
        try store.upsertProfile(profile, apiKey: "first")
        let first = await store.resolveTeachingAccess()
        XCTAssertEqual(first?.profile.id, profile.id)
        XCTAssertEqual(first?.apiKey, "first")
        try store.saveAPIKey("second", for: profile.id)
        let second = await store.resolveTeachingAccess()
        XCTAssertEqual(second?.apiKey, "second")
        XCTAssertEqual(keys.accounts, [profile.keychainAccount, profile.keychainAccount])
        XCTAssertFalse(keys.didReadOnMain)
    }

    func testAutomaticRealtimePrefersNativeThenRecognitionThenAuthoringWithoutRereads() async throws {
        let keys = TeachingKeychainProbe()
        let store = UnifiedAIServiceStore(storageURL: nil, unifiedKeychain: keys)
        let recognition = AIServiceProfile(name: "识别")
        let other = AIServiceProfile(name: "其他")
        let authoring = AIServiceProfile(name: "开发")
        let native = AIServiceProfile(name: "实时", defaultModel: "gpt-realtime")
        for profile in [recognition, other, authoring, native] {
            try store.upsertProfile(profile, apiKey: profile.name)
        }
        store.updateAuthoringBinding { $0.profileID = authoring.id }
        store.updateTeachingBinding { $0.followMode = .followRealtimeVoice }
        XCTAssertNil(store.bindings.realtimeVoice.profileID)
        XCTAssertTrue(keys.accounts.isEmpty)

        let priority = [native, recognition, authoring, other]
        for expected in priority {
            let before = keys.accounts.count
            let access = await store.resolveTeachingAccess()
            XCTAssertEqual(access?.profile.id, expected.id)
            XCTAssertEqual(access?.apiKey, expected.name)
            let accounts = keys.accounts.dropFirst(before)
            XCTAssertEqual(accounts.count, Set(accounts).count)
            XCTAssertEqual(accounts.last, expected.keychainAccount)
            try keys.deleteAPIKey(for: expected.keychainAccount)
        }
        let before = keys.accounts.count
        let noKey = await store.resolveTeachingAccess()
        XCTAssertNil(noKey)
        XCTAssertEqual(Array(keys.accounts.dropFirst(before)), priority.map(\.keychainAccount))
        XCTAssertFalse(keys.didReadOnMain)
    }

    func testExplicitBindingsDoNotFallThroughAndRespectAuthAndLoopback() async throws {
        let keys = TeachingKeychainProbe()
        let store = UnifiedAIServiceStore(storageURL: nil, unifiedKeychain: keys)
        let primary = AIServiceProfile(name: "主力")
        let noKey = AIServiceProfile(name: "未配置")
        let anonymous = AIServiceProfile(name: "免鉴权", auth: .none)
        let local = AIServiceProfile(name: "本机", baseURL: "http://127.0.0.1:8080")
        try store.upsertProfile(primary, apiKey: "primary")
        for profile in [noKey, anonymous, local] { try store.upsertProfile(profile) }
        store.updateRealtimeVoiceBinding { $0.profileID = noKey.id }
        store.updateTeachingBinding { $0.followMode = .followRealtimeVoice }
        let missing = await store.resolveTeachingAccess()
        XCTAssertNil(missing)
        store.updateTeachingBinding {
            $0.followMode = .custom
            $0.profileID = anonymous.id
        }
        let withoutAuth = await store.resolveTeachingAccess()
        XCTAssertEqual(withoutAuth?.apiKey, "")
        XCTAssertEqual(keys.accounts, [noKey.keychainAccount])
        store.updateTeachingBinding { $0.profileID = local.id }
        let localAccess = await store.resolveTeachingAccess()
        XCTAssertEqual(localAccess?.apiKey, "")
        try store.saveAPIKey("local", for: local.id)
        let localAuthenticated = await store.resolveTeachingAccess()
        XCTAssertEqual(localAuthenticated?.apiKey, "local")
        store.updateTeachingBinding { $0.isEnabled = false }
        let disabled = await store.resolveTeachingAccess()
        XCTAssertNil(disabled)
        XCTAssertFalse(keys.didReadOnMain)
    }

    func testCancellationWhileBlockedDropsResultAndStopsScanning() async throws {
        let keys = TeachingKeychainProbe(blockFirstRead: true)
        let store = UnifiedAIServiceStore(storageURL: nil, unifiedKeychain: keys)
        let first = AIServiceProfile(name: "未配置")
        try store.upsertProfile(first)
        try store.upsertProfile(AIServiceProfile(name: "其他"), apiKey: "other")
        store.updateTeachingBinding { $0.followMode = .followRealtimeVoice }
        let pending = Task { await store.resolveTeachingAccess() }
        try await keys.waitForRead()
        pending.cancel()
        keys.release()
        let access = await pending.value
        XCTAssertNil(access)
        XCTAssertEqual(keys.accounts, [first.keychainAccount])
        XCTAssertFalse(keys.didReadOnMain)
    }

    func testChangedBindingOrEndpointInvalidatesPendingKey() async throws {
        for changeEndpoint in [false, true] {
            let keys = TeachingKeychainProbe(blockFirstRead: true)
            let store = UnifiedAIServiceStore(storageURL: nil, unifiedKeychain: keys)
            var profile = AIServiceProfile(name: "原方案")
            let other = AIServiceProfile(name: "另一个方案")
            try store.upsertProfile(profile, apiKey: "original")
            try store.upsertProfile(other, apiKey: "other")
            if changeEndpoint {
                store.updateTeachingBinding { $0.followMode = .followRealtimeVoice }
            }
            let pending = Task { await store.resolveTeachingAccess() }
            try await keys.waitForRead()
            if changeEndpoint {
                profile.baseURL = "https://changed.example.invalid/v1"
                try store.upsertProfile(profile)
            } else {
                store.updateRecognitionBinding { $0.profileID = other.id }
                store.updateRecognitionBinding { $0.profileID = profile.id }
            }
            keys.release()
            let stale = await pending.value
            XCTAssertNil(stale)
            XCTAssertEqual(keys.accounts, [profile.keychainAccount])
            XCTAssertFalse(keys.didReadOnMain)
        }
    }

    func testLessonTTSRequiresOptInBeforeReadingAnyAccount() async throws {
        let keys = TeachingKeychainProbe()
        let store = UnifiedAIServiceStore(storageURL: nil, unifiedKeychain: keys)
        try store.upsertProfile(AIServiceProfile(name: "语音", provider: .google), apiKey: "test")
        let disabled = await RealtimeTransportFactory.resolveLessonCloudTTSCredentials(from: store)
        XCTAssertTrue(disabled.isEmpty)
        XCTAssertTrue(keys.accounts.isEmpty)
    }

    func testLessonTTSAutoSelectionReadsEachAccountAtMostOnceInBackground() async throws {
        let keys = TeachingKeychainProbe()
        let store = UnifiedAIServiceStore(storageURL: nil, unifiedKeychain: keys)
        let deep = AIServiceProfile(name: "备用", provider: .deepseek)
        let empty = AIServiceProfile(name: "未配置的实时语音", provider: .google, defaultModel: "gemini-live")
        let other = AIServiceProfile(name: "同址旧方案", provider: .openai)
        let google = AIServiceProfile(name: "语音", provider: .google, defaultModel: "gemini-flash")
        let preferred = AIServiceProfile(name: "首选", provider: .openai, defaultModel: "gpt-realtime")
        let textOnly = AIServiceProfile(name: "仅文本", baseURL: "https://mock.invalid/coding/v1")
        for item in [deep, empty, other, google, preferred, textOnly] {
            try store.upsertProfile(item, apiKey: item.id == empty.id ? nil : item.name)
        }
        store.updateRealtimeVoiceBinding { $0.allowPaidCloudTTS = true }
        let result = await RealtimeTransportFactory.resolveLessonCloudTTSCredentials(from: store)
        XCTAssertEqual(result.map(\.provider), [.gemini, .openAI, .deepSeek])
        XCTAssertEqual(result.compactMap(\.profileID), [google.id, preferred.id, deep.id])
        XCTAssertEqual(result.map(\.apiKey), [google.name, preferred.name, deep.name])
        XCTAssertEqual(keys.accounts.count, Set(keys.accounts).count)
        XCTAssertEqual(Array(keys.accounts.prefix(2)), [empty.keychainAccount, preferred.keychainAccount])
        XCTAssertFalse(keys.accounts.contains(textOnly.keychainAccount))
        XCTAssertFalse(keys.didReadOnMain)
    }

    func testLessonTTSExplicitSelectionMatchesManualScanAndKeepsKeylessEndpoints() async throws {
        let keys = TeachingKeychainProbe()
        let store = UnifiedAIServiceStore(storageURL: nil, unifiedKeychain: keys)
        let manual = UnifiedAIServiceStore(storageURL: nil, unifiedKeychain: InMemoryAIKeychainStore())
        let first = AIServiceProfile(name: "同址旧方案")
        let selected = AIServiceProfile(name: "首选")
        let local = AIServiceProfile(name: "回环", baseURL: "http://127.0.0.1:5500/v1")
        let noAuth = AIServiceProfile(name: "免鉴权", provider: .google, auth: .none)
        for pool in [store, manual] {
            try pool.upsertProfile(first, apiKey: "first")
            try pool.upsertProfile(selected, apiKey: "second")
            try pool.upsertProfile(local)
            try pool.upsertProfile(noAuth)
            pool.updateRealtimeVoiceBinding { $0.profileID = selected.id }
        }
        // 其他客户端仍可显式执行原来的只读检查，它本身不触发合成。
        let baseline = RealtimeTransportFactory.resolveCloudTTSCredentials(from: manual, preferredProfileID: selected.id)
        store.updateRealtimeVoiceBinding { $0.allowPaidCloudTTS = true }
        let result = await RealtimeTransportFactory.resolveLessonCloudTTSCredentials(from: store)
        XCTAssertEqual(result, baseline)
        XCTAssertEqual(result.compactMap(\.profileID), [noAuth.id, selected.id, local.id])
        XCTAssertEqual(result.map(\.apiKey), ["", "second", ""])
        XCTAssertFalse(keys.accounts.contains(noAuth.keychainAccount))
        XCTAssertFalse(keys.didReadOnMain)
    }

    func testLessonTTSCancellationRevocationAndEndpointSwitchDiscardBlockedResults() async throws {
        enum Change: CaseIterable { case cancel, revoke, switchProfile, editEndpoint }
        for change in Change.allCases {
            let keys = TeachingKeychainProbe(blockFirstRead: true)
            let store = UnifiedAIServiceStore(storageURL: nil, unifiedKeychain: keys)
            var first = AIServiceProfile(name: "语音", provider: .google)
            let other = AIServiceProfile(name: "其他")
            try store.upsertProfile(first, apiKey: "old")
            try store.upsertProfile(other, apiKey: "other")
            store.updateRealtimeVoiceBinding {
                $0.profileID = first.id
                $0.allowPaidCloudTTS = true
            }
            let pending = Task { await RealtimeTransportFactory.resolveLessonCloudTTSCredentials(from: store) }
            try await keys.waitForRead()
            switch change {
            case .cancel: pending.cancel()
            case .revoke: store.updateRealtimeVoiceBinding { $0.allowPaidCloudTTS = false }
            case .switchProfile: store.updateRealtimeVoiceBinding { $0.profileID = other.id }
            case .editEndpoint:
                first.baseURL = "https://changed.example.invalid/"
                try store.upsertProfile(first)
            }
            keys.release()
            let stale = await pending.value
            XCTAssertTrue(stale.isEmpty)
            XCTAssertFalse(keys.didReadOnMain)
            if change == .cancel { XCTAssertEqual(keys.accounts, [first.keychainAccount]) }
        }
    }
}

private final class TeachingKeychainProbe: AIKeychainStoring, @unchecked Sendable {
    private let memory = InMemoryAIKeychainStore()
    private let lock = NSLock()
    private var reads = [String]()
    private var mainThreadRead = false
    private let gate: DispatchSemaphore?

    init(blockFirstRead: Bool = false) {
        gate = blockFirstRead ? DispatchSemaphore(value: 0) : nil
    }

    var accounts: [String] { lock.withLock { reads } }
    var didReadOnMain: Bool { lock.withLock { mainThreadRead } }

    func waitForRead() async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while accounts.isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(1))
        }
        XCTAssertFalse(accounts.isEmpty)
    }

    func release() { gate?.signal() }

    func loadAPIKey(for account: String) throws -> String? {
        let first = lock.withLock {
            mainThreadRead = mainThreadRead || Thread.isMainThread
            reads.append(account)
            return reads.count == 1
        }
        if first, !Thread.isMainThread, let gate {
            XCTAssertEqual(gate.wait(timeout: .now() + 3), .success)
        }
        return try memory.loadAPIKey(for: account)
    }

    func saveAPIKey(_ apiKey: String, for account: String) throws {
        try memory.saveAPIKey(apiKey, for: account)
    }

    func deleteAPIKey(for account: String) throws {
        try memory.deleteAPIKey(for: account)
    }
}
