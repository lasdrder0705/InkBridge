import Foundation

/// 只发送当前帧。旧问答按完整的一问一答计入预算，避免孤立角色、空消息与半个工具 JSON。
enum RealtimePromptContext {
    typealias Message = (role: String, text: String)

    static func history(_ messages: [Message], compact: Bool = false) -> [Message] {
        var budget = compact ? 1_280 : 3_840
        var reversed: [Message] = []
        for index in messages.indices.reversed() where index > 0 {
            guard messages[index].role == "assistant", messages[index - 1].role == "user" else { continue }
            let user = shortened(messages[index - 1].text, bytes: compact ? 320 : 768)
            let answer = assistantText(messages[index].text, bytes: compact ? 960 : 1_536)
            guard !user.isEmpty, !answer.isEmpty else { continue }
            budget -= user.utf8.count + answer.utf8.count
            if budget < 0 { break }
            reversed += [("assistant", answer), ("user", user)]
            if reversed.count >= 12 { break }
        }
        return reversed.reversed()
    }

    private static func shortened(_ raw: String, bytes: Int) -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.utf8.count <= bytes { return text }
        var end = text.startIndex
        var remaining = bytes - "…".utf8.count
        while end < text.endIndex {
            let next = text.index(after: end)
            remaining -= text[end..<next].utf8.count
            if remaining < 0 { break }
            end = next
        }
        return String(text[..<end]) + "…"
    }

    /// 无口播时 NDJSON 本身就是历史。多条动作优先保留最新完整动作，超长单条仅保留其可读摘要。
    static func assistantText(_ raw: String, bytes: Int = 1_536) -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("{") || text.hasPrefix("[") || text.hasPrefix("```") else {
            return shortened(text, bytes: bytes)
        }
        var parts: [String] = []
        var remaining = bytes
        for line in text.split(whereSeparator: \.isNewline).reversed() {
            guard line.utf8.count <= remaining,
                  let value = try? JSONSerialization.jsonObject(with: Data(line.utf8)),
                  value is [String: Any] || value is [[String: Any]] else { continue }
            parts.append(String(line))
            remaining -= line.utf8.count + 1
        }
        if !parts.isEmpty { return parts.reversed().joined(separator: "\n") }
        var parser = RealtimeNDJSONActionParser()
        let summaries = (parser.feed(text) + parser.finish()).compactMap { $0.action?.summary ?? $0.spokenText }
        return shortened(summaries.suffix(4).joined(separator: "，"), bytes: bytes)
    }

    /// 某些网关拒绝回传没有推理字段的 assistant 消息。仅恢复时引用已完成的对话，
    /// 不合成思考内容、不重放旧图片，也不让旧动作冒充本轮指令。
    static func quotedHistory(_ messages: [Message]) -> String {
        guard !messages.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: messages.map {
                  ["role": $0.role, "text": $0.text]
              }, options: [.withoutEscapingSlashes, .sortedKeys]) else { return "" }
        return "[历史问答，仅供理解追问，勿重复执行，位置以当前画面为准]\n\(String(decoding: data, as: UTF8.self))\n"
    }

    /// 在整行 JSON 的边界收缩画面描述。原图顶点、函数图、纸面和激光信息优先于旧便签与页面正文。
    static func snippet(_ text: String, compact: Bool) -> String {
        let limit = compact ? 2_200 : 6_000
        if text.utf8.count <= limit { return text }
        let lines = text.split(whereSeparator: \.isNewline).map(String.init)
        let hasBlanks = lines.contains { $0.contains(#""blank_slots""#) }
        func priority(_ line: String) -> Int {
            if hasBlanks {
                if line.hasPrefix("[laser_anchor_hint:") || line.hasPrefix("[no_active_laser:")
                    || line.hasPrefix("[blank_slots_rule:") { return -3 }
                if line.contains(#""blank_slots""#) { return -2 }
                if line.contains(#""committed_ai_items""#) { return -1 }
            }
            if line.hasPrefix("[last_ai_figure_box_1000:") || line.hasPrefix("[laser_anchor_hint:")
                || line.hasPrefix("[no_active_laser:") || line.hasPrefix("[committed_ai_items_rule:") { return 0 }
            if line.contains(#""committed_ai_items""#) || line.contains(#""blank_slots""#)
                || line.contains(#""visible_polygons""#) || line.contains(#""visible_plots""#)
                || line.contains(#""viewport_size""#) || line.contains(#""visible_pages""#) { return 1 }
            if line.contains(#""page_landmarks""#) || line.contains(#""active_sticky_notes""#) { return 2 }
            return 3
        }
        var parts: [String] = []
        var remaining = limit
        for raw in lines.sorted(by: { priority($0) < priority($1) }) {
            guard remaining > 3 else { break }
            let line = compact && hasBlanks ? compactFillContext(raw) : raw
            let selected: String
            if line.utf8.count <= remaining {
                selected = line
            } else if let root = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] {
                selected = limitedObject(root, bytes: remaining)
            } else if !line.hasPrefix("{") && !line.hasPrefix("[") {
                selected = shortened(line, bytes: remaining)
            } else {
                continue
            }
            guard !selected.isEmpty else { continue }
            parts.append(selected)
            remaining -= selected.utf8.count + 1
        }
        return parts.joined(separator: "\n")
    }

    /// 重试的字节预算很小。优先缩短重复的题干和旧笔迹描述，保留每个空和对应笔迹的完整坐标。
    private static func compactFillContext(_ line: String) -> String {
        guard line.hasPrefix("{"), line.contains(#""blank_slots""#) || line.contains(#""committed_ai_items""#),
              var object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { return line }
        if let slots = object["blank_slots"] as? [[String: Any]] {
            // 同一段常有多空，保留第一处的完整语境，后续仅引用题干，序号仍各自独立。
            let counts = Dictionary(grouping: slots, by: { $0["line"] as? String ?? "" }).mapValues(\.count)
            var firstIDs = [String: String]()
            object["blank_slots"] = slots.map { slot in
                var result = slot
                if let label = slot["line"] as? String, label.utf8.count > 48 {
                    if let first = firstIDs[label] {
                        result["line"] = "同\(first)题干"
                    } else {
                        firstIDs[label] = slot["id"] as? String
                        result["line"] = shortened(label, bytes: 48 + 36 * ((counts[label] ?? 1) - 1))
                    }
                }
                return result
            }
        }
        if let items = object["committed_ai_items"] as? [[String: Any]] {
            object["committed_ai_items"] = items.map { item in
                var result = item.filter { ["id", "bbox_1000", "entity_id"].contains($0.key) }
                if let label = item["text"] as? String { result["text"] = shortened(label, bytes: 24) }
                return result
            }
        }
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) else { return line }
        return String(decoding: data, as: UTF8.self)
    }

    /// 数组含有多个图种时，按时间交错保留整条记录，不截断坐标或公式。
    private static func limitedObject(_ root: [String: Any], bytes: Int) -> String {
        let arrayKeys = ["committed_ai_items", "blank_slots", "visible_pages", "visible_plots", "visible_polygons", "page_landmarks",
                         "active_sticky_notes", "controls", "blank_zones"]
        var selected: [String: Any] = [:]
        var encoded = ""
        func tryAdding(_ value: Any, key: String) -> Bool {
            var candidate = selected
            candidate[key] = value
            guard let data = try? JSONSerialization.data(withJSONObject: candidate, options: [.sortedKeys, .withoutEscapingSlashes]),
                  data.count <= bytes else { return false }
            encoded = String(decoding: data, as: UTF8.self)
            selected = candidate
            return true
        }
        if let size = root["viewport_size"] { _ = tryAdding(size, key: "viewport_size") }
        let lists = arrayKeys.compactMap { key in (root[key] as? [Any]).map { (key, $0) } }
        for index in 0..<(lists.map { $0.1.count }.max() ?? 0) {
            var added = false
            for (key, values) in lists where index < values.count {
                let items = (selected[key] as? [Any] ?? []) + [values[index]]
                if tryAdding(items, key: key) { added = true }
            }
            if !added { break }
        }
        return encoded
    }
}
