import Foundation
import Security

@MainActor
protocol ModelConnectionStoring {
    func read() throws -> Data?
    func save(_ data: Data) throws
    func remove() throws
}

/// 编程模型使用独立钥匙串条目，地址和密钥始终一起更新。
private struct DeviceModelStore: ModelConnectionStoring {
    private var query: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword,
         kSecAttrService: "com.inkbridge.authoring.model",
         kSecAttrAccount: "connection.v1",
         kSecAttrSynchronizable: false]
    }

    func read() throws -> Data? {
        var lookup = query
        lookup[kSecReturnData] = true
        lookup[kSecMatchLimit] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = item as? Data else { throw StorageError.read }
        return bytes
    }

    func save(_ data: Data) throws {
        let values: [CFString: Any] = [
            kSecValueData: data,
            kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        var status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(values) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw StorageError.write }
    }

    func remove() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw StorageError.remove }
    }
}

private enum StorageError: LocalizedError {
    case read, write, remove, unifiedUnavailable
    var errorDescription: String? {
        switch self {
        case .read: return "未能恢复本机连接。请解锁后重新打开课件工坊，或清除连接后重新设置。"
        case .write: return "未能保存到本机钥匙串。请重试，或取消勾选后仅在本次运行中使用。"
        case .remove: return "未能移除本机保存的连接。原设置仍然有效，请解锁后重试。"
        case .unifiedUnavailable: return "当前未连接到墨页统一 AI 设置。"
        }
    }
}

/// 只有内嵌课件工坊可选择持久化。独立开发版和离线测试不访问系统钥匙串。
@MainActor
final class WorkshopConnection {
    private struct RunSnapshot {
        let authoringID: String?
        let authoring: ModelGateway?
        let criticID: String?
        let critic: ModelGateway?
    }

    let gateway: ModelGateway
    private let store: ModelConnectionStoring?
    private let providerLookup: () -> (any InkAuthoringModelProvider)?
    private var runs: [String: RunSnapshot] = [:]
    private(set) var fields: [String: Any]?
    private(set) var criticGateway: ModelGateway?
    private(set) var criticFields: [String: Any]?
    private(set) var warning: String?

    var hasUnifiedProvider: Bool { providerLookup() != nil }

    static func readLegacyKeychainConnection() -> [String: Any]? {
        guard let bytes = try? DeviceModelStore().read(),
              let settings = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              settings["baseURL"] is String else {
            return nil
        }
        return settings
    }

    init(gateway: ModelGateway? = nil, store: ModelConnectionStoring? = nil,
         unifiedProvider: (() -> (any InkAuthoringModelProvider)?)? = nil) {
        self.gateway = gateway ?? ModelGateway()
        let isCustomIsolated = gateway != nil || store != nil
        self.providerLookup = unifiedProvider ?? (isCustomIsolated ? { nil } : { AuthoringBridgeHub.activeModelProvider })
        #if os(iOS) && SWIFT_PACKAGE && !LAB_QA
        let production = gateway == nil && ProcessInfo.processInfo.environment["INKBRIDGE_AUTHORING_LOCAL_CHECK"] != "1"
        self.store = store ?? (production ? DeviceModelStore() : nil)
        #else
        self.store = store
        #endif
    }

