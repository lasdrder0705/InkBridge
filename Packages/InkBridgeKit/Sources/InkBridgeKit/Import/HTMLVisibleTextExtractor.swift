import Foundation

/// 从 HTML 源码中提取实际渲染可见文本，供书架按内容搜索使用。
/// 彻底剔除 `<script>`、`<style>`、`<noscript>`、`<template>`、`<head>`、HTML 注释、所有标签与属性，
/// 并解码常见命名/数字 HTML 实体，避免误匹配代码关键字或标签属性。
public enum HTMLVisibleTextExtractor: Sendable {
    private static let removableBlockRegexes: [NSRegularExpression] = [
        // HTML 注释
        try! NSRegularExpression(pattern: #"<!--[\s\S]*?-->"#, options: []),
        // 不可见脚本、样式、模板、文档头区块
        try! NSRegularExpression(pattern: #"<(script|style|noscript|template|head)\b[^>]*>[\s\S]*?</\1\s*>"#, options: [.caseInsensitive]),
        // 兜底：未闭合的尾部 script/style/noscript/template
        try! NSRegularExpression(pattern: #"<(script|style|noscript|template)\b[^>]*>[\s\S]*$"#, options: [.caseInsensitive])
    ]

    private static let blockTagRegex = try! NSRegularExpression(
        pattern: #"</?(?:p|div|section|article|aside|header|footer|main|nav|h[1-6]|li|ul|ol|dl|dt|dd|tr|td|th|table|thead|tbody|blockquote|pre|br|hr|figure|figcaption|details|summary|option|button|label|text|tspan)\b[^>]*>"#,
        options: [.caseInsensitive]
    )

    private static let anyTagRegex = try! NSRegularExpression(pattern: #"<[^>]+>"#, options: [])
    private static let entityRegex = try! NSRegularExpression(pattern: #"&(?:#x([0-9a-fA-F]{1,6})|#([0-9]{1,7})|([a-zA-Z]{2,12}));"#, options: [])
    private static let whitespaceRegex = try! NSRegularExpression(pattern: #"\s+"#, options: [])

    private static let namedEntities: [String: String] = [
        "nbsp": " ",
        "ensp": " ",
        "emsp": " ",
        "thinsp": " ",
        "amp": "&",
        "lt": "<",
        "gt": ">",
        "quot": "\"",
        "apos": "'",
        "mdash": "—",
        "ndash": "–",
        "hellip": "…",
        "middot": "·",
        "bull": "•",
        "times": "×",
        "divide": "÷",
        "plusmn": "±",
        "minus": "−",
        "le": "≤",
        "ge": "≥",
        "ne": "≠",
        "approx": "≈",
        "equiv": "≡",
        "infin": "∞",
        "deg": "°",
        "ang": "∠",
        "perp": "⊥",
        "radic": "√",
        "sum": "∑",
        "int": "∫",
        "pi": "π",
        "alpha": "α",
        "beta": "β",
        "gamma": "γ",
        "delta": "δ",
        "Delta": "Δ",
        "theta": "θ",
        "lambda": "λ",
        "mu": "μ",
        "sigma": "σ",
        "omega": "ω",
        "Omega": "Ω",
        "rarr": "→",
        "larr": "←",
        "harr": "↔",
        "rArr": "⇒",
        "hArr": "⇔",
        "sup2": "²",
        "sup3": "³",
        "frac12": "½",
        "frac14": "¼",
        "frac34": "¾",
        "copy": "©",
        "reg": "®",
        "trade": "™",
        "laquo": "«",
        "raquo": "»",
        "lsquo": "‘",
        "rsquo": "’",
        "ldquo": "“",
        "rdquo": "”"
    ]

    /// 提取 HTML 页面实际呈现给用户的可见正文文本（纯文本、单空格归一化）。
    public static func extractVisibleText(fromHTML html: String) -> String {
        guard !html.isEmpty else { return "" }
        var text = html
        for regex in removableBlockRegexes {
            let range = NSRange(location: 0, length: (text as NSString).length)
            text = regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: " ")
        }

        let blockRange = NSRange(location: 0, length: (text as NSString).length)
        text = blockTagRegex.stringByReplacingMatches(in: text, options: [], range: blockRange, withTemplate: " ")

        let tagRange = NSRange(location: 0, length: (text as NSString).length)
        text = anyTagRegex.stringByReplacingMatches(in: text, options: [], range: tagRange, withTemplate: "")

        if text.contains("&") {
            text = decodeEntities(in: text)
        }

        let wsRange = NSRange(location: 0, length: (text as NSString).length)
        text = whitespaceRegex.stringByReplacingMatches(in: text, options: [], range: wsRange, withTemplate: " ")
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func decodeEntities(in input: String) -> String {
        let ns = input as NSString
        let matches = entityRegex.matches(in: input, options: [], range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return input }
        let mutable = NSMutableString(string: input)
        for match in matches.reversed() {
            var replacement: String?
            if match.range(at: 1).location != NSNotFound {
                let hexStr = ns.substring(with: match.range(at: 1))
                if let code = UInt32(hexStr, radix: 16), let scalar = UnicodeScalar(code) {
                    replacement = String(scalar)
                }
            } else if match.range(at: 2).location != NSNotFound {
                let decStr = ns.substring(with: match.range(at: 2))
                if let code = UInt32(decStr, radix: 10), let scalar = UnicodeScalar(code) {
                    replacement = String(scalar)
                }
            } else if match.range(at: 3).location != NSNotFound {
                let name = ns.substring(with: match.range(at: 3))
                replacement = namedEntities[name] ?? namedEntities[name.lowercased()]
            }
            if let replacement {
                mutable.replaceCharacters(in: match.range, with: replacement)
            }
        }
        return mutable as String
    }
}
