import Foundation
import InkBridgeAuthoring
import InkBridgeKit
import Security
import SwiftUI
import UIKit

extension Notification.Name {
    /// 当内置编程工坊或其他模块请求打开统一 AI 服务商设置页时发出。
    static let inkBridgeOpenUnifiedAISettings = Notification.Name("InkBridgeOpenUnifiedAISettingsNotification")
}

/// 墨页主应用与 `InkBridgeAuthoring`（内置 AI 开发工坊）及 `AIInkCaptureCoordinator` 的统一 AI 模型桥接层。
/// - 实现 `InkAuthoringModelProvider`，单入口统一驱动「笔记识别与画图」「AI 开发与建站」「视觉验收官」。
/// - 启动及前台解锁时自动执行 100% 无损幂等双桶迁移，绝不删除或覆盖既有两套 Keychain / UserDefaults / JSON。
@MainActor
final class UnifiedAIAuthoringBridge: InkAuthoringModelProvider {
    static let shared = UnifiedAIAuthoringBridge()

    let store: UnifiedAIServiceStore

    private let legacyAuthoringReader: @MainActor () -> (fields: [String: Any]?, readFailed: Bool)
    private let onNotifyAuthoringChanged: @MainActor () -> Void
    private let onPresentSettings: @MainActor () -> Void

    private var installed = false
    private var isHandlingWorkshopWriteBack = false
    private nonisolated(unsafe) var lifecycleObservers: [NSObjectProtocol] = []

    init(
        store: UnifiedAIServiceStore = .shared,
        legacyAuthoringReader: (@MainActor () -> (fields: [String: Any]?, readFailed: Bool))? = nil,
        onNotifyAuthoringChanged: (@MainActor () -> Void)? = nil,
        onPresentSettings: (@MainActor () -> Void)? = nil
    ) {
        self.store = store
        self.legacyAuthoringReader = legacyAuthoringReader ?? { Self.readLegacyAuthoringWithLockDetection() }
        self.onNotifyAuthoringChanged = onNotifyAuthoringChanged ?? {
            InkAuthoringViewController.notifyUnifiedModelConfigChanged()
        }
        self.onPresentSettings = onPresentSettings ?? { Self.presentUnifiedSettingsModal() }
        wireStoreCallbacks()
    }

    deinit {
        for token in lifecycleObservers {
            NotificationCenter.default.removeObserver(token)
        }
    }

    /// 在应用启动阶段挂接统一 AI 服务商桥接（幂等，重复调用无副作用）。
    static func install() {
        shared.installIfNeeded()
    }

    func installIfNeeded() {
        guard !installed else { return }
        installed = true

        // 单元测试宿主环境下不触碰本机真实 Keychain 与生产文件，由单测显式构造隔离实例测试。
        let testing = LaunchOptions.usesTestStorage || NSClassFromString("XCTestCase") != nil
        guard !testing else { return }

        let unifiedKeychain = store.unifiedKeychain
        AIVisionClient.setDefaultUnifiedKeyResolver { profileID in
            try unifiedKeychain.loadAPIKey(for: "profile.\(profileID.uuidString.lowercased())")
        }

        let capturedStore = store
        AIRecognitionProfiles.unifiedCatalogProvider = {
            let catalog = capturedStore.projectedRecognitionCatalog()
            return catalog.presets.isEmpty ? nil : catalog
        }
        AIRecognitionProfiles.onExternalCatalogSave = { catalog in
            capturedStore.importExternalRecognitionCatalog(catalog)
        }

        InkAuthoringViewController.sharedModelProvider = self
        let outcome = runMigrationIfNeeded()
        if !outcome.didMutateStore {
            // 后续启动无需重复迁移时，也同步通知已创建的识别协调器切换至统一服务商池投影
            NotificationCenter.default.post(name: .inkBridgeAIConfigurationDidChange, object: nil, userInfo: nil)
        }
        installLifecycleObservers()
    }

    /// 执行（或解锁后补跑）100% 无损幂等双桶迁移。
    @discardableResult
    func runMigrationIfNeeded() -> AIMigrationOutcome {
        let shouldReadLegacyB = !store.migrationState.bucketBMigrated
        if shouldReadLegacyB {
            let legacyB = legacyAuthoringReader()
            return store.migrateLegacyIfNeeded(
                legacyAuthoringFields: legacyB.fields,
                legacyAuthoringReadFailed: legacyB.readFailed
            )
        }
        return store.migrateLegacyIfNeeded(legacyAuthoringFields: nil, legacyAuthoringReadFailed: false)
    }

    // MARK: - InkAuthoringModelProvider

    func loadAuthoringConnectionFields() -> [String: Any]? {
        _ = runMigrationIfNeeded()
        return store.loadAuthoringConnectionFields()
    }

