import Foundation
import InkBridgeAuthoring
import InkBridgeKit
import XCTest
@testable import OwlLuna

@MainActor
final class UnifiedAIBridgeTests: XCTestCase {

    private func makeIsolatedBridge(
        legacyAuthoringReader: @escaping @MainActor () -> (fields: [String: Any]?, readFailed: Bool) = { (nil, false) },
        onAuthoringChanged: @escaping @MainActor () -> Void = {},
        onPresentSettings: @escaping @MainActor () -> Void = {}
    ) throws -> (
        bridge: UnifiedAIAuthoringBridge,
        store: UnifiedAIServiceStore,
        unifiedKeychain: InMemoryAIKeychainStore,
        legacyKeychain: InMemoryAIKeychainStore,
        legacyDefaults: UserDefaults
    ) {
        let suiteName = "UnifiedAIBridgeTests-\(UUID().uuidString)"
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suiteName, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock {
            UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: directory)
        }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let unifiedKC = InMemoryAIKeychainStore()
        let legacyKC = InMemoryAIKeychainStore()
        let store = UnifiedAIServiceStore(
            storageURL: directory.appendingPathComponent("UnifiedAIProfiles.v1.json"),
            unifiedKeychain: unifiedKC,
            legacyRecognitionKeychain: legacyKC,
            legacyRecognitionDefaults: defaults,
            legacyRecognitionBackupURL: directory.appendingPathComponent("RecognitionProfiles.json")
        )
        let bridge = UnifiedAIAuthoringBridge(
            store: store,
            legacyAuthoringReader: legacyAuthoringReader,
            onNotifyAuthoringChanged: onAuthoringChanged,
            onPresentSettings: onPresentSettings
        )
        return (bridge, store, unifiedKC, legacyKC, defaults)
    }

    @MainActor
    private final class Counters {
        var authoringNotifyCount = 0
        var openSettingsCount = 0
        var unlocked = false
    }

    func testAuthoringModelProviderContractRoundTripAndZeroKeyLeakInSummaries() throws {
        let counters = Counters()
        let ctx = try makeIsolatedBridge(
            onAuthoringChanged: { counters.authoringNotifyCount += 1 },
            onPresentSettings: { counters.openSettingsCount += 1 }
        )

        let pOpenAI = AIServiceProfile(
            name: "主力 OpenAI",
            provider: .openai,
            baseURL: "https://hub.example.com/v1",
            defaultModel: "gpt-4o",
            cachedModels: ["gpt-4o", "gpt-5.2"]
        )
        let pClaude = AIServiceProfile(
            name: "视觉验收 Claude",
            provider: .anthropic,
            baseURL: "https://api.anthropic.com/v1",
            defaultModel: "claude-sonnet-4-20250514",
            cachedModels: ["claude-sonnet-4-20250514"]
        )
        try ctx.store.upsertProfile(pOpenAI, apiKey: "sk-secret-openai-999")
        try ctx.store.upsertProfile(pClaude, apiKey: "sk-secret-claude-888")

        // listUnifiedProfiles 返回 InkAuthoringModelProfileSummary 且绝不泄漏明文密钥
        let summaries = ctx.bridge.listUnifiedProfiles()
        XCTAssertEqual(summaries.count, 2)
        let encodedSummaries = String(data: try JSONEncoder().encode(summaries), encoding: .utf8) ?? ""
        XCTAssertFalse(encodedSummaries.contains("sk-secret-openai-999"))
        XCTAssertFalse(encodedSummaries.contains("sk-secret-claude-888"))
        XCTAssertTrue(summaries.allSatisfy(\.hasKey))

        // 视觉验收官默认跟随开发模型 -> loadCriticConnectionFields 返回 nil
        XCTAssertNil(ctx.bridge.loadCriticConnectionFields())

        // 通过协议为 authoring / critic 选择统一池方案（不触发重入通知）
        let notifyBeforeSelect = counters.authoringNotifyCount
        let selectedAuthoring = try ctx.bridge.selectUnifiedProfile(
            role: "authoring",
            profileID: pOpenAI.id.uuidString,
            model: "gpt-5.2"
        )
        XCTAssertEqual(selectedAuthoring["model"] as? String, "gpt-5.2")
        XCTAssertEqual(selectedAuthoring["key"] as? String, "sk-secret-openai-999")
        XCTAssertEqual(counters.authoringNotifyCount, notifyBeforeSelect, "工坊内主动切换不得同步重入触发 notifyUnifiedModelConfigChanged")

        let selectedCritic = try ctx.bridge.selectUnifiedProfile(
            role: "critic",
            profileID: pClaude.id.uuidString,
            model: "claude-sonnet-4-20250514"
        )
        XCTAssertEqual(selectedCritic["provider"] as? String, "anthropic")
        XCTAssertEqual(selectedCritic["key"] as? String, "sk-secret-claude-888")
        XCTAssertNotNil(ctx.bridge.loadCriticConnectionFields())

        // 重置视觉验收官跟随开发模型：返回空字典以通知 WorkshopConnection 清除独立 criticGateway
        let resetCritic = try ctx.bridge.selectUnifiedProfile(role: "critic", profileID: "follow", model: nil)
        XCTAssertTrue(resetCritic.isEmpty)
        XCTAssertNil(ctx.bridge.loadCriticConnectionFields())

        // 工坊反向写回 saveAuthoringConnectionFields：保留同服务商上识别角色模型，不重入通知
        try ctx.bridge.saveAuthoringConnectionFields([
            "provider": "openai",
            "baseURL": "https://hub.example.com/v1",
            "model": "gpt-5.2-codex",
            "key": "sk-secret-openai-999",
            "output": 16384
        ])
        XCTAssertEqual(ctx.store.resolvedRecognitionModel(), "gpt-4o")
        XCTAssertEqual(ctx.store.resolvedAuthoringModel(), "gpt-5.2-codex")
        XCTAssertEqual(ctx.bridge.loadAuthoringConnectionFields()?["output"] as? Int, 16384)
        XCTAssertEqual(counters.authoringNotifyCount, notifyBeforeSelect)

        // 从外部（如设置页）修改 authoring 绑定时，正确触发 notifyUnifiedModelConfigChanged
        ctx.store.updateAuthoringBinding { $0.modelOverride = "gpt-5.2" }
        XCTAssertEqual(counters.authoringNotifyCount, notifyBeforeSelect + 1)

        // openUnifiedAISettings 发出通知并触发弹窗回调
        let notified = expectation(forNotification: .inkBridgeOpenUnifiedAISettings, object: nil)
        ctx.bridge.openUnifiedAISettings()
        wait(for: [notified], timeout: 1.0)
        XCTAssertEqual(counters.openSettingsCount, 1)
    }

    func testBridgeRetriesLockedBucketBMigrationOnUnlockAndExposesFields() throws {
        let counters = Counters()
        let ctx = try makeIsolatedBridge(legacyAuthoringReader: {
            if !counters.unlocked {
                return (nil, true)
            }
            return ([
                "provider": "deepseek",
                "baseURL": "https://api.deepseek.com",
                "model": "deepseek-chat",
                "key": "sk-legacy-b-key"
            ], false)
        })

        // 锁屏首次启动：桶 B 未标记完成，loadAuthoringConnectionFields 为空
        let first = ctx.bridge.runMigrationIfNeeded()
        XCTAssertTrue(first.bucketBReadFailed)
        XCTAssertFalse(ctx.store.migrationState.bucketBMigrated)
        XCTAssertNil(ctx.bridge.loadAuthoringConnectionFields())

        // 解锁后进入工坊或前台自动补迁
        counters.unlocked = true
        let fields = try XCTUnwrap(ctx.bridge.loadAuthoringConnectionFields())
        XCTAssertTrue(ctx.store.migrationState.bucketBMigrated)
        XCTAssertEqual(fields["provider"] as? String, "deepseek")
        XCTAssertEqual(fields["model"] as? String, "deepseek-chat")
        XCTAssertEqual(fields["key"] as? String, "sk-legacy-b-key")
    }
}
