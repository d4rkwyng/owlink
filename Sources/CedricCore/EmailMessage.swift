import Foundation

/// An email file (.eml, and Apple Mail's .emlx) read for its preview: RFC 5322 headers, MIME parts
/// (RFC 2045–2047, 2231) and attachments. Nothing here throws or traps: a broken message gives what can be read.
/// Attachments are only measured, never decoded, except pictures the message's HTML shows.
struct EmailMessage: Sendable {
    struct Header: Equatable, Sendable {
        var name: String
        /// Unfolded, encoded words not decoded.
        var raw: String
        var value: String { MailText.clean(MailText.decodeWords(raw)) }
    }
    struct Attachment: Equatable, Sendable {
        var name: String
        /// "application/pdf"
        var type: String
        /// Bytes, worked out from the encoded length.
        var size: Int
        var contentID = ""
    }
    /// A stretch of the message: its plain text, its HTML, or both versions of the same thing.
    struct Block: Equatable, Sendable {
        var plain: String?
        var html: [String] = []
    }

    var headers: [Header] = []
    var blocks: [Block] = []
    var attachments: [Attachment] = []
    /// Messages attached to this one.
    var nested: [EmailMessage] = []
    /// Pictures by Content-ID, as `data:` URLs.
    var pictures: [String: String] = [:]
    var encrypted = false
    /// Character sets Owlink doesn't know, whose text is shown as Latin-1.
    var unknownCharsets: [String] = []
    /// Something was too long, too deep or too many to read in full.
    var truncated = false

    func header(_ name: String) -> String? {
        headers.first { $0.name.caseInsensitiveCompare(name) == .orderedSame && !$0.raw.isEmpty }?.value
    }

    /// `text` as the editor holds it. `encoding`: how its file was read, so the message's own 8-bit bytes can be
    /// had back and read in the character set the message names.
    static func parse(_ text: String, encoding: TextEncoding = .utf8) -> EmailMessage {
        var reader = EmailReader(bytes: Array(text.utf8), fileEncoding: encoding)
        return reader.read()
    }

    /// Whether `text` starts like a raw email. "From: … To: … Subject: …" alone may be anyone's notes, so a header
    /// only mail software writes is needed too.
    static func looksLikeEmail(_ text: Substring) -> Bool {
        var seen = Set<String>(), lines = 0
        // By newline characters: "\r\n" is one, and not equal to "\n".
        for line in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            lines += 1
            if line.isEmpty { break }
            if line.first == " " || line.first == "\t" { if lines == 1 { return false }; continue }
            if lines == 1, line.hasPrefix("From ") { continue }
            guard let colon = line.firstIndex(of: ":"), colon != line.startIndex,
                  line[..<colon].utf8.allSatisfy({ $0 > 0x20 && $0 < 0x7F }) else { return false }
            seen.insert(line[..<colon].lowercased())
        }
        return seen.contains("from") && !seen.isDisjoint(with: ["message-id", "mime-version", "received", "return-path"])
            && !seen.isDisjoint(with: ["date", "subject", "to"])
    }
}

/// Reads one file. Bounded: parts, nesting and decoded sizes all have a limit.
struct EmailReader {
    static let maxHeaders = 1_000
    static let maxHeaderBytes = 256 * 1024
    static let maxDepth = 16
    static let maxParts = 2_000
    /// Encoded bytes of one text or HTML part that are read.
    static let maxText = 8_000_000
    /// Base64 characters of one picture, and of all of them.
    static let maxPicture = 7_000_000
    static let maxPictures = 20_000_000

    let bytes: [UInt8]
    let fileEncoding: TextEncoding
    private var parts = 0
    private var pictureRoom = EmailReader.maxPictures

    init(bytes: [UInt8], fileEncoding: TextEncoding) {
        self.bytes = bytes
        self.fileEncoding = fileEncoding
    }

    struct Part {
        var type = "text/plain"
        var params: [String: String] = [:]
        var disposition = ""
        var filename = ""
        var transfer = ""
        var contentID = ""
        var body: Range<Int>
        var depth: Int
    }

    mutating func read() -> EmailMessage { message(Self.emlx(bytes) ?? 0..<bytes.count, depth: 0) }

