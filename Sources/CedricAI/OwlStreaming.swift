import Foundation
import CedricCore

// Streaming helpers for Ask Cedric, pure and unit-tested: UTF-8 pieces
// from llama.cpp, Server-Sent Events from LM Studio / Ollama, OpenAI
// delta chunks (text and tool-call fragments), and the built-in engine's
// JSON envelope, whose "answer" string is shown while it is generated.

/// Bytes in, whole characters out: a token can end in the middle of a
/// multi-byte UTF-8 character; the rest waits for the next piece.
public struct UTF8StreamDecoder: Sendable {
    private var pending: [UInt8] = []
    public init() {}

    public mutating func append(_ bytes: [UInt8]) -> String {
        pending += bytes
        // The longest prefix that ends on a character boundary.
        var cut = pending.count
        var i = pending.count - 1
        var back = 0
        while i >= 0, back < 4 {
            let b = pending[i]
            if b & 0b1100_0000 == 0b1000_0000 { i -= 1; back += 1; continue }   // continuation byte
            let need = b & 0b1000_0000 == 0 ? 1 : b & 0b1110_0000 == 0b1100_0000 ? 2 : b & 0b1111_0000 == 0b1110_0000 ? 3 : 4
            if pending.count - i < need { cut = i }
            break
        }
        let out = String(decoding: pending[0..<cut], as: UTF8.self)
        pending.removeFirst(cut)
        return out
    }

    public mutating func flush() -> String {
        defer { pending = [] }
        return String(decoding: pending, as: UTF8.self)
    }
}

/// Server-Sent Events: feed lines, get each `data:` payload ("[DONE]" ends).
public struct SSEParser: Sendable {
    public init() {}
    /// The payload of a `data:` line, nil for anything else.
    public static func payload(_ line: String) -> String? {
        guard line.hasPrefix("data:") else { return nil }
        return String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
    }
}

/// Accumulates OpenAI-style streamed chat chunks: `delta.content` text and
/// `delta.tool_calls` fragments (an index, then the id and name once, and
/// the arguments in pieces).
public struct OpenAIStreamAccumulator: Sendable {
    public private(set) var content = ""
    private var calls: [Int: (id: String, name: String, args: String)] = [:]
    public private(set) var finished = false
    /// The last `finish_reason` seen. Any value finishes the stream (an unknown one from an unusual server too);
    /// "error" and "length" also make it a problem (`problem`).
    public private(set) var finishReason: String?
    private var errorMessage: String?
    private var sawError = false
    public init() {}

    /// Why what arrived must not be taken as an answer, though the stream may have "finished".
    public enum Problem: Equatable, Sendable { case serverError(String), lengthLimit, badToolCall }

    public var problem: Problem? {
        if sawError || finishReason == "error" { return .serverError(Self.safeMessage(errorMessage ?? "")) }
        if finishReason == "length" { return .lengthLimit }
        if calls.values.contains(where: { !$0.name.isEmpty && !$0.args.isEmpty && OwlJSON.parse($0.args) == nil }) { return .badToolCall }
        return nil
    }

    /// A server's own words, safe to put in the transcript: control characters and line breaks become spaces, runs of
    /// spaces one space, and at most 120 characters (a server may echo the prompt in its error).
    public static func safeMessage(_ raw: String) -> String {
        let cleaned = raw.unicodeScalars.map { $0.properties.generalCategory == .control || $0.properties.generalCategory == .format ? " " : String($0) }.joined()
        let one = cleaned.split(whereSeparator: { $0 == " " }).joined(separator: " ")
        return one.count > 120 ? String(one.prefix(120)) + "…" : one
    }

    /// Takes one chunk's JSON; returns the new text in it.
    @discardableResult
    public mutating func add(_ json: String) -> String {
        if json == "[DONE]" { finished = true; return "" }
        guard let obj = OwlJSON.parse(json) else { return "" }
        // `{"error": {"message": ...}}`, alone or next to choices (mlx-serve sends both on a failure mid-stream).
        if let e = obj["error"], !(e == .null) {
            sawError = true
            errorMessage = e["message"]?.string ?? e.string ?? errorMessage
        }
        guard let choice = obj["choices"].flatMap({ c -> OwlJSON? in
            if case .array(let a) = c { return a.first }
            return nil
        }) else { return "" }
        if let reason = choice["finish_reason"]?.string { finished = true; finishReason = reason }
        // Ollama's native /api/chat isn't used; a non-stream body here is "message".
        let delta = choice["delta"] ?? choice["message"]
        var new = ""
        if case .string(let t)? = delta?["content"] { new = t; content += t }
        if case .array(let parts)? = delta?["tool_calls"] {
            for (n, p) in parts.enumerated() {
                let i = p["index"]?.int ?? n
                var c = calls[i] ?? ("", "", "")
                if let id = p["id"]?.string, !id.isEmpty { c.id = id }
                if let f = p["function"] {
                    if let name = f["name"]?.string, !name.isEmpty, c.name != name { c.name += name }
                    if case .string(let a)? = f["arguments"] { c.args += a }
                    else if let a = f["arguments"], case .object = a { c.args = a.jsonString }
                }
                calls[i] = c
            }
        }
        return new
    }

    /// The tool calls, arguments parsed (unparseable arguments: empty).
    public var toolCalls: [OwlToolCall] {
        calls.keys.sorted().compactMap { k in
            let c = calls[k]!
            guard !c.name.isEmpty else { return nil }
            let args = c.args.isEmpty ? OwlJSON.object([:]) : (OwlJSON.parse(c.args) ?? .object([:]))
            return OwlToolCall(id: c.id.isEmpty ? "call_\(k)" : c.id, name: c.name, arguments: args)
        }
    }
}

