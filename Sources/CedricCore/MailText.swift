import Foundation

/// The encodings inside an email: character sets, encoded words, parameters, base64 and quoted-printable.
/// All of it lenient: what can't be read stays as written.
enum MailText {
    // MARK: Character sets

    /// `unknown`: the name, when Owlink doesn't know it and the bytes needed it. They are then shown as Latin-1.
    static func decode(_ b: [UInt8], charset: String?) -> (text: String, unknown: String?) {
        let name = (charset ?? "").trimmingCharacters(in: CharacterSet(charactersIn: " \t\"'")).lowercased()
        let utf16 = name.hasPrefix("utf-16") || name.hasPrefix("utf-32")
        if !utf16, b.allSatisfy({ $0 < 0x80 && $0 != 0x1B }) { return (String(decoding: b, as: UTF8.self), nil) }
        let data = Data(b)
        func latin() -> String { String(data: data, encoding: .windowsCP1252) ?? String(data: data, encoding: .isoLatin1) ?? String(decoding: b, as: UTF8.self) }
        switch name {
        case "", "us-ascii", "ascii", "ansi_x3.4-1968", "utf-8", "utf8":
            // Mail that names no character set, or the wrong one of these, is UTF-8 or Western.
            return (String(data: data, encoding: .utf8) ?? (name.hasPrefix("utf") ? String(decoding: b, as: UTF8.self) : latin()), nil)
        case "iso-8859-1", "latin1", "iso8859-1", "windows-1252", "cp1252": return (latin(), nil)
        default: break
        }
        // GB 18030 holds all of the older two.
        let known = ["gb2312", "gbk", "x-gbk", "cp936"].contains(name) ? "gb18030" : name.hasPrefix("cp125") ? "windows-" + name.dropFirst(2) : name
        let cf = CFStringConvertIANACharSetNameToEncoding(known as CFString)
        guard cf != kCFStringEncodingInvalidId else { return (latin(), MailText.clean(String(name.prefix(40)))) }
        let encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
        if let s = String(data: data, encoding: encoding) { return (s, nil) }
        // One bad byte shouldn't lose the rest: line by line, the bad ones as Latin-1.
        guard !utf16 else { return (String(decoding: b, as: UTF8.self), nil) }
        return (b.split(separator: 0x0A, omittingEmptySubsequences: false).map { line in
            String(data: Data(line), encoding: encoding) ?? String(data: Data(line), encoding: .isoLatin1) ?? ""
        }.joined(separator: "\n"), nil)
    }