    /// Apple Mail's own file: the message's length on a line, the message, then a property list.
    private static func emlx(_ b: [UInt8]) -> Range<Int>? {
        var i = 0
        while i < b.count, b[i] == 0x20 { i += 1 }
        let digits = i
        while i < b.count, i - digits < 12, b[i] >= 0x30, b[i] <= 0x39 { i += 1 }
        guard i > digits else { return nil }
        while i < b.count, b[i] == 0x20 || b[i] == 0x0D { i += 1 }
        guard i < b.count, b[i] == 0x0A else { return nil }
        let start = i + 1
        // The length counts the file's bytes, which the text may no longer have (line endings): find the list itself.
        let tail = max(start, b.count - 65_536)
        let mark = Array("<?xml".utf8), list = Data("<plist".utf8)
        var end = b.count, k = b.count - mark.count
        while k > tail {
            if b[k] == mark[0], b[k - 1] == 0x0A, b[k..<(k + mark.count)].elementsEqual(mark), Data(b[k...]).range(of: list) != nil { end = k; break }
            k -= 1
        }
        return start..<end
    }

    // MARK: Lines and headers

    /// The end of the line at `i`: its "\n", or `limit`.
    private func lineEnd(_ i: Int, _ limit: Int) -> Int {
        bytes.withUnsafeBufferPointer { b in
            guard i < limit, let base = b.baseAddress, let p = memchr(base + i, 0x0A, limit - i) else { return limit }
            return base.distance(to: p.assumingMemoryBound(to: UInt8.self))
        }
    }

    private func string(_ r: Range<Int>) -> String { String(decoding: bytes[r], as: UTF8.self) }

    /// The headers at the start of `range`, and where the body starts.
    private func headers(_ range: Range<Int>, truncated: inout Bool) -> ([EmailMessage.Header], Int) {
        var out: [EmailMessage.Header] = [], i = range.lowerBound, kept = 0
        var name = "", value: [UInt8] = []
        func flush() {
            if !name.isEmpty {
                out.append(.init(name: name, raw: String(decoding: value, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)))
            }
            name = ""
            value = []
        }
        while i < range.upperBound {
            let e = lineEnd(i, range.upperBound)
            let stop = e > i && bytes[e - 1] == 0x0D ? e - 1 : e
            let next = min(e + 1, range.upperBound)
            if stop == i {
                // Blank lines before the first header don't end them.
                if out.isEmpty, name.isEmpty { i = next; continue }
                flush()
                return (out, next)
            }
            if bytes[i] == 0x20 || bytes[i] == 0x09 {
                if kept < Self.maxHeaderBytes { value += bytes[i..<stop]; kept += stop - i } else { truncated = true }
                i = next
                continue
            }
            var c = i
            while c < stop, bytes[c] > 0x20, bytes[c] < 0x7F, bytes[c] != 0x3A { c += 1 }
            var colon = c
            while colon < stop, bytes[colon] == 0x20 || bytes[colon] == 0x09 { colon += 1 }
            guard c > i, colon < stop, bytes[colon] == 0x3A else {
                // The line mail programs put before a message in a mailbox file.
                if out.isEmpty, name.isEmpty, bytes[i..<stop].starts(with: Array("From ".utf8)) || bytes[i..<stop].starts(with: Array(">From ".utf8)) { i = next; continue }
                // No blank line after the headers: the body starts here.
                flush()
                return (out, i)
            }
            flush()
            if out.count < Self.maxHeaders, kept < Self.maxHeaderBytes {
                name = string(i..<c)
                value = Array(bytes[(colon + 1)..<stop].prefix(Self.maxHeaderBytes))
                kept += stop - i
            } else { truncated = true }
            i = next
        }
        flush()
        return (out, range.upperBound)
    }

    private func part(_ h: [EmailMessage.Header], body: Range<Int>, depth: Int, defaultType: String) -> Part {
        func raw(_ n: String) -> String { h.first { $0.name.caseInsensitiveCompare(n) == .orderedSame }?.raw ?? "" }
        var p = Part(type: defaultType, body: body, depth: depth)
        let (type, params) = MailText.parameters(raw("Content-Type"))
        if type.contains("/") { p.type = type.lowercased() }
        p.params = params
        let (disposition, dparams) = MailText.parameters(raw("Content-Disposition"))
        p.disposition = disposition.lowercased()
        p.filename = MailText.clean(MailText.decodeWords(dparams["filename"] ?? params["name"] ?? ""))
        p.transfer = MailText.parameters(raw("Content-Transfer-Encoding")).value.lowercased()
        p.contentID = raw("Content-ID").trimmingCharacters(in: CharacterSet(charactersIn: "<> \t"))
        return p
    }