/// The built-in engine's reply envelope, `{"answer":"…"}` or
/// `{"tool":"name","args":{…}}` (its grammar: `OwlToolGrammar`), parsed
/// as it streams: `answerSoFar` is the decoded answer text generated so far.
public struct EnvelopeStreamParser: Sendable {
    public private(set) var raw = ""
    private var emitted = 0
    /// The reply follows `OwlToolGrammar`, where a bare quotation mark ends the answer only before "}".
    private let bareQuotes: Bool
    public init(bareQuotes: Bool = false) { self.bareQuotes = bareQuotes }

    /// Adds generated text; returns the newly decoded part of the answer.
    public mutating func add(_ piece: String) -> String {
        raw += piece
        let answer = Self.partialAnswer(raw, bareQuotes: bareQuotes)
        // Counted in scalars: a piece may only add to the last character (a line feed after a carriage return,
        // the rest of a joined emoji), which leaves the number of characters as it was.
        let scalars = answer.unicodeScalars
        guard scalars.count > emitted else { return "" }
        let new = String(scalars.dropFirst(emitted))
        emitted = scalars.count
        return new
    }

    /// The decoded content of the "answer" string so far (an escape cut
    /// in half waits), or "" when the reply isn't an answer.
    public static func partialAnswer(_ raw: String, bareQuotes: Bool = false) -> String {
        guard let key = raw.range(of: "\"answer\"") else { return "" }
        var rest = raw[key.upperBound...].drop { $0 == " " || $0 == ":" || $0 == "\n" || $0 == "\t" }
        guard rest.first == "\"" else { return "" }
        rest = rest.dropFirst()
        var out = ""
        var it = rest.makeIterator()
        while let c = it.next() {
            if c == "\"" {
                guard bareQuotes else { break }
                // The end, or not known yet: nothing but white space, then "}", follows.
                var next = it, after = next.next()
                while after == " " || after == "\t" || after == "\n" { after = next.next() }
                if after == nil || after == "}" { break }
                out.append(c)
                continue
            }
            if c == "\\" {
                guard let e = it.next() else { break }
                switch e {
                case "b": out.append("\u{08}")
                case "f": out.append("\u{0C}")
                case "n": out.append("\n")
                case "t": out.append("\t")
                case "r": out.unicodeScalars.append("\r")
                case "u":
                    var hex = ""
                    for _ in 0..<4 { if let h = it.next() { hex.append(h) } }
                    guard hex.count == 4 else { return out }
                    guard let v = UInt32(hex, radix: 16) else { continue }
                    guard (0xD800...0xDBFF).contains(v) else {
                        if let s = Unicode.Scalar(v) { out.unicodeScalars.append(s) }
                        continue
                    }
                    // An emoji is two escapes: the second half may still be on its way.
                    var next = it
                    guard let slash = next.next() else { return out }
                    guard slash == "\\" else { continue }
                    guard let u = next.next() else { return out }
                    guard u == "u" else { continue }
                    var low = ""
                    for _ in 0..<4 { if let h = next.next() { low.append(h) } }
                    guard low.count == 4 else { return out }
                    guard let l = UInt32(low, radix: 16), (0xDC00...0xDFFF).contains(l) else { continue }
                    it = next
                    let high = (v - 0xD800) << 10
                    if let s = Unicode.Scalar(0x10000 + high + (l - 0xDC00)) { out.unicodeScalars.append(s) }
                default: out.append(e)
                }
                continue
            }
            out.append(c)
        }
        return out
    }

    /// The one tool call a whole reply stands for, or nil: the reply is the
    /// envelope and nothing else, for a tool that was offered. A JSON
    /// document the model repeats, which may have a "name" or "tool" of its
    /// own, is an answer (astra-801).
    public static func toolCall(_ raw: String, offered: [OwlToolSpec]) -> OwlToolCall? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{"), trimmed.hasSuffix("}"), case .object(let fields)? = OwlJSON.parse(trimmed),
              Set(fields.keys).isSubset(of: ["tool", "name", "args", "arguments"]),
              case .toolCalls(let calls)? = parse(trimmed), let call = calls.first,
              offered.contains(where: { $0.name.rawValue == call.name }) else { return nil }
        return call
    }

    /// The finished envelope: an answer or one tool call. `bareQuotes`: an answer that isn't JSON because of a quotation
    /// mark in it, or that stopped at the length limit, is its text.
    public static func parse(_ raw: String, bareQuotes: Bool = false) -> OwlTurn? {
        if let turn = parseJSON(raw) { return turn }
        guard bareQuotes, raw.range(of: #"^\s*\{\s*"answer"\s*:\s*""#, options: .regularExpression) != nil else { return nil }
        return .answer(partialAnswer(raw, bareQuotes: true))
    }

    private static func parseJSON(_ raw: String) -> OwlTurn? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let start = trimmed.firstIndex(of: "{"), let end = trimmed.lastIndex(of: "}"), start < end,
              let obj = OwlJSON.parse(String(trimmed[start...end])) else { return nil }
        if let a = obj["answer"]?.string { return .answer(a) }
        if let t = obj["tool"]?.string ?? obj["name"]?.string {
            return .toolCalls([OwlToolCall(id: "call_0", name: t, arguments: obj["args"] ?? obj["arguments"] ?? .object([:]))])
        }
        return nil
    }
}
