import Foundation

/// Exactness checks for binary-plist saves and opens.
///
/// Foundation's plist parser normalizes some input without a word (a
/// duplicate dictionary key keeps the last, an `encoding="ISO-8859-1"`
/// declaration re-decodes UTF-8 bytes, `AQIDBA=` is three bytes, `2024-04-31`
/// is May 1, `-0.0` is written as `0.0`). So the XML is parsed a second time,
/// independently and strictly (XMLParser, the SAX parser: it exists on macOS
/// and iOS, where XMLDocument does not), into the values the text says, and
/// that tree is compared bit for bit with what Foundation produced.
enum PlistExact {
    /// A dictionary key compared by its Unicode scalars (Swift's String
    /// equality treats "é" and "e" + U+0301 as one key; a plist does not).
    struct Key: Hashable {
        let shown: String
        let scalars: [UInt32]
        init(_ s: String) { shown = s; scalars = s.unicodeScalars.map(\.value) }
        static func == (a: Key, b: Key) -> Bool { a.scalars == b.scalars }
        func hash(into h: inout Hasher) { h.combine(scalars) }
    }

    /// A property-list value in a form that compares exactly.
    indirect enum Node {
        case dict([Key: Node])
        case array([Node])
        case string([UInt32])
        case data(Data)
        case date(UInt64)      // bit pattern of the Double
        case integer(String)   // canonical decimal
        case real(UInt64)      // bit pattern of the Double
        case bool(Bool)

        var kind: String {
            switch self {
            case .dict: "dictionary"
            case .array: "array"
            case .string: "string"
            case .data: "data"
            case .date: "date"
            case .integer: "integer"
            case .real: "real"
            case .bool: "boolean"
            }
        }
    }

    /// Where the text and Foundation's reading part ways, e.g. `root › Office › [2]`.
    struct Mismatch: Error { let path: [String] }

    static func describe(_ path: [String]) -> String { path.joined(separator: " › ") }

    /// `<real>` text that means zero: an optional sign, then only zeros in
    /// the digits before any exponent (`0`, `-0.0`, `0e5`). `1e-999` is not:
    /// it parses as zero only because it underflows.
    static func isZeroLiteral(_ text: String) -> Bool {
        var s = Substring(text)
        if let f = s.first, f == "+" || f == "-" { s = s.dropFirst() }
        let mantissa = s.prefix { $0 != "e" && $0 != "E" }
        let digits = mantissa.filter { $0 != "." }
        return !digits.isEmpty && digits.allSatisfy { $0 == "0" }
    }

    /// `<real>` text that names infinity or NaN itself (as Foundation writes
    /// them), rather than a finite number too large to store.
    static func isNonFiniteLiteral(_ text: String) -> Bool {
        var s = text.lowercased()[...]
        if let f = s.first, f == "+" || f == "-" { s = s.dropFirst() }
        return s == "inf" || s == "infinity" || s == "nan"
    }

    // MARK: Foundation's object -> Node

    static func node(of object: Any, path: [String] = ["root"]) throws -> Node {
        let ns = object as AnyObject
        if CFGetTypeID(ns) == CFBooleanGetTypeID() { return .bool((ns as! NSNumber).boolValue) }
        if let n = object as? NSNumber {
            if CFNumberIsFloatType(n) { return .real(n.doubleValue.bitPattern) }
            return .integer(n.stringValue)
        }
        if let s = object as? String { return .string(s.unicodeScalars.map(\.value)) }
        if let d = object as? Data { return .data(d) }
        if let d = object as? Date { return .date(d.timeIntervalSinceReferenceDate.bitPattern) }
        if let a = object as? [Any] {
            return .array(try a.enumerated().map { try node(of: $1, path: path + ["[\($0)]"]) })
        }
        if let d = object as? [String: Any] {
            var out: [Key: Node] = [:]
            for (k, v) in d { out[Key(k)] = try node(of: v, path: path + [k]) }
            return .dict(out)
        }
        throw Mismatch(path: path)
    }

    // MARK: deep compare

    /// The path of the first difference, or nil when bit-identical.
    static func firstDifference(_ a: Node, _ b: Node, path: [String] = ["root"]) -> [String]? {
        switch (a, b) {
        case let (.dict(x), .dict(y)):
            for k in x.keys.sorted(by: { $0.scalars.lexicographicallyPrecedes($1.scalars) }) {
                guard let yv = y[k] else { return path + [k.shown] }
                if let d = firstDifference(x[k]!, yv, path: path + [k.shown]) { return d }
            }
            for k in y.keys where x[k] == nil { return path + [k.shown] }
            return nil
        case let (.array(x), .array(y)):
            for i in 0..<min(x.count, y.count) {
                if let d = firstDifference(x[i], y[i], path: path + ["[\(i)]"]) { return d }
            }
            return x.count == y.count ? nil : path + ["[\(min(x.count, y.count))]"]
        case let (.string(x), .string(y)): return x == y ? nil : path
        case let (.data(x), .data(y)): return x == y ? nil : path
        case let (.date(x), .date(y)): return x == y ? nil : path
        case let (.integer(x), .integer(y)): return x == y ? nil : path
        case let (.real(x), .real(y)): return x == y ? nil : path
        case let (.bool(x), .bool(y)): return x == y ? nil : path
        default: return path
        }
    }