    // 只接受编辑器实际使用的枚举、数量和模型能力。绝不透传整个参数/目录对象。
    private static func options(_ args: [String: Any]) -> [String: Any] {
        var result: [String: Any] = [:]
        if let mode = args["mode"] as? String, ["text", "native"].contains(mode) { result["mode"] = mode }
        if let token = args["tokenField"] as? String, ["auto", "legacy", "completion"].contains(token) {
            result["tokenField"] = token
        }
        if let output = args["output"] as? Int, [0,1024,2048,4096,8192,16384,32768,65536,131072].contains(output) {
            result["output"] = output
        }
        if let profileID = args["profileID"] as? String, !profileID.isEmpty, profileID.utf8.count <= 160 {
            result["profileID"] = profileID
        }
        if let profileName = args["profileName"] as? String, !profileName.isEmpty, profileName.utf8.count <= 160 {
            result["profileName"] = profileName
        }
        if let info = args["info"] as? [String: Any] {
            var caps: [String: Any] = [:]
            if let vision = info["vision"] as? Bool { caps["vision"] = vision }
            if let n = info["context"] as? Int, (1024...16_777_216).contains(n) { caps["context"] = n }
            if let kind = info["reasoning"] as? String, ["nested", "effort"].contains(kind) { caps["reasoning"] = kind }
            if !caps.isEmpty { result["info"] = caps }
        }
        return result
    }

    private func activate(_ connection: [String: Any], options: [String: Any], remember: Bool, unified: Bool = false) -> [String: Any] {
        var result = connection.merging(options) { $1 }
        result["connectionID"] = UUID().uuidString
        result["remember"] = remember
        if unified { result["unified"] = true }
        fields = result
        warning = nil
        return result
    }

    private func loadCritic(from raw: [String: Any]?) {
        guard let raw else {
            criticGateway?.clear()
            criticGateway = nil
            criticFields = nil
            return
        }
        let target = gateway.makeSibling()
        do {
            let configured = try target.configure(raw)
            var result = configured.merging(Self.options(raw)) { $1 }
            result["connectionID"] = UUID().uuidString
            result["role"] = "critic"
            result["unified"] = true
            criticGateway?.clear()
            criticGateway = target
            criticFields = result
        } catch {
            criticGateway?.clear()
            criticGateway = nil
            criticFields = nil
        }
    }

    @discardableResult
    func reloadFromUnifiedProvider() -> [String: Any]? {
        guard let provider = providerLookup() else { return fields }
        loadCritic(from: provider.loadCriticConnectionFields())
        if let settings = provider.loadAuthoringConnectionFields() {
            do {
                let connection = try gateway.configure(settings)
                return activate(connection, options: Self.options(settings), remember: true, unified: true)
            } catch {
                warning = error.localizedDescription
                return nil
            }
        }
        return fields
    }

    func listUnifiedProfiles() -> [[String: Any]] {
        providerLookup()?.listUnifiedProfiles().map(\.dictionary) ?? []
    }

    func openUnifiedAISettings() {
        providerLookup()?.openUnifiedAISettings()
    }

    func selectUnifiedProfile(role: String, profileID: String, model: String?) throws -> [String: Any] {
        guard let provider = providerLookup() else {
            throw StorageError.unifiedUnavailable
        }
        let selected = try provider.selectUnifiedProfile(role: role, profileID: profileID, model: model)
        if role == "critic" {
            loadCritic(from: selected.isEmpty ? provider.loadCriticConnectionFields() : selected)
        } else {
            let connection = try gateway.configure(selected)
            _ = activate(connection, options: Self.options(selected), remember: true, unified: true)
            loadCritic(from: provider.loadCriticConnectionFields())
        }
        var payload: [String: Any] = [
            "profiles": listUnifiedProfiles(),
            "hasUnifiedProvider": true
        ]
        if let fields { payload["config"] = fields }
        if let criticFields { payload["critic"] = criticFields }
        return payload
    }