    private nonisolated(unsafe) static let meta = try! NSRegularExpression(pattern: #"<meta\b[^>]{0,200}?charset\s*=\s*["']?([A-Za-z0-9_:.-]{1,40})"#, options: .caseInsensitive)

    /// The character set an HTML part names in its own `<meta>`.
    static func metaCharset(_ b: [UInt8]) -> String? {
        let head = String(decoding: b.prefix(2_048), as: UTF8.self)
        guard let m = meta.firstMatch(in: head, range: NSRange(location: 0, length: head.utf16.count)) else { return nil }
        return (head as NSString).substring(with: m.range(at: 1))
    }

    // MARK: Header text

    /// Without control characters, and without the marks that turn text around: "gpj.exe" can't be shown as "exe.jpg".
    static func clean(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        for u in s.unicodeScalars {
            switch u.value {
            case 0x09, 0x0A, 0x0D: out.append(" ")
            case 0..<0x20, 0x7F..<0xA0, 0x200E, 0x200F, 0x202A...0x202E, 0x2066...0x2069: continue
            default: out.append(u)
            }
        }
        return String(out).trimmingCharacters(in: .whitespaces)
    }

    /// RFC 2047's `=?charset?B|Q?…?=` decoded. Words side by side are one text, also when a character is split between them.
    static func decodeWords(_ s: String) -> String {
        guard s.contains("=?") else { return s }
        let u = Array(s.utf8)
        var out: [UInt8] = [], pending: [UInt8] = [], pendingSet = "", gap: [UInt8] = []
        func flush() {
            if !pending.isEmpty { out += Array(decode(pending, charset: pendingSet).text.utf8) }
            pending = []
        }
        func find(_ c: UInt8, _ from: Int) -> Int? {
            var k = from
            // No part of a word but its text is long, and that is one line at most.
            while k < u.count, k - from < 4_096 { if u[k] == c { return k }; k += 1 }
            return nil
        }
        var i = 0, afterWord = false
        while i < u.count {
            if u[i] == 0x3D, i + 1 < u.count, u[i + 1] == 0x3F, let a = find(0x3F, i + 2), a > i + 2, a + 2 < u.count, u[a + 2] == 0x3F,
               let end = wordEnd(u, a + 3) {
                let kind = u[a + 1] | 0x20
                if kind == 0x62 || kind == 0x71 {
                    // `utf-8*en`: the language after the star isn't part of the name.
                    let set = String(decoding: u[(i + 2)..<a].prefix { $0 != 0x2A }, as: UTF8.self).lowercased()
                    let text = u[(a + 3)..<end]
                    let bytes = kind == 0x62 ? base64(text) : quotedPrintable(ArraySlice(text.map { $0 == 0x5F ? 0x20 : $0 }))
                    if !afterWord { out += gap }
                    gap = []
                    if set != pendingSet { flush() }
                    pendingSet = set
                    pending += bytes
                    afterWord = true
                    i = end + 2
                    continue
                }
            }
            if afterWord, u[i] == 0x20 || u[i] == 0x09 || u[i] == 0x0A || u[i] == 0x0D { gap.append(u[i]); i += 1; continue }
            flush()
            out += gap
            gap = []
            afterWord = false
            out.append(u[i])
            i += 1
        }
        flush()
        return String(decoding: out + gap, as: UTF8.self)
    }

    /// The `?=` that ends an encoded word whose text starts at `from`.
    private static func wordEnd(_ u: [UInt8], _ from: Int) -> Int? {
        var k = from
        while k + 1 < u.count, k - from < 4_096 {
            if u[k] == 0x3F { return u[k + 1] == 0x3D ? k : nil }
            k += 1
        }
        return nil
    }

    /// `value; name="x"; name*=utf-8''%e2…; name*0="a"; name*1="b"` (RFC 2045, 2231). Names in lower case.
    static func parameters(_ s: String) -> (value: String, params: [String: String]) {
        var pieces: [[UInt8]] = [[]], quoted = false, escaped = false, comment = 0
        for c in s.utf8 {
            if escaped { if comment == 0 { pieces[pieces.count - 1].append(c) }; escaped = false; continue }
            if c == 0x5C, quoted || comment > 0 { escaped = true; if quoted { pieces[pieces.count - 1].append(c) }; continue }
            if !quoted, c == 0x28 { comment += 1; continue }
            if comment > 0 { if c == 0x29 { comment -= 1 }; continue }
            if c == 0x22 { quoted.toggle() }
            if c == 0x3B, !quoted {
                guard pieces.count < 200 else { break }
                pieces.append([])
            } else { pieces[pieces.count - 1].append(c) }
        }
        func trimmed(_ b: ArraySlice<UInt8>) -> String { String(decoding: b, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
        var params: [String: String] = [:]
        var split: [String: [(index: Int, percent: Bool, value: String)]] = [:]
        for p in pieces.dropFirst() {
            guard let eq = p.firstIndex(of: 0x3D) else { continue }
            var name = trimmed(p[..<eq]).lowercased()
            var value = trimmed(p[(eq + 1)...])
            if value.hasPrefix("\"") {
                value.removeFirst()
                if value.hasSuffix("\"") { value.removeLast() }
                value = unescaped(value)
            }
            guard name.contains("*") else { if params[name] == nil { params[name] = value }; continue }
            let percent = name.hasSuffix("*")
            if percent { name.removeLast() }
            var index = 0
            if let star = name.firstIndex(of: "*") {
                guard let n = Int(name[name.index(after: star)...]) else { continue }
                index = n
                name = String(name[..<star])
            }
            split[name, default: []].append((index, percent, value))
        }
        for (name, segments) in split {
            var bytes: [UInt8] = [], charset: String?
            for (k, s) in segments.sorted(by: { $0.index < $1.index }).enumerated() {
                var v = Substring(s.value)
                if k == 0, s.percent, let a = v.firstIndex(of: "'"), let b = v[v.index(after: a)...].firstIndex(of: "'") {
                    charset = String(v[..<a])
                    v = v[v.index(after: b)...]
                }
                bytes += s.percent ? percentDecoded(v) : Array(v.utf8)
            }
            params[name] = decode(bytes, charset: charset).text
        }
        return (trimmed(pieces[0][...]), params)
    }

    private static func unescaped(_ s: String) -> String {
        guard s.contains("\\") else { return s }
        var out = "", escaped = false
        for c in s { if !escaped, c == "\\" { escaped = true } else { out.append(c); escaped = false } }
        return out
    }

    static func percentDecoded(_ s: Substring) -> [UInt8] {
        let u = Array(s.utf8)
        var out: [UInt8] = [], i = 0
        while i < u.count {
            if u[i] == 0x25, i + 2 < u.count, let a = hex(u[i + 1]), let b = hex(u[i + 2]) { out.append(a << 4 | b); i += 3 } else { out.append(u[i]); i += 1 }
        }
        return out
    }

    struct Address: Equatable { var name: String; var address: String }

    /// The people in a From, To or Cc header (as in the file: names are decoded here, after the split, so a comma in one doesn't split it).
    static func addresses(_ raw: String) -> [Address] {
        var out: [Address] = [], name: [UInt8] = [], address: [UInt8] = [], comment: [UInt8] = []
        var quoted = false, angle = false, escaped = false, depth = 0
        func text(_ b: [UInt8]) -> String { clean(decodeWords(String(decoding: b, as: UTF8.self))) }
        func flush() {
            var a = Address(name: text(name), address: clean(String(decoding: address, as: UTF8.self)))
            if a.address.isEmpty { a = Address(name: text(comment), address: a.name) }
            if !a.address.isEmpty || !a.name.isEmpty { out.append(a) }
            name = []; address = []; comment = []
            angle = false
        }
        for c in raw.utf8 {
            if escaped { if depth > 0 { comment.append(c) } else { name.append(c) }; escaped = false; continue }
            if c == 0x5C, quoted || depth > 0 { escaped = true; continue }
            if depth > 0 {
                if c == 0x28 { depth += 1 } else if c == 0x29 { depth -= 1; if depth == 0 { continue } }
                comment.append(c)
                continue
            }
            if angle { if c == 0x3E { angle = false } else { address.append(c) }; continue }
            switch c {
            case 0x22: quoted.toggle()
            case _ where quoted: name.append(c)
            case 0x28: depth = 1
            case 0x3C: angle = true; address = []
            case 0x2C, 0x3B: flush()
            // "undisclosed-recipients:;", "Team: a@b, c@d;": the group's name isn't a person's.
            case 0x3A: name = []
            default: name.append(c)
            }
        }
        flush()
        return out
    }

    // MARK: Transfer encodings

    static func hex(_ c: UInt8) -> UInt8? {
        switch c {
        case 0x30...0x39: return c - 0x30
        case 0x41...0x46: return c - 0x37
        case 0x61...0x66: return c - 0x57
        default: return nil
        }
    }

    static func quotedPrintable(_ s: ArraySlice<UInt8>) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(s.count)
        var i = s.startIndex
        while i < s.endIndex {
            guard s[i] == 0x3D else { out.append(s[i]); i += 1; continue }
            if i + 2 < s.endIndex, let a = hex(s[i + 1]), let b = hex(s[i + 2]) { out.append(a << 4 | b); i += 3; continue }
            // A soft line break, with any spaces a mail server added.
            var k = i + 1
            while k < s.endIndex, s[k] == 0x20 || s[k] == 0x09 || s[k] == 0x0D { k += 1 }
            if k == s.endIndex { break }
            if s[k] == 0x0A { i = k + 1 } else { out.append(0x3D); i += 1 }
        }
        return out
    }

    /// Whatever isn't base64 is skipped, and padding may be missing.
    static func base64(_ s: ArraySlice<UInt8>) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(s.count / 4 * 3 + 3)
        var bits: UInt32 = 0, n = 0
        for c in s {
            let v: UInt8
            switch c {
            case 0x41...0x5A: v = c - 0x41
            case 0x61...0x7A: v = c - 0x47
            case 0x30...0x39: v = c + 4
            case 0x2B, 0x2D: v = 62
            case 0x2F, 0x5F: v = 63
            // Padding: what follows starts anew.
            case 0x3D: n = 0; bits = 0; continue
            default: continue
            }
            bits = bits << 6 | UInt32(v)
            n += 6
            if n >= 8 { n -= 8; out.append(UInt8(truncatingIfNeeded: bits >> UInt32(n))) }
        }
        return out
    }

    /// `format=flowed` (RFC 3676): lines that end in a space continue on the next one.
    static func unflowed(_ s: String, delSp: Bool) -> String {
        var out: [String] = [], depth = -1
        for raw in s.split(separator: "\n", omittingEmptySubsequences: false) {
            let quotes = raw.prefix { $0 == ">" }.count
            var line = raw.dropFirst(quotes)
            if line.first == " " { line = line.dropFirst() }
            let flows = line.last == " " && line != "-- "
            let text = String(flows && delSp ? line.dropLast() : line)
            if depth == quotes, line != "-- ", !out.isEmpty { out[out.count - 1] += text }
            else { out.append((quotes > 0 ? String(repeating: ">", count: quotes) + " " : "") + text) }
            depth = flows ? quotes : -1
        }
        return out.joined(separator: "\n")
    }
}