    func loadCriticConnectionFields() -> [String: Any]? {
        _ = runMigrationIfNeeded()
        return store.loadCriticConnectionFields()
    }

    func listUnifiedProfiles() -> [InkAuthoringModelProfileSummary] {
        _ = runMigrationIfNeeded()
        return store.profiles.map { profile in
            InkAuthoringModelProfileSummary(
                id: profile.id.uuidString,
                name: profile.name,
                provider: profile.provider.rawValue,
                baseURL: profile.baseURL,
                defaultModel: profile.defaultModel,
                cachedModels: profile.cachedModels,
                auth: profile.auth.rawValue,
                hasKey: store.hasAPIKey(for: profile.id)
            )
        }
    }

    func selectUnifiedProfile(role: String, profileID: String, model: String?) throws -> [String: Any] {
        _ = runMigrationIfNeeded()
        isHandlingWorkshopWriteBack = true
        defer { isHandlingWorkshopWriteBack = false }
        return try store.selectUnifiedProfile(role: role, profileID: profileID, model: model)
    }

    func saveAuthoringConnectionFields(_ fields: [String: Any]) throws {
        _ = runMigrationIfNeeded()
        isHandlingWorkshopWriteBack = true
        defer { isHandlingWorkshopWriteBack = false }
        try store.saveAuthoringConnectionFields(fields)
    }

    func openUnifiedAISettings() {
        NotificationCenter.default.post(name: .inkBridgeOpenUnifiedAISettings, object: nil)
        onPresentSettings()
    }

    // MARK: - 回调绑定与前台解锁补迁

    private func wireStoreCallbacks() {
        store.onRecognitionBindingChanged = { _ in
            NotificationCenter.default.post(
                name: .inkBridgeAIConfigurationDidChange,
                object: nil,
                userInfo: nil
            )
        }
        store.onAuthoringOrCriticBindingChanged = { [weak self] in
            guard let self, !self.isHandlingWorkshopWriteBack else { return }
            self.onNotifyAuthoringChanged()
        }
    }

    private func installLifecycleObservers() {
        let center = NotificationCenter.default
        let activeToken = center.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.runMigrationIfNeeded()
            }
        }
        let unlockToken = center.addObserver(
            forName: UIApplication.protectedDataDidBecomeAvailableNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.store.invalidateAPIKeyPresenceCache()
                self?.runMigrationIfNeeded()
            }
        }
        lifecycleObservers = [activeToken, unlockToken]
    }

    /// 严格只读探测旧桶 B（`com.inkbridge.authoring.model / connection.v1`），精准区分「设备锁屏不可读」与「确实无旧记录」。
    static func readLegacyAuthoringWithLockDetection() -> (fields: [String: Any]?, readFailed: Bool) {
        if !UIApplication.shared.isProtectedDataAvailable {
            return (nil, true)
        }
        if let fields = InkAuthoringViewController.readLegacyKeychainConnection() {
            return (fields, false)
        }
        let probeQuery: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: "com.inkbridge.authoring.model",
            kSecAttrAccount: "connection.v1",
            kSecAttrSynchronizable: false,
            kSecReturnAttributes: true,
            kSecMatchLimit: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(probeQuery as CFDictionary, &item)
        if status == errSecItemNotFound {
            return (nil, false)
        }
        // 条目存在或系统钥匙串处于锁定/受限状态，暂不标为已迁移，等待解锁后自动补迁
        return (nil, true)
    }

    /// 在当前最顶层窗口之上展示统一 AI 设置页（兼容全屏工坊、分屏工坊与书架主界面）。
    private static func presentUnifiedSettingsModal() {
        guard let windowScene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive })
            ?? UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
              let rootVC = windowScene.windows.first(where: { $0.isKeyWindow })?.rootViewController
            ?? windowScene.windows.first?.rootViewController else {
            return
        }

        var topVC = rootVC
        while let presented = topVC.presentedViewController, !presented.isBeingDismissed {
            topVC = presented
        }
        if topVC is any UnifiedAISettingsSheetMarker {
            return
        }

        let content = InkBridgeSettingsModalView(initialTab: .aiAssistant)
            .appModels(AppModel.shared)
        let host = UnifiedAISettingsHostingController(rootView: content)
        host.modalPresentationStyle = .pageSheet
        if let sheet = host.sheetPresentationController {
            sheet.detents = [.large()]
            sheet.prefersGrabberVisible = false
            sheet.preferredCornerRadius = 18
        }
        topVC.present(host, animated: true)
    }
}

private protocol UnifiedAISettingsSheetMarker: AnyObject {}

/// 标记由统一桥接拉起的设置页宿主，防止连续点击重复叠层弹出。
private final class UnifiedAISettingsHostingController<Content: View>: UIHostingController<Content>, UnifiedAISettingsSheetMarker {}
