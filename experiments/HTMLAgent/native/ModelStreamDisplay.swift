import Foundation

// Only user-visible strings and safe phase counters go through the live channel.
// It cannot signal a completed response, supply a tool argument or authorize a change.
struct ModelDisplayDelta: Sendable {
    var thought = ""
    var summary = false
    var text = ""
    var writing = false
    var thinkingBytes = 0
    var toolName = ""
    var toolArgsBytes = 0

    var isEmpty: Bool {
        thought.isEmpty && text.isEmpty && !writing && thinkingBytes == 0 && toolName.isEmpty && toolArgsBytes == 0
    }

    var hasVisualContent: Bool {
        !thought.isEmpty || !text.isEmpty || writing
    }

    mutating func append(_ other: ModelDisplayDelta) {
        if !other.thought.isEmpty {
            thought.append(other.thought)
            summary = other.summary
        }
        text.append(other.text)
        writing = writing || other.writing
        thinkingBytes += other.thinkingBytes
        if !other.toolName.isEmpty { toolName = other.toolName }
        toolArgsBytes += other.toolArgsBytes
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
    private var waitingForCounterCadence = false
    private var lastCounterOnlyFlush: ContinuousClock.Instant?
    private var sequence = 0

    init(_ observer: @escaping ModelDisplay) { self.observer = observer }

    nonisolated func enqueue(_ delta: ModelDisplayDelta) {
        guard !delta.isEmpty else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.observer != nil else { return }
            self.pending.append(delta)
            if self.pending.hasVisualContent, self.waitingForCounterCadence {
                self.timer?.cancel()
                self.timer = nil
                self.waitingForCounterCadence = false
            }
            if self.timer == nil { self.flush() }
        }
    }

    private func flush() {
        timer = nil
        waitingForCounterCadence = false
        guard let observer, !pending.isEmpty else { return }
        let visual = pending.hasVisualContent
        if !visual, let last = lastCounterOnlyFlush {
            let elapsed = last.duration(to: .now)
            if elapsed < .milliseconds(150) {
                let remaining = max(.milliseconds(16), .milliseconds(150) - elapsed)
                waitingForCounterCadence = true
                timer = Task { [weak self] in
                    do { try await Task.sleep(for: remaining) } catch { return }
                    self?.flush()
                }
                return
            }
        }
        sequence += 1
        observer(sequence, pending)
        pending = ModelDisplayDelta()
        if visual {
            lastCounterOnlyFlush = nil
        } else {
            lastCounterOnlyFlush = .now
        }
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
        waitingForCounterCadence = false
        lastCounterOnlyFlush = nil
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
    private static let writingTools: Set<String> = [
        "write_document", "write_file", "replace_text", "edit_file",
        "replace_in_files", "replace_lines", "create_scaffold"
    ]

    private let credential: ModelCredentialCheck
    private var thoughts: ModelTextFilter
    private var answers: ModelTextFilter
    private let showThoughts: Bool
    private let showAnswer: Bool
    private var channel: String?
    private var detailTypes = [Int: String]()
    private var lastToolName = ""
    private var sentWriting = false
    private var stopped = false
    private(set) var rejected = false
    private var pending = ModelDisplayDelta()

    init(key: String, showThoughts: Bool, showAnswer: Bool) {
        credential = ModelCredentialCheck(key: key)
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
        let safe = try thoughts.take(piece)
        pending.thinkingBytes += piece.utf8.count
        if showThoughts {
            pending.summary = summary
            pending.thought.append(safe)
        }
    }

    private static func safeToolName(_ value: Any?, credential: ModelCredentialCheck) -> String? {
        guard let name = value as? String, !name.isEmpty, name.count <= 48,
              name.utf8.allSatisfy({
                  ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 90) ||
                  ($0 >= 97 && $0 <= 122) || $0 == 95 || $0 == 45
              }),
              !credential.matches(name) else { return nil }
        return name
    }

    private mutating func writer(_ value: Any?, argumentBytes: Int = 0) {
        if argumentBytes > 0 {
            pending.toolArgsBytes += argumentBytes
        }
        guard let name = Self.safeToolName(value, credential: credential) else { return }
        if name != lastToolName {
            lastToolName = name
            pending.toolName = name
        }
        if !sentWriting && Self.writingTools.contains(name) {
            sentWriting = true
            pending.writing = true
        }
    }

    mutating func consume(text: Any? = nil, reasoning: Any? = nil, summary: Bool = false,
                          tool: Any? = nil, argumentBytes: Int = 0) {
        guard !stopped, !rejected else { return }
        do {
            try thought(reasoning, source: "reasoning", summary: summary)
            if showAnswer, let piece = text as? String { pending.text.append(try answers.take(piece)) }
            writer(tool, argumentBytes: argumentBytes)
        } catch { rejected = true }
    }

    mutating func consume(_ delta: [String: Any]) {
        guard !stopped, !rejected else { return }
        do {
            for (position, item) in (delta["reasoning_details"] as? [[String: Any]] ?? []).enumerated() {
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
            consume(text: delta["content"])
            if let calls = delta["tool_calls"] as? [[String: Any]] {
                for call in calls {
                    writer((call["function"] as? [String: Any])?["name"])
                }
            }
        } catch {
            rejected = true
        }
    }
}
