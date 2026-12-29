import Foundation

// MARK: - AI 服务商展示名称与副标题净化器（纯只读展示层，100% 保留底层 UUID 与钥匙串密钥）

/// 将历史迁移/恢复遗留的内部前缀（如「原开发模型 · 」「已找回 · 」）与冗长默认名清洗为简短、无噪音的品牌名，
/// 同名方案自动以域名或真实模型 ID 消歧；用户自定义名称（如「公司网关」）原样保留。
public enum AIProfileDisplayFormatter {

    private static let dirtyPrefixes: [String] = [
        "原开发模型 · ",
        "原开发模型·",
        "已找回 · ",
        "已找回·"
    ]

    private static let legacyDefaultNameMap: [String: String] = [
        "OpenAI 兼容（GPT-4o / 中转）": "OpenAI",
        "Google Gemini 原生": "Gemini",
        "Anthropic Claude 兼容": "Claude",
        "OpenAI · Responses": "OpenAI",
        "Anthropic · Claude": "Claude",
        "Google · Gemini": "Gemini",
        "通义千问 · 百炼": "通义千问",
        "Kimi · Moonshot": "Kimi",
        "火山方舟 · 豆包": "豆包",
        "Ollama 本机": "Ollama",
        "LM Studio 本机": "LM Studio"
    ]

    private static let hostBrandMap: [(match: String, brand: String)] = [
        ("api.kimi.com", "Kimi"),
        ("api.kimi.ai", "Kimi"),
        ("api.moonshot.cn", "Kimi"),
        ("api.moonshot.ai", "Kimi"),
        ("api.openai.com", "OpenAI"),
        ("generativelanguage.googleapis.com", "Gemini"),
        ("aiplatform.googleapis.com", "Gemini"),
        ("api.anthropic.com", "Claude"),
        ("api.deepseek.com", "DeepSeek"),
        ("dashscope.aliyuncs.com", "通义千问"),
        ("dashscope-intl.aliyuncs.com", "通义千问"),
        ("open.bigmodel.cn", "智谱 GLM"),
        ("ark.cn-beijing.volces.com", "豆包"),
        ("openrouter.ai", "OpenRouter"),
        ("api.siliconflow.cn", "硅基流动"),
        ("api.mistral.ai", "Mistral"),
        ("api.cohere.com", "Cohere")
    ]

