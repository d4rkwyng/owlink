import Foundation
import CedricCore

/// What Claude wrote before its tools ran, as it must be sent back.
struct ClaudeTurn: Sendable, Equatable {
    var content: [OwlJSON]
    var toolIDs: [String] { content.compactMap { $0["type"]?.string == "tool_use" ? $0["id"]?.string : nil } }
}

/// The Claude API's streamed answer (`/v1/messages`).
struct ClaudeStreamAccumulator: Sendable {
    private var blocks: [Int: [String: OwlJSON]] = [:]
    private var inputs: [Int: String] = [:]
    private(set) var stopReason: String?
    private(set) var finished = false
    private(set) var error: String?

    /// Takes one event; returns the new text in it.
    mutating func add(_ json: String) -> String {
        guard let e = OwlJSON.parse(json) else { return "" }
        let i = e["index"]?.int ?? 0
        switch e["type"]?.string {
        case "content_block_start":
            if case .object(let b)? = e["content_block"] {
                blocks[i] = b
                return b["type"]?.string == "text" ? b["text"]?.string ?? "" : ""
            }
        case "content_block_delta":
            guard let d = e["delta"] else { break }
            switch d["type"]?.string {
            case "text_delta":
                let t = d["text"]?.string ?? ""
                append(t, to: "text", of: i)
                return t
            case "thinking_delta": append(d["thinking"]?.string ?? "", to: "thinking", of: i)
            case "signature_delta": append(d["signature"]?.string ?? "", to: "signature", of: i)
            case "input_json_delta": inputs[i, default: ""] += d["partial_json"]?.string ?? ""
            default: break
            }
        case "message_delta": stopReason = e["delta"]?["stop_reason"]?.string ?? stopReason
        case "message_stop": finished = true
        case "error": error = OpenAIStreamAccumulator.safeMessage(e["error"]?["message"]?.string ?? "")
        default: break
        }
        return ""
    }

    private mutating func append(_ t: String, to field: String, of i: Int) {
        blocks[i, default: [:]][field] = .string((blocks[i]?[field]?.string ?? "") + t)
    }

    var text: String {
        blocks.keys.sorted().compactMap { blocks[$0]?["type"]?.string == "text" ? blocks[$0]?["text"]?.string : nil }.joined()
    }

    /// Everything it wrote, each tool's input whole. nil: an input isn't valid JSON.
    func turn() -> ClaudeTurn? {
        var out: [OwlJSON] = []
        for i in blocks.keys.sorted() {
            var b = blocks[i]!
            if b["type"]?.string == "tool_use", let raw = inputs[i], !raw.isEmpty {
                guard let input = OwlJSON.parse(raw), case .object = input else { return nil }
                b["input"] = input
            }
            // An empty text block is refused when it is sent back.
            if b["type"]?.string == "text", b["text"]?.string?.isEmpty ?? true { continue }
            out.append(.object(b))
        }
        return ClaudeTurn(content: out)
    }

    func calls(in turn: ClaudeTurn) -> [OwlToolCall] {
        turn.content.compactMap { b in
            guard b["type"]?.string == "tool_use", let id = b["id"]?.string, let name = b["name"]?.string else { return nil }
            return OwlToolCall(id: id, name: name, arguments: b["input"] ?? .object([:]))
        }
    }
}

enum ClaudeMessages {
    /// `system` and `messages` of a request. `text` gives each piece as it may be sent, `turn` what Claude wrote with a call.
    static func render(_ messages: [OwlChatMessage], text: (String) -> String, turn: (String) -> ClaudeTurn?) -> (system: String, messages: [Any]) {
        var system: [String] = [], out: [(role: String, content: [OwlJSON])] = []
        func add(_ role: String, _ blocks: [OwlJSON]) {
            guard !blocks.isEmpty else { return }
            if out.last?.role == role { out[out.count - 1].content += blocks } else { out.append((role, blocks)) }
        }
        func words(_ s: String) -> [OwlJSON] {
            s.allSatisfy(\.isWhitespace) ? [] : [.object(["type": .string("text"), "text": .string(s)])]
        }
        func result(_ id: String, _ s: String, failed: Bool = false) -> OwlJSON {
            var o: [String: OwlJSON] = ["type": .string("tool_result"), "tool_use_id": .string(id), "content": .string(s)]
            if failed { o["is_error"] = .bool(true) }
            return .object(o)
        }
        for m in messages {
            switch m {
            case .system(let s): system.append(s)
            case .user(let s): add("user", words(text(s)))
            case .assistant(let s): add("assistant", words(text(s)))
            case .toolCalls(let calls):
                var wrote: ClaudeTurn?
                for c in calls where wrote == nil { wrote = turn(c.id) }
                if let t = wrote {
                    add("assistant", t.content)
                    // Every call needs a result, also one that Owlink left out.
                    let ran = Set(calls.map(\.id))
                    add("user", t.toolIDs.filter { !ran.contains($0) }.map { result($0, "Not run.", failed: true) })
                } else {
                    add("assistant", calls.map { .object(["type": .string("tool_use"), "id": .string($0.id), "name": .string($0.name),
                                                          "input": $0.arguments.mapStrings(text)]) })
                }
            case .toolResult(let id, _, let content): add("user", [result(id, text(content))])
            }
        }
        return (system.joined(separator: "\n\n"), out.map { ["role": $0.role, "content": $0.content.map(\.any)] as [String: Any] })
    }

    static func tool(_ t: OwlToolSpec) -> Any {
        ["name": t.name.rawValue, "description": t.description, "input_schema": t.parameters.any]
    }
}

extension OwlJSON {
    func mapStrings(_ f: (String) -> String) -> OwlJSON {
        switch self {
        case .string(let s): return .string(f(s))
        case .array(let a): return .array(a.map { $0.mapStrings(f) })
        case .object(let o): return .object(o.mapValues { $0.mapStrings(f) })
        default: return self
        }
    }

    var strings: [String] {
        switch self {
        case .string(let s): return [s]
        case .array(let a): return a.flatMap(\.strings)
        case .object(let o): return o.keys.sorted().flatMap { o[$0]!.strings }
        default: return []
        }
    }
}
