import Foundation

// Only user-visible strings go through the live channel. It cannot signal a
// completed response, supply a tool argument or authorize a change.
struct ModelDisplayDelta: Sendable {
    var thought = ""
    var summary = false
    var text = ""
    var writing = false
    var isEmpty: Bool { thought.isEmpty && text.isEmpty && !writing }

    mutating func append(_ other: ModelDisplayDelta) {
        if !other.thought.isEmpty {
            thought.append(other.thought)
            summary = other.summary
        }
        text.append(other.text)
        writing = writing || other.writing
    }
}

typealias ModelDisplay = @MainActor @Sendable (_ sequence: Int, _ delta: ModelDisplayDelta) -> Void

// URLSession delivers data serially. Enqueue in that same order, coalesce on
// the main actor, and flush even if the model pauses after a chunk.
@MainActor
final class ModelDisplayRelay {
    private var observer: ModelDisplay?
    private var pending = ModelDisplayDelta()
    private var timer: Task<Void, Never>?
    private var sequence = 0

    init(_ observer: @escaping ModelDisplay) { self.observer = observer }

    nonisolated func enqueue(_ delta: ModelDisplayDelta) {
        guard !delta.isEmpty else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.observer != nil else { return }
            self.pending.append(delta)
            if self.timer == nil { self.flush() }
        }
    }

    private func flush() {
        timer = nil
        guard let observer, !pending.isEmpty else { return }
        sequence += 1
        observer(sequence, pending)
        pending = ModelDisplayDelta()
        timer = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
            self?.flush()
        }
    }

    // On success the validated SDK response replaces the preview and
    // contains the tail. Never deliver queued text after a stop or an error.
    func close() {
        observer = nil
        timer?.cancel()
        timer = nil
        pending = ModelDisplayDelta()
    }
}

// Keep a possible credential prefix on the device until it diverges. A fixed
// trailing delay would hide short replies and the first few seconds of a run.
// The service accepts only printable ASCII keys. JSON escapes are already
// decoded by the SSE parser. Account for percent escapes split across chunks.
struct ModelTextFilter {
    private let patterns: [Data]
    private var withheld = Data()

    init(key: String) {
        let raw = Data(key.utf8)
        patterns = key.isEmpty ? [] : [raw, raw.base64EncodedData()]
    }

    private func safeLength(_ data: Data) throws -> Int {
        var end = data.count
        for pattern in patterns {
            if data.range(of: pattern) != nil { throw ModelGatewayError.secretEcho }
            let first = max(0, data.count - pattern.count + 1)
            if first >= end { continue }
            for i in first..<end where data[i] == pattern[0] {
                if pattern.starts(with: data[i...]) { end = i; break }
            }
        }
        return end
    }

    private static func hex(_ value: UInt8) -> UInt8? {
        switch value {
        case 48...57: return value - 48
        case 65...70: return value - 55
        case 97...102: return value - 87
        default: return nil
        }
    }

    // Decode only valid triplets; a stray '%' in normal prose must not
    // disable filtering of a later encoded value in the same message.
    private func safePrefix(_ data: Data) throws -> Int {
        let raw = try safeLength(data)
        guard data.contains(37) else { return raw }
        var decoded = Data(), positions = [Int](), i = 0
        while i < data.count {
            if data[i] == 37 {
                if i + 1 == data.count { break }
                if let hi = Self.hex(data[i+1]) {
                    if i + 2 == data.count { break }
                    if let lo = Self.hex(data[i+2]) {
                        positions.append(i)
                        decoded.append(hi * 16 + lo)
                        i += 3
                        continue
                    }
                }
            }
            positions.append(i)
            decoded.append(data[i])
            i += 1
        }
        positions.append(i)
        return min(raw, positions[try safeLength(decoded)])
    }

    mutating func take(_ text: String) throws -> String {
        guard !text.isEmpty, !patterns.isEmpty else { return text }
        var out = Data(), remainder = text.utf8[...]
        // Bound the offset table even for a gateway sending one giant delta.
        while !remainder.isEmpty {
            let chunk = remainder.prefix(8192)
            withheld.append(contentsOf: chunk)
            remainder = remainder.dropFirst(chunk.count)
            let end = try safePrefix(withheld)
            out.append(withheld.prefix(end))
            withheld = Data(withheld.dropFirst(end))
        }
        return String(decoding: out, as: UTF8.self)
    }
}