    // MARK: Structure

    private mutating func message(_ range: Range<Int>, depth: Int) -> EmailMessage {
        var m = EmailMessage()
        let (h, start) = headers(range, truncated: &m.truncated)
        m.headers = h
        guard !h.isEmpty else { return m }
        collect(part(h, body: start..<range.upperBound, depth: depth, defaultType: "text/plain"), into: &m)
        return m
    }

    private mutating func collect(_ p: Part, into m: inout EmailMessage) {
        parts += 1
        guard parts <= Self.maxParts, p.depth <= Self.maxDepth else { m.truncated = true; return }
        if p.type.hasPrefix("multipart/"), let boundary = p.params["boundary"], !boundary.isEmpty {
            let ranges = split(p.body, boundary: boundary)
            if !ranges.isEmpty {
                if p.type == "multipart/encrypted" { m.encrypted = true }
                let children = ranges.map { r -> Part in
                    let (h, start) = headers(r, truncated: &m.truncated)
                    // A part that starts with a blank line has no headers: all of it is its body.
                    let body = (h.isEmpty ? min(blankLineEnd(r), r.upperBound) : start)..<r.upperBound
                    return part(h, body: body, depth: p.depth + 1, defaultType: p.type == "multipart/digest" ? "message/rfc822" : "text/plain")
                }
                if p.type == "multipart/alternative" { alternatives(children, into: &m) } else { for c in children { collect(c, into: &m) } }
                return
            }
        }
        if p.type == "message/rfc822" || p.type == "message/global" {
            guard p.transfer == "base64" || p.transfer == "quoted-printable" else {
                m.nested.append(message(p.body, depth: p.depth + 1))
                return
            }
            // Encoded, which the standard doesn't allow but some programs do (hunt30-21). Under the same limits.
            let decoded = content(p, truncated: &m.truncated)
            var inner = EmailReader(bytes: decoded, fileEncoding: .utf8)
            inner.parts = parts
            inner.pictureRoom = pictureRoom
            let nested = inner.message(0..<decoded.count, depth: p.depth + 1)
            parts = inner.parts
            pictureRoom = inner.pictureRoom
            if nested.headers.isEmpty { attach(p, into: &m) } else { m.nested.append(nested) }
            return
        }
        // Encrypted, or signed so that the text is inside the signature.
        if p.type == "application/pkcs7-mime" || p.type == "application/x-pkcs7-mime" { m.encrypted = true }
        let shown = p.type == "text/plain" || p.type == "text/html" || p.type.hasPrefix("multipart/")
        // A name alone doesn't make a text an attachment: some programs name the message's own text (hunt30-17).
        guard shown, p.disposition != "attachment", p.filename.isEmpty || p.disposition == "inline" || p.disposition.isEmpty else { attach(p, into: &m); return }
        let html = p.type == "text/html"
        let text = decodedText(p, html: html, into: &m)
        if html { m.blocks.append(.init(html: [text])) }
        else if !text.allSatisfy(\.isWhitespace) {
            m.blocks.append(.init(plain: p.params["format"]?.lowercased() == "flowed" ? MailText.unflowed(text, delSp: p.params["delsp"]?.lowercased() == "yes") : text))
        }
    }

    private func blankLineEnd(_ r: Range<Int>) -> Int {
        let e = lineEnd(r.lowerBound, r.upperBound)
        return e == r.lowerBound || (e == r.lowerBound + 1 && bytes[r.lowerBound] == 0x0D) ? e + 1 : r.lowerBound
    }

    /// The same text in several forms: the first plain one and the last HTML one are kept, together.
    private mutating func alternatives(_ children: [Part], into m: inout EmailMessage) {
        var plain: String?, html: [String] = []
        for c in children {
            var sub = EmailMessage()
            collect(c, into: &sub)
            let h = sub.blocks.flatMap(\.html)
            if !h.isEmpty { html = h } else if plain == nil {
                let t = sub.blocks.compactMap(\.plain)
                if !t.isEmpty { plain = t.joined(separator: "\n\n") }
            }
            m.attachments += sub.attachments
            m.nested += sub.nested
            m.pictures.merge(sub.pictures) { a, _ in a }
            m.encrypted = m.encrypted || sub.encrypted
            m.truncated = m.truncated || sub.truncated
            for u in sub.unknownCharsets where !m.unknownCharsets.contains(u) { m.unknownCharsets.append(u) }
        }
        if plain != nil || !html.isEmpty { m.blocks.append(.init(plain: plain, html: html)) }
    }