    func restoreIfNeeded() {
        if let provider = providerLookup() {
            loadCritic(from: provider.loadCriticConnectionFields())
            if fields == nil, let settings = provider.loadAuthoringConnectionFields() {
                do {
                    let connection = try gateway.configure(settings)
                    _ = activate(connection, options: Self.options(settings), remember: true, unified: true)
                    return
                } catch {
                    warning = error.localizedDescription
                }
            }
        }
        guard fields == nil, let store else { return }
        do {
            guard let bytes = try store.read() else { warning = nil; return }
            guard let settings = try JSONSerialization.jsonObject(with: bytes) as? [String: Any],
                  settings["baseURL"] is String, settings["key"] is String else { throw StorageError.read }
            // 重用原生地址、模型和认证校验，阻止路径规范化或协议默认值变化将密钥发往另一接口。
            let connection = try gateway.configure(settings) { next in
                guard next.service.baseURL == settings["baseURL"] as? String,
                      next.service.modelPath == settings["resolvedModelPath"] as? String,
                      next.service.listPath == settings["resolvedListPath"] as? String,
                      next.service.auth.rawValue == settings["resolvedAuth"] as? String else { throw StorageError.read }
            }
            _ = activate(connection, options: Self.options(settings), remember: true)
        } catch {
            warning = StorageError.read.errorDescription
        }
    }

    func configure(_ args: [String: Any]) throws -> [String: Any] {
        let remember = args["remember"] as? Bool == true
        let options = Self.options(args)
        let provider = providerLookup()
        let connection = try gateway.configure(args) { next in
            if remember {
                var settings = next.fields.merging(options) { $1 }
                settings["key"] = next.service.key
                settings["resolvedModelPath"] = next.service.modelPath
                settings["resolvedListPath"] = next.service.listPath
                settings["resolvedAuth"] = next.service.auth.rawValue
                if let provider {
                    try provider.saveAuthoringConnectionFields(settings)
                } else {
                    guard let store else { throw StorageError.write }
                    do { try store.save(JSONSerialization.data(withJSONObject: settings)) }
                    catch { throw StorageError.write }
                }
            } else if provider == nil, fields?["remember"] as? Bool == true || warning != nil {
                try removeSaved()
            }
        }
        return activate(connection, options: options, remember: remember, unified: provider != nil && remember)
    }

    private func removeSaved() throws {
        do { try store?.remove() }
        catch { throw StorageError.remove }
    }

    // runID 含原生窗口前缀。检查和离线示例也能开始，但无授权或过期的窗口不能借用新密钥。
    func beginRun(_ runID: String, connectionID: String?) {
        guard runs[runID] == nil else { return }
        let authoringMatch = connectionID != nil && connectionID == fields?["connectionID"] as? String
        let authoringSnap = authoringMatch ? gateway.snapshotForRun() : nil
        let criticID = criticFields?["connectionID"] as? String
        let criticSnap = criticID != nil ? criticGateway?.snapshotForRun() : nil
        guard authoringSnap != nil || criticSnap != nil else { return }
        runs[runID] = RunSnapshot(
            authoringID: authoringSnap != nil ? connectionID : nil,
            authoring: authoringSnap,
            criticID: criticSnap != nil ? criticID : nil,
            critic: criticSnap
        )
    }

    func gateway(forRun runID: String, connectionID: String?) -> ModelGateway? {
        guard let run = runs[runID], let connectionID else { return nil }
        if run.authoringID == connectionID { return run.authoring }
        if run.criticID == connectionID { return run.critic }
        return nil
    }

    func endRun(_ runID: String) {
        guard let removed = runs.removeValue(forKey: runID) else { return }
        removed.authoring?.clear()
        removed.critic?.clear()
    }

    private func revokeRuns() {
        for run in runs.values {
            run.authoring?.clear()
            run.critic?.clear()
        }
        runs.removeAll()
    }

    // WebKit 重载只释放内存中的会话，用户明确清除才移除钥匙串条目。
    func resetSession() {
        revokeRuns()
        gateway.clear()
        criticGateway?.clear()
        criticGateway = nil
        fields = nil
        criticFields = nil
    }

    func forget() throws {
        // 即使钥匙串暂时不可写，也先停止所有已授权的请求。
        revokeRuns()
        gateway.cancel()
        gateway.stopDiscovery()
        criticGateway?.cancel()
        if providerLookup() == nil {
            try removeSaved()
        }
        warning = nil
        resetSession()
    }
}