struct ModelCredentialCheck {
    let key: String
    private let encoded: String
    init(key:String) {
        self.key=key
        self.encoded=Data(key.utf8).base64EncodedString()
    }
    func matches(_ value: String) -> Bool {
        guard !key.isEmpty else {return false}
        if value.contains(key) || value.contains(encoded) {return true}
        guard value.contains("%") else {return false}
        var filter=ModelTextFilter(key:key)
        return (try? filter.take(value))==nil
    }
    // Tool arguments are a JSON string inside the response. Check that
    // extra layer once, after joining all fragments for the same call.
    func scanArguments(_ string: String) -> Bool {
        guard string.contains("\\"), let args=try? JSONSerialization.jsonObject(with:Data(string.utf8)) else {return false}
        return scan(args, inspectArguments:false)
    }
    func scan(_ value: Any, inspectArguments: Bool) -> Bool {
        if let string = value as? String { return matches(string) }
        if let object = value as? [String: Any] {
            return object.contains { name,child in
                if matches(name) || scan(child,inspectArguments:inspectArguments) {return true}
                if inspectArguments, name=="arguments", let string=child as? String {return scanArguments(string)}
                return false
            }
        }
        if let list = value as? [Any] { return list.contains { scan($0,inspectArguments:inspectArguments) } }
        return false
    }
}

struct ModelStreamDisplay {
    private var thoughts: ModelTextFilter
    private var answers: ModelTextFilter
    private let showThoughts: Bool
    private let showAnswer: Bool
    private var channel: String?
    private var detailTypes = [Int: String]()
    private var sentWriting = false
    private var stopped = false
    private(set) var rejected = false
    private var pending = ModelDisplayDelta()

    init(key: String, showThoughts: Bool, showAnswer: Bool) {
        thoughts = ModelTextFilter(key: key)
        answers = ModelTextFilter(key: key)
        self.showThoughts = showThoughts
        self.showAnswer = showAnswer
    }

    mutating func stop() { stopped = true }

    mutating func drain() -> ModelDisplayDelta {
        defer { pending = ModelDisplayDelta() }
        return rejected ? ModelDisplayDelta() : pending
    }

    private mutating func thought(_ value: Any?, source: String, summary: Bool = false) throws {
        guard channel == nil || channel == source, let piece = value as? String, !piece.isEmpty else { return }
        // Some gateways mirror the same reasoning in two or three fields.
        // Choose one during generation. The full response resolves all blocks.
        channel = source
        pending.summary = summary
        pending.thought.append(try thoughts.take(piece))
    }

    private mutating func writer(_ value:Any?) {
        guard !sentWriting, let name=value as? String,
              ["write_document","write_file","replace_text","edit_file"].contains(name) else {return}
        sentWriting=true
        pending.writing=true
    }

    mutating func consume(text:Any?=nil, reasoning:Any?=nil, summary:Bool=false, tool:Any?=nil) {
        guard !stopped, !rejected else {return}
        do {
            if showThoughts {try thought(reasoning,source:"reasoning",summary:summary)}
            if showAnswer, let piece=text as? String {pending.text.append(try answers.take(piece))}
            writer(tool)
        } catch {rejected=true}
    }

    mutating func consume(_ delta: [String: Any]) {
        guard !stopped, !rejected else { return }
        do {
            if showThoughts {
                for (position, item) in (delta["reasoning_details"] as? [[String:Any]] ?? []).enumerated() {
                    let index = item["index"] as? Int ?? position
                    if let type = item["type"] as? String { detailTypes[index] = type }
                    switch detailTypes[index] {
                    case "reasoning.summary": try thought(item["summary"], source: "detail-summary", summary: true)
                    case "reasoning.text": try thought(item["text"], source: "detail-text")
                    default: break
                    }
                }
                try thought(delta["reasoning_content"], source: "reasoning_content")
                try thought(delta["reasoning"], source: "reasoning")
            }
            consume(text:delta["content"])
            if !sentWriting, let calls = delta["tool_calls"] as? [[String:Any]] {
                for call in calls {
                    writer((call["function"] as? [String:Any])?["name"])
                }
            }
        } catch {
            rejected = true
        }
    }
}