    /// The parts between `boundary` lines. Without the closing line, the last part runs to the end.
    private func split(_ range: Range<Int>, boundary: String) -> [Range<Int>] {
        let mark = Array(("--" + boundary).utf8)
        var out: [Range<Int>] = [], start: Int?, i = range.lowerBound
        while i < range.upperBound {
            let e = lineEnd(i, range.upperBound)
            if bytes[i] == 0x2D, e - i >= mark.count, bytes[i..<(i + mark.count)].elementsEqual(mark) {
                var rest = bytes[(i + mark.count)..<e]
                while let l = rest.last, l == 0x20 || l == 0x09 || l == 0x0D { rest.removeLast() }
                let closes = rest.elementsEqual([0x2D, 0x2D])
                if rest.isEmpty || closes {
                    if let s = start {
                        // The line break before a boundary is the boundary's.
                        var end = i
                        if end > s { end -= 1 }
                        if end > s, bytes[end - 1] == 0x0D { end -= 1 }
                        out.append(s..<end)
                    }
                    start = closes ? nil : min(e + 1, range.upperBound)
                    if closes || out.count > Self.maxParts { return out }
                }
            }
            i = e + 1
        }
        if let s = start { out.append(s..<range.upperBound) }
        return out
    }

    // MARK: Content

    private mutating func attach(_ p: Part, into m: inout EmailMessage) {
        if !p.contentID.isEmpty, p.type.hasPrefix("image/"), p.transfer == "base64", p.body.count <= Self.maxPicture, p.body.count <= pictureRoom,
           m.pictures[p.contentID] == nil {
            let data = Data(MailText.base64(bytes[p.body]))
            if let format = Self.pictureFormat(data) {
                pictureRoom -= p.body.count
                m.pictures[p.contentID] = "data:image/\(format);base64," + data.base64EncodedString()
            }
        }
        m.attachments.append(.init(name: p.filename, type: p.type, size: size(p), contentID: p.contentID))
    }

    /// By the picture's own bytes. No SVG: it is a document of its own.
    static func pictureFormat(_ d: Data) -> String? {
        let h = [UInt8](d.prefix(12))
        guard h.count == 12 else { return nil }
        if h.starts(with: [0xFF, 0xD8, 0xFF]) { return "jpeg" }
        if h.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "png" }
        if h.starts(with: Array("GIF8".utf8)) { return "gif" }
        if h.starts(with: Array("RIFF".utf8)), h[8...].elementsEqual("WEBP".utf8) { return "webp" }
        if h[4...].elementsEqual("ftypheic".utf8) { return "heic" }
        return nil
    }

    private func size(_ p: Part) -> Int {
        guard p.transfer == "base64" else { return p.body.count }
        var n = 0
        bytes[p.body].withUnsafeBufferPointer { b in for c in b where c > 0x20 && c != 0x3D { n += 1 } }
        return n / 4 * 3 + max(0, n % 4 - 1)
    }

    /// A text part's own bytes, its transfer encoding undone.
    private func content(_ p: Part, truncated: inout Bool) -> [UInt8] {
        var r = p.body
        if r.count > Self.maxText { r = r.lowerBound..<(r.lowerBound + Self.maxText); truncated = true }
        switch p.transfer {
        case "base64": return MailText.base64(bytes[r])
        case "quoted-printable": return MailText.quotedPrintable(bytes[r])
        default:
            // The editor holds the text as UTF-8. If the file wasn't, its own bytes are had back first.
            guard fileEncoding.base != .utf8, !fileEncoding.isUTF16, bytes[r].contains(where: { $0 >= 0x80 }),
                  let d = string(r).data(using: fileEncoding.foundation) else { return Array(bytes[r]) }
            return [UInt8](d)
        }
    }

    private func decodedText(_ p: Part, html: Bool, into m: inout EmailMessage) -> String {
        let b = content(p, truncated: &m.truncated)
        var name = p.params["charset"]
        if name == nil, html { name = MailText.metaCharset(b) }
        let encoded = p.transfer == "base64" || p.transfer == "quoted-printable"
        // UTF-16 can't be in the file as it is: the editor has decoded it.
        if fileEncoding.isUTF16, !encoded { name = "utf-8" }
        let (text, unknown) = MailText.decode(b, charset: name)
        if let unknown, !m.unknownCharsets.contains(unknown) { m.unknownCharsets.append(unknown) }
        return text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }
}