    /// 清洗单个服务商的基础展示名称（用于列表主标题、编辑器预填，绝不拼协议名或密钥状态）。
    public static func cleanBaseName(for profile: AIServiceProfile) -> String {
        var name = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
        var strippedDirtyPrefix = false
        for prefix in dirtyPrefixes {
            if name.hasPrefix(prefix) {
                name = String(name.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                strippedDirtyPrefix = true
                break
            }
        }
        if let mapped = legacyDefaultNameMap[name] {
            name = mapped
        }

        let host = normalizedHost(from: profile.baseURL)
        // 空名称、被剥离脏前缀后退化为域名/协议名，或本身直接是域名时，尝试映射到已知短品牌名；用户自定义名原样保留
        if name.isEmpty || strippedDirtyPrefix || isBareHostLike(name) {
            if let brand = knownBrand(forHost: host) {
                return brand
            }
            if !name.isEmpty {
                return name
            }
            if !host.isEmpty {
                return host
            }
            return profile.provider.shortDisplayName
        }

        // 若剥离前缀后仍剩协议泛称（如 "Gemini" / "OpenAI 兼容"），优先匹配真实域名品牌
        if name == "OpenAI 兼容" {
            return knownBrand(forHost: host) ?? "OpenAI"
        }
        return name
    }

    /// 在全池上下文中返回最终唯一展示名：
    /// - 唯一时直接返回干净品牌名（如 `Kimi`、`OpenAI`、`Claude`）；
    /// - 重名且域名不同：附干净 host（如 `OpenAI · relay.example.com`）；
    /// - 重名且域名相同：附真实 `defaultModel`（如 `Gemini · gemini-4-helium` / `Gemini · gemini-2.5-flash`）；
    /// - 连模型名也相同时追加轻量序标 `#2`。
    public static func displayName(for profile: AIServiceProfile, in allProfiles: [AIServiceProfile]) -> String {
        let base = cleanBaseName(for: profile)
        let sameBase = allProfiles.filter { cleanBaseName(for: $0) == base }
        guard sameBase.count > 1 else { return base }

        let host = normalizedHost(from: profile.baseURL)
        let distinctHosts = Set(sameBase.map { normalizedHost(from: $0.baseURL) })
        if distinctHosts.count > 1 && !host.isEmpty {
            let sameHost = sameBase.filter { normalizedHost(from: $0.baseURL) == host }
            if sameHost.count == 1 {
                return "\(base) · \(host)"
            }
        }

        let model = profile.defaultModel.trimmingCharacters(in: .whitespacesAndNewlines)
        if !model.isEmpty {
            let sameModel = sameBase.filter {
                $0.defaultModel.trimmingCharacters(in: .whitespacesAndNewlines) == model
            }
            if sameModel.count == 1 {
                return "\(base) · \(model)"
            }
            if let idx = sameModel.firstIndex(where: { $0.id == profile.id }), idx > 0 {
                return "\(base) · \(model) #\(idx + 1)"
            }
            return "\(base) · \(model)"
        }

        if let idx = sameBase.firstIndex(where: { $0.id == profile.id }), idx > 0 {
            return "\(base) #\(idx + 1)"
        }
        return base
    }

    /// 服务商列表第二行精简副标题：仅展示域名与模型（避免与已消歧标题重复），未设密钥轻显 `未配置密钥`。
    public static func subtitle(
        for profile: AIServiceProfile,
        in allProfiles: [AIServiceProfile],
        hasKey: Bool
    ) -> String {
        let title = displayName(for: profile, in: allProfiles)
        let host = normalizedHost(from: profile.baseURL)
        let model = profile.defaultModel.trimmingCharacters(in: .whitespacesAndNewlines)

        var parts: [String] = []
        if !host.isEmpty && !title.contains(host) {
            parts.append(host)
        }
        if !model.isEmpty && !title.contains(model) {
            parts.append(model)
        }
        if profile.auth == .none {
            parts.append("本地")
        } else if !hasKey {
            parts.append("未配置密钥")
        }
        return parts.joined(separator: " · ")
    }

    /// 从 Base URL 提取干净域名（保留本地端口如 `127.0.0.1:11434`）。
    public static func normalizedHost(from baseURL: String) -> String {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let host = url.host, !host.isEmpty else {
            return trimmed
        }
        if let port = url.port {
            return "\(host):\(port)"
        }
        return host
    }

    private static func knownBrand(forHost host: String) -> String? {
        let lower = host.lowercased()
        guard !lower.isEmpty else { return nil }
        for entry in hostBrandMap {
            if lower == entry.match || lower.hasSuffix(".\(entry.match)") {
                return entry.brand
            }
        }
        if lower.hasSuffix(".openai.azure.com") || lower.hasSuffix(".services.ai.azure.com") {
            return "Azure OpenAI"
        }
        if lower.hasPrefix("bedrock-runtime.") && lower.hasSuffix(".amazonaws.com") {
            return "Bedrock"
        }
        if lower.hasPrefix("127.0.0.1:11434") || lower.hasPrefix("localhost:11434") {
            return "Ollama"
        }
        if lower.hasPrefix("127.0.0.1:1234") || lower.hasPrefix("localhost:1234") {
            return "LM Studio"
        }
        return nil
    }

    private static func isBareHostLike(_ text: String) -> Bool {
        guard !text.contains(" "), text.contains(".") else { return false }
        return text.allSatisfy { ch in
            ch.isASCII && (ch.isLetter || ch.isNumber || ch == "." || ch == "-" || ch == ":")
        }
    }
}
