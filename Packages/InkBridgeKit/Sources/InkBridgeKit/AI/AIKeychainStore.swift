import Foundation
import Security

/// AI 密钥安全存储抽象协议（支持生产 Keychain 与测试内存替身无缝切换）。
public protocol AIKeychainStoring: Sendable {
    func saveAPIKey(_ apiKey: String, for account: String) throws
    func loadAPIKey(for account: String) throws -> String?
    func deleteAPIKey(for account: String) throws
}

/// Keychain 读写错误类型。
public enum AIKeychainError: Error, Equatable, Sendable, LocalizedError {
    case invalidAccount
    case encodingFailed
    case decodingFailed
    case unexpectedStatus(Int32)

    public var errorDescription: String? {
        switch self {
        case .invalidAccount:
            return "Keychain 账号标识不能为空。"
        case .encodingFailed:
            return "API Key UTF-8 编码失败。"
        case .decodingFailed:
            return "从 Keychain 读取的数据无法解码为文本。"
        case .unexpectedStatus(let status):
            return "系统 Keychain 操作失败（OSStatus: \(status)）。"
        }
    }
}

/// 基于 Apple `Security` 框架的真实 Keychain 密钥仓库（绝不以明文落盘）。
public final class AIKeychainStore: AIKeychainStoring, Sendable {
    public let service: String
    public let accessGroup: String?

    public init(service: String = "com.inkbridge.ai.credentials", accessGroup: String? = nil) {
        self.service = service
        self.accessGroup = accessGroup
    }

    public func saveAPIKey(_ apiKey: String, for account: String) throws {
        let trimmedAccount = account.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAccount.isEmpty else { throw AIKeychainError.invalidAccount }

        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedKey.isEmpty {
            try deleteAPIKey(for: trimmedAccount)
            return
        }

        guard let secretData = trimmedKey.data(using: .utf8) else {
            throw AIKeychainError.encodingFailed
        }

        let query = baseQuery(account: trimmedAccount)
        let updateAttributes: [CFString: Any] = [
            kSecValueData: secretData,
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]

        let updateStatus = SecItemUpdate(query as CFDictionary, updateAttributes as CFDictionary)
        if updateStatus == errSecSuccess {
            return
        }

        if updateStatus == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData] = secretData
            addQuery[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw AIKeychainError.unexpectedStatus(addStatus)
            }
            return
        }

        throw AIKeychainError.unexpectedStatus(updateStatus)
    }

    public func loadAPIKey(for account: String) throws -> String? {
        let trimmedAccount = account.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAccount.isEmpty else { throw AIKeychainError.invalidAccount }

        var query = baseQuery(account: trimmedAccount)
        query[kSecReturnData] = kCFBooleanTrue
        query[kSecMatchLimit] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw AIKeychainError.unexpectedStatus(status)
        }
        guard let data = item as? Data, let decoded = String(data: data, encoding: .utf8) else {
            throw AIKeychainError.decodingFailed
        }
        return decoded
    }

    public func deleteAPIKey(for account: String) throws {
        let trimmedAccount = account.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAccount.isEmpty else { throw AIKeychainError.invalidAccount }

        let query = baseQuery(account: trimmedAccount)
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw AIKeychainError.unexpectedStatus(status)
        }
    }

    /// 只列本服务中的预设标识和修改时间，不返回密钥内容。
    public func savedProfiles() throws -> [UUID: Date] {
        var query = baseQuery(account: "")
        query.removeValue(forKey: kSecAttrAccount)
        query[kSecReturnAttributes] = true
        query[kSecMatchLimit] = kSecMatchLimitAll
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return [:] }
        guard status == errSecSuccess else { throw AIKeychainError.unexpectedStatus(status) }
        guard let items = item as? [[String: Any]] else { throw AIKeychainError.decodingFailed }
        var result = [UUID: Date]()
        let prefix = "inkbridge.ai.preset."
        for entry in items {
            guard let account = entry[kSecAttrAccount as String] as? String, account.hasPrefix(prefix),
                  let id = UUID(uuidString: String(account.dropFirst(prefix.count))) else { continue }
            result[id] = entry[kSecAttrModificationDate as String] as? Date ?? .distantPast
        }
        return result
    }

    private func baseQuery(account: String) -> [CFString: Any] {
        var query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account
        ]
        if let accessGroup, !accessGroup.isEmpty {
            query[kSecAttrAccessGroup] = accessGroup
        }
        return query
    }
}

/// 线程安全内存 Keychain 替身（专用于单元测试与离线沙盒，避免触发系统钥匙串授权弹窗）。
public final class InMemoryAIKeychainStore: AIKeychainStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: String] = [:]

    public init(initialValues: [String: String] = [:]) {
        self.storage = initialValues
    }

    public func saveAPIKey(_ apiKey: String, for account: String) throws {
        let trimmedAccount = account.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAccount.isEmpty else { throw AIKeychainError.invalidAccount }

        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        lock.lock()
        defer { lock.unlock() }
        if trimmedKey.isEmpty {
            storage.removeValue(forKey: trimmedAccount)
        } else {
            storage[trimmedAccount] = trimmedKey
        }
    }

    public func loadAPIKey(for account: String) throws -> String? {
        let trimmedAccount = account.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAccount.isEmpty else { throw AIKeychainError.invalidAccount }

        lock.lock()
        defer { lock.unlock() }
        return storage[trimmedAccount]
    }

    public func deleteAPIKey(for account: String) throws {
        let trimmedAccount = account.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAccount.isEmpty else { throw AIKeychainError.invalidAccount }

        lock.lock()
        defer { lock.unlock() }
        storage.removeValue(forKey: trimmedAccount)
    }

    public var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return storage.count
    }
}
