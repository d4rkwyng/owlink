import Foundation

/// One property line of an iCalendar (RFC 5545) or vCard (RFC 6350, and the
/// older 3.0 and 2.1) file, unfolded: `group.NAME;PARAM=value:VALUE`.
struct ContentLine: Equatable, Sendable {
    /// `item1` in `item1.TEL:…` (Apple's grouping), uppercased; "" for none.
    var group = ""
    /// Uppercased.
    var name: String
    /// Names uppercased. A vCard 2.1 parameter with no name (`TEL;HOME:`) is a TYPE.
    var params: [String: [String]] = [:]
    /// As written: `unescaped` and `components` read it.
    var value: String

    func param(_ name: String) -> String? { params[name]?.first }
    /// TYPE values, uppercased.
    var types: [String] { (params["TYPE"] ?? []).map { $0.uppercased() } }

    /// The value as text: `\n` a line break, `\,` `\;` `\\` the character.
    var text: String { Self.unescape(value) }

    static func unescape(_ s: String) -> String {
        guard s.contains("\\") else { return s }
        var out = "", escaped = false
        for c in s {
            if escaped {
                out.append(c == "n" || c == "N" ? "\n" : c)
                escaped = false
            } else if c == "\\" { escaped = true } else { out.append(c) }
        }
        if escaped { out.append("\\") }
        return out
    }

    /// The value split at each `separator` that isn't escaped, each part as text.
    func parts(_ separator: Character) -> [String] {
        var out: [String] = [], part = "", escaped = false
        for c in value {
            if escaped { part.append(c); escaped = false; continue }
            if c == "\\" { escaped = true; part.append(c); continue }
            if c == separator { out.append(Self.unescape(part)); part = "" } else { part.append(c) }
        }
        out.append(Self.unescape(part))
        return out
    }

    /// `line` (unfolded), or nil when it isn't a property line.
    static func parse(_ line: String) -> ContentLine? {
        let u = Array(line.utf8)
        // The first ":" outside quotes ends the name and parameters.
        var cuts: [Int] = [], quoted = false, colon = -1
        for (i, b) in u.enumerated() {
            if b == 0x22 { quoted.toggle() } else if quoted { continue }
            else if b == 0x3B { cuts.append(i) } else if b == 0x3A { colon = i; break }
        }
        // A stray quote before the colon: read on without quoting.
        if colon < 0, let i = u.firstIndex(of: 0x3A) {
            colon = i
            cuts = u[..<i].indices.filter { u[$0] == 0x3B }
        }
        guard colon > 0 else { return nil }
        func str(_ r: Range<Int>) -> String { String(decoding: u[r], as: UTF8.self) }
        let ends = cuts + [colon]
        var name = str(0..<ends[0]).trimmingCharacters(in: .whitespaces).uppercased()
        guard !name.isEmpty, name.utf8.allSatisfy({ ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x5A) || $0 == 0x2D || $0 == 0x2E || $0 == 0x5F })
        else { return nil }
        var out = ContentLine(name: "", value: str((colon + 1)..<u.count))
        if let dot = name.firstIndex(of: ".") {
            out.group = String(name[..<dot])
            name = String(name[name.index(after: dot)...])
        }
        out.name = name
        for (a, b) in zip(ends, ends.dropFirst()) {
            let p = str((a + 1)..<b)
            guard let eq = p.firstIndex(of: "=") else {
                if !p.isEmpty { out.params["TYPE", default: []].append(p) }
                continue
            }
            let key = p[..<eq].trimmingCharacters(in: .whitespaces).uppercased()
            out.params[key, default: []] += values(p[p.index(after: eq)...])
        }
        return out
    }

    /// `a,"b,c"` → a and b,c. Old vCards quote the whole list (`TYPE="home,voice"`): TYPE is split again by its reader.
    private static func values(_ s: Substring) -> [String] {
        var out: [String] = [], v = "", quoted = false
        for c in s {
            if c == "\"" { quoted.toggle() } else if c == ",", !quoted { out.append(v); v = "" } else { v.append(c) }
        }
        out.append(v)
        return out
    }

    /// The property lines of `text`, in order. Folded lines (a break, then a
    /// space or tab) are joined, and so are quoted-printable soft breaks
    /// (`=` at the end of a line, vCard 2.1). `body` returns false to stop.
    static func forEach(in text: String, _ body: (ContentLine) -> Bool) {
        var current: [UInt8] = []
        var text = text
        text.makeContiguousUTF8()
        var going = true
        func flush() {
            guard !current.isEmpty else { return }
            if let l = parse(String(decoding: current, as: UTF8.self)) { going = body(l) }
            current.removeAll(keepingCapacity: true)
        }
        text.utf8.withContiguousStorageIfAvailable { b in
            var i = 0
            if b.count >= 3, b[0] == 0xEF, b[1] == 0xBB, b[2] == 0xBF { i = 3 }
            while i < b.count, going {
                var e = i
                while e < b.count, b[e] != 0x0A, b[e] != 0x0D { e += 1 }
                if e > i, b[i] == 0x20 || b[i] == 0x09, !current.isEmpty {
                    current.append(contentsOf: b[(i + 1)..<e])
                } else if current.last == 0x3D, isQuotedPrintable(current) {
                    current.removeLast()
                    current.append(contentsOf: b[i..<e])
                } else {
                    flush()
                    current.append(contentsOf: b[i..<e])
                }
                i = e
                if i < b.count { i += b[i] == 0x0D && i + 1 < b.count && b[i + 1] == 0x0A ? 2 : 1 }
            }
        }
        if going { flush() }
    }

    private static func isQuotedPrintable(_ line: [UInt8]) -> Bool {
        guard let colon = line.firstIndex(of: 0x3A) else { return false }
        return String(decoding: line[..<colon], as: UTF8.self).uppercased().contains("QUOTED-PRINTABLE")
    }

    /// The value with a quoted-printable encoding undone, in its CHARSET (UTF-8 otherwise).
    var decodingQuotedPrintable: ContentLine {
        guard param("ENCODING")?.uppercased() == "QUOTED-PRINTABLE" || types.contains("QUOTED-PRINTABLE") else { return self }
        var bytes: [UInt8] = []
        let u = Array(value.utf8)
        var i = 0
        func hex(_ b: UInt8) -> UInt8? {
            switch b {
            case 0x30...0x39: return b - 0x30
            case 0x41...0x46: return b - 0x37
            case 0x61...0x66: return b - 0x57
            default: return nil
            }
        }
        while i < u.count {
            if u[i] == 0x3D, i + 2 < u.count, let h = hex(u[i + 1]), let l = hex(u[i + 2]) {
                bytes.append(h << 4 | l)
                i += 3
            } else { bytes.append(u[i]); i += 1 }
        }
        var out = self
        var encoding = String.Encoding.utf8
        if let charset = param("CHARSET") {
            let cf = CFStringConvertIANACharSetNameToEncoding(charset as CFString)
            if cf != kCFStringEncodingInvalidId { encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf)) }
        }
        let s = String(bytes: bytes, encoding: encoding) ?? String(decoding: bytes, as: UTF8.self)
        out.value = s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        return out
    }
}