    /// Whether two Foundation objects are the same property list, bit for bit.
    static func identical(_ a: Any, _ b: Any) -> Bool {
        guard let x = try? node(of: a), let y = try? node(of: b) else { return false }
        return firstDifference(x, y) == nil
    }

    // MARK: the XML text -> Node, strictly

    /// Anything but UTF-8 (or no encoding) in the XML declaration. The text is
    /// written as UTF-8 bytes, which a different declaration would re-decode.
    static func declaredEncoding(_ text: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: #"\A\s*<\?xml\s[^>]*?encoding\s*=\s*["']([^"']*)["']"#),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let r = Range(m.range(at: 1), in: text) else { return nil }
        return String(text[r])
    }

    static func expected(fromXML data: Data) throws -> Node {
        let builder = Builder()
        let parser = XMLParser(data: data)
        parser.delegate = builder
        parser.shouldResolveExternalEntities = false
        let ok = parser.parse()
        if let m = builder.failure { throw m }
        guard ok, let root = builder.root else { throw Mismatch(path: ["root"]) }
        return root
    }

    private final class Builder: NSObject, XMLParserDelegate {
        struct Frame { var isDict: Bool; var dict: [Key: Node] = [:]; var array: [Node] = []; var pendingKey: Key? }
        var frames: [Frame] = []
        var root: Node?
        var failure: Mismatch?
        var leaf: String?
        var text = ""
        var sawPlist = false

        func here(extra: String? = nil) -> [String] {
            var p = ["root"]
            for f in frames { if f.isDict { if let k = f.pendingKey { p.append(k.shown) } } else { p.append("[\(f.array.count)]") } }
            if let extra { p.append(extra) }
            return p
        }
        func fail(_ extra: String? = nil) { if failure == nil { failure = Mismatch(path: here(extra: extra)); } }

        func add(_ n: Node) {
            guard !frames.isEmpty else {
                if root != nil { fail() } else { root = n }
                return
            }
            let i = frames.count - 1
            if frames[i].isDict {
                guard let k = frames[i].pendingKey else { return fail() }
                frames[i].dict[k] = n
                frames[i].pendingKey = nil
            } else { frames[i].array.append(n) }
        }

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
            guard failure == nil else { return parser.abortParsing() }
            if leaf != nil { return fail() }
            switch name {
            case "plist": if sawPlist || !frames.isEmpty { fail() }; sawPlist = true
            case "dict": frames.append(Frame(isDict: true))
            case "array": frames.append(Frame(isDict: false))
            case "key":
                guard let f = frames.last, f.isDict, f.pendingKey == nil else { return fail() }
                leaf = name; text = ""
            case "string", "data", "date", "integer", "real":
                guard sawPlist else { return fail() }
                if let f = frames.last, f.isDict, f.pendingKey == nil { return fail() }
                leaf = name; text = ""
            case "true", "false":
                guard sawPlist else { return fail() }
                if let f = frames.last, f.isDict, f.pendingKey == nil { return fail() }
                leaf = name; text = ""
            default: fail()
            }
            if failure != nil { parser.abortParsing() }
        }

        func parser(_ parser: XMLParser, foundCharacters s: String) { if leaf != nil { text += s } }
        func parser(_ parser: XMLParser, foundCDATA d: Data) { if leaf != nil { text += String(decoding: d, as: UTF8.self) } }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            guard failure == nil else { return }
            switch name {
            case "plist": break
            case "dict", "array":
                guard let f = frames.popLast() else { return fail() }
                add(f.isDict ? .dict(f.dict) : .array(f.array))
            default:
                guard leaf == name else { return fail() }
                leaf = nil
                if name == "key" {
                    let k = Key(text)
                    if frames[frames.count - 1].dict[k] != nil { return fail(text) }
                    frames[frames.count - 1].pendingKey = k
                    return
                }
                guard let n = Self.leafNode(name, text) else { return fail() }
                add(n)
            }
            if failure != nil { parser.abortParsing() }
        }

        func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) { if failure == nil { failure = Mismatch(path: here()) } }

        static func leafNode(_ name: String, _ raw: String) -> Node? {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            switch name {
            case "string": return .string(raw.unicodeScalars.map(\.value))
            case "true": return .bool(true)
            case "false": return .bool(false)
            case "data":
                let stripped = String(raw.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) })
                guard let d = Data(base64Encoded: stripped), d.base64EncodedString() == stripped else { return nil }
                return .data(d)
            case "date":
                let f = ISO8601DateFormatter()
                f.formatOptions = [.withInternetDateTime]
                guard let d = f.date(from: trimmed), f.string(from: d) == trimmed else { return nil }
                return .date(d.timeIntervalSinceReferenceDate.bitPattern)
            case "integer":
                // `+8` and `008` are 8, as Foundation reads them: a binary file keeps the value, not its spelling.
                if let v = Int64(trimmed) { return .integer(String(v)) }
                if let v = UInt64(trimmed) { return .integer(String(v)) }
                return nil
            case "real":
                guard let v = Double(trimmed) else { return nil }
                // A number out of range overflows to infinity or underflows
                // to zero: Foundation would store that, not what was typed.
                if !v.isFinite, !PlistExact.isNonFiniteLiteral(trimmed) { return nil }
                if v == 0, !PlistExact.isZeroLiteral(trimmed) { return nil }
                return .real(v.bitPattern)
            default: return nil
            }
        }
    }
}
