import Foundation

/// 笔记识别方案的编号与服务地址一起保存。API Key 始终留在钥匙串中。
@MainActor
public final class AIRecognitionProfiles {
    public static let defaultsKey = "inkbridge.ai.catalog.v1"

    /// 当统一 AI 服务商池启用后，向下兼容为生产实例提供实时映射目录（绝不覆盖或清空旧 UserDefaults / RecognitionProfiles.json）。
    public static var unifiedCatalogProvider: (@MainActor () -> AIConfigurationCatalog?)?
    /// 当旧入口（如孤立密钥恢复）通过 `save(_:)` 写回目录时，在统一模式下转发给统一池而非覆盖旧文件。
    public static var onExternalCatalogSave: (@MainActor (AIConfigurationCatalog) -> Void)?

    private let defaults: UserDefaults
    private let backupURL: URL?
    private let allowsUnifiedOverlay: Bool
    private var firstCatalog: AIConfigurationCatalog?
    private var storedCatalog: AIConfigurationCatalog
    public private(set) var restoredIDs = Set<UUID>()

    /// 当前对外生效的识别目录；生产环境开启统一服务商池后自动投影最新「笔记识别与画图」绑定，且不破坏旧桶数据。
    public var catalog: AIConfigurationCatalog {
        if allowsUnifiedOverlay, let unified = Self.unifiedCatalogProvider?(), !unified.presets.isEmpty {
            return unified
        }
        return storedCatalog
    }

    /// 始终返回旧桶本身持久化的目录快照（只读）。
    public var legacyCatalog: AIConfigurationCatalog {
        storedCatalog
    }

    public init(defaults: UserDefaults, backupURL: URL?) {
        self.defaults = defaults
        self.backupURL = backupURL
        self.allowsUnifiedOverlay = (defaults === UserDefaults.standard && backupURL != nil)
        let primary = defaults.data(forKey: Self.defaultsKey)
        let backup = backupURL.flatMap { try? Data(contentsOf: $0) }
        let saved = Self.decode(primary) ?? Self.decode(backup)
        self.storedCatalog = saved ?? AIConfigurationCatalog()
        if primary == nil && backup == nil { firstCatalog = storedCatalog }
        // 不以空白模板覆盖无法解码的旧文件。新安装应立即固定预设 UUID。
        if saved != nil || (primary == nil && backup == nil) {
            if primary != backup || primary == nil || saved == nil {
                saveLegacy(storedCatalog)
            }
        }
    }

    private static func decode(_ data: Data?) -> AIConfigurationCatalog? {
        guard let data, let catalog = try? JSONDecoder().decode(AIConfigurationCatalog.self, from: data),
              !catalog.presets.isEmpty else { return nil }
        return catalog
    }

    /// 严格只读读取旧版识别目录（绝不写入或覆盖 `UserDefaults` 与 `RecognitionProfiles.json`），供统一池无损迁移使用。
    public static func readLegacyCatalogReadOnly(
        defaults: UserDefaults,
        backupURL: URL?
    ) -> (catalog: AIConfigurationCatalog?, hadPersistedData: Bool) {
        let primary = defaults.data(forKey: Self.defaultsKey)
        let backup = backupURL.flatMap { try? Data(contentsOf: $0) }
        let saved = Self.decode(primary) ?? Self.decode(backup)
        return (saved, primary != nil || backup != nil)
    }

    /// 只读版孤立 UUID 恢复（不修改旧桶磁盘或偏好，直接返回合并后的候选目录与已找回 ID 集合）。
    public static func recoverKnownProfilesReadOnly(
        baseCatalog: AIConfigurationCatalog?,
        hadPersistedData: Bool,
        candidates: [UUID: Date],
        keychain: any AIKeychainStoring,
        cache: URLCache = .shared
    ) -> (catalog: AIConfigurationCatalog, restoredIDs: Set<UUID>) {
        let seed = baseCatalog ?? AIConfigurationCatalog(presets: [], activePresetID: nil)
        let linked = Set(seed.presets.map(\.id))
        var next = seed
        var restored = Set<UUID>()
        let client = AIVisionClient()
        for (id, _) in candidates.sorted(by: { $0.value > $1.value }) where !linked.contains(id) {
            let config = AIConfiguration(
                id: id,
                presetName: "已找回 · Gemini",
                provider: .geminiNative,
                triggerMode: .manualOnly
            )
            guard let key = try? keychain.loadAPIKey(for: config.keychainAccount), !key.isEmpty,
                  let request = try? client.buildListModelsURLRequest(configuration: config, apiKey: key),
                  let cached = cache.cachedResponse(for: request),
                  let response = cached.response as? HTTPURLResponse, (200..<300).contains(response.statusCode),
                  response.url == request.url else { continue }
            let canSelect = !hadPersistedData && !next.presets.contains { candidates[$0.id] != nil }
            next.upsert(config, select: canSelect || next.activePresetID == nil)
            restored.insert(id)
        }
        return (next, restored)
    }

    public func save(_ value: AIConfigurationCatalog) {
        if allowsUnifiedOverlay, Self.unifiedCatalogProvider != nil {
            Self.onExternalCatalogSave?(value)
            return
        }
        saveLegacy(value)
    }

    private func saveLegacy(_ value: AIConfigurationCatalog) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        storedCatalog = value
        defaults.set(data, forKey: Self.defaultsKey)
        guard let url = backupURL else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            // 即使设备暂时不允许写文件，主偏好也保留刚才的选择，下次启动时补存。
            return
        }
    }

    /// 旧版目录丢失时仅作本机离线核对。Gemini 的历史模型列表请求包含完整的钥匙串关联信息。
    /// 只接受成功缓存且 URL 精确相同的记录。不能用只按主机或路径命中的缓存给其他服务分配密钥。
    public func recoverKnownProfiles(_ candidates: [UUID: Date], keychain: any AIKeychainStoring,
                                     cache: URLCache = .shared) {
        let linked = Set(storedCatalog.presets.map(\.id))
        var next = storedCatalog
        let client = AIVisionClient()
        for (id, _) in candidates.sorted(by: { $0.value > $1.value }) where !linked.contains(id) {
            let config = AIConfiguration(id: id, presetName: "已找回 · Gemini", provider: .geminiNative,
                                         triggerMode: .manualOnly)
            guard let key = try? keychain.loadAPIKey(for: config.keychainAccount), !key.isEmpty,
                  let request = try? client.buildListModelsURLRequest(configuration: config, apiKey: key),
                  let cached = cache.cachedResponse(for: request),
                  let response = cached.response as? HTTPURLResponse, (200..<300).contains(response.statusCode),
                  response.url == request.url else { continue }
            let canSelect = next == firstCatalog && !next.presets.contains { candidates[$0.id] != nil }
            next.upsert(config, select: canSelect)
            restoredIDs.insert(id)
        }
        if next != storedCatalog { saveLegacy(next) }
    }
}
