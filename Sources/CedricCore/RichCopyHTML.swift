import Foundation

/// The HTML behind Copy as Rich Text (Mac and iOS): built so that the system
/// HTML importer (`NSAttributedString(html:)` / `(data:options:)`), which
/// fetches remote resources while it imports, only ever sees markup this file
/// wrote. `HTMLScrub` is NOT what protects this path (scrub-callers-01: the
/// importer fetched 60-63 of 296 scrubbed probe inputs on macOS 15.7 and
/// iOS 27.2).
///
/// An allowlist rebuild, not a strip list: the Markdown renderer's HTML is
/// tokenized and re-emitted from a fixed tag set, with no attribute but
/// `a href`, `img src` and code's `font color` (from `codeColors`, never the
/// author's), and every text run re-escaped. Whatever the
/// tokenizer misreads can only turn markup into text or drop it; it cannot
/// put an attribute or tag of the author's into the output.
///
/// Raw HTML in the Markdown goes through the same filter as the renderer's
/// own HTML (the renderer has no AST, so raw HTML cannot be told from
/// generated HTML afterwards): tags outside the set are dropped and their text
/// kept; allowlisted tags are kept without attributes.
public enum RichCopyHTML {
    /// Markdown to the page for rich-text copy. Relative image paths resolve
    /// against `vault.documentFolder` and stay inside `vault.root`.
    public static func make(markdown: String, vault: WikiVault?) -> String {
        let html = Markdown.render(markdown, options: .export(vault: vault))
        return sanitize(html, documentFolder: vault?.documentFolder, root: vault?.root)
    }

    /// How many bytes of pictures the pasteboard's HTML may hold.
    public static let pasteboardImageLimit = 10 << 20

    /// `make`'s page for the system importer, and the one for the pasteboard:
    /// a note's own pictures are in that one, as `data:` URLs. A path to a file
    /// means nothing to the app it is pasted into. A picture from elsewhere,
    /// missing or past `imageLimit` leaves its alt text.
    public static func pages(markdown: String, vault: WikiVault?, imageLimit: Int = pasteboardImageLimit) -> (importer: String, pasteboard: String) {
        let html = Markdown.render(markdown, options: .export(vault: vault))
        let page = sanitize(html, documentFolder: vault?.documentFolder, root: vault?.root)
        guard page.contains("<img src=\"file:") else { return (page, page) }
        return (page, sanitize(html, documentFolder: vault?.documentFolder, root: vault?.root, imageBudget: imageLimit))
    }

    /// The allowlist rebuild of `html`, as a whole page. With `imageBudget`,
    /// local pictures are put in it (`pages`).
    public static func sanitize(_ html: String, documentFolder: URL? = nil, root: URL? = nil) -> String {
        sanitize(html, documentFolder: documentFolder, root: root, imageBudget: nil)
    }

    private static func sanitize(_ html: String, documentFolder: URL?, root: URL?, imageBudget: Int?) -> String {
        var f = Filter(documentFolder: documentFolder, root: root)
        f.imageBudget = imageBudget
        f.run(Array(html.utf8))
        return "<!DOCTYPE html><html><head><meta charset=\"utf-8\"></head><body>"
            + String(decoding: f.out, as: UTF8.self) + "</body></html>"
    }

    static let allowed: Set<String> = ["p", "br", "h1", "h2", "h3", "h4", "h5", "h6", "em", "strong", "b", "i", "u", "s",
                                       "code", "pre", "blockquote", "ul", "ol", "li", "table", "thead", "tbody", "tr", "th",
                                       "td", "a", "hr", "img"]
    /// Dropped with everything inside them.
    static let dropWithContents: Set<String> = ["script", "style", "template", "noscript", "title", "head"]

    /// The renderer's class for a piece of code to its color, `#rrggbb`: the light theme's, as in an exported page.
    static let codeColors: [String: String] = Dictionary(uniqueKeysWithValues: TokenKind.allCases.filter { $0 != .plain }.map {
        ("tk-\($0)", String(format: "#%06x", EditorPalettes.light.color(for: $0)))
    })

    // MARK: URLs

    /// `http`, `https` and `mailto` only (a link is not fetched, but a
    /// `javascript:` or `file:` link has no place in pasted text).
    static func safeHref(_ raw: String) -> String? {
        let s = raw.trimmingCharacters(in: asciiSpace)
        guard !s.isEmpty, s.unicodeScalars.allSatisfy({ $0.value > 0x20 && $0.value != 0x7f }) else { return nil }
        let l = s.lowercased()
        guard l.hasPrefix("http://") || l.hasPrefix("https://") || l.hasPrefix("mailto:") else { return nil }
        return s
    }

    static let asciiSpace = CharacterSet(charactersIn: " \t\n\r\u{0C}")
    nonisolated(unsafe) static let dataImage = try! NSRegularExpression(
        pattern: #"^data:image/(png|jpe?g|gif|webp|bmp|tiff?);base64,[A-Za-z0-9+/=]*$"#, options: [.caseInsensitive])

    /// The local-file rule (HK-47 2026-12-14). A path is local only if, with
    /// symlinks resolved, it is absolute, has no `..`, and lies under one of
    /// the standard local roots and not under an automount or network mount.
    /// `/Volumes` (also where SMB shares and external disks mount), `/net`,
    /// `/Network`, `/System/Volumes` (the data volume's `/home` and `/net`
    /// automount points) and `/private/var/automount` are refused whatever else
    /// matches. Anything outside the roots is refused too: fail closed.
    static let localRoots = ["/Users/", "/private/var/", "/private/tmp/", "/Applications/", "/Library/", "/opt/", "/usr/"]
    static let networkRoots = ["/Volumes/", "/net/", "/Network/", "/System/Volumes/", "/private/var/automount/",
                               "/private/net/", "/private/Network/", "/home/"]

    /// `path` with every symlink of its longest existing prefix resolved (realpath(3): unlike
    /// `URL.resolvingSymlinksInPath` it keeps `/private/var`, so the roots below match), the rest
    /// appended as given (`..` already refused or standardized by the caller).
    static func realPath(_ path: String) -> String {
        var head = path
        var tail: [Substring] = []
        while true {
            if let c = realpath(head.isEmpty ? "/" : head, nil) {
                defer { free(c) }
                let base = String(cString: c)
                return tail.isEmpty ? base : (base == "/" ? "" : base) + "/" + tail.reversed().joined(separator: "/")
            }
            guard let slash = head.lastIndex(of: "/"), head != "/" else { return path }
            tail.append(head[head.index(after: slash)...])
            head = String(head[..<slash])
        }
    }

    static func isLocalPath(_ path: String) -> Bool {
        guard path.hasPrefix("/"), !path.hasPrefix("//"),
              path.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7f && $0 != "\\" }),
              !path.split(separator: "/", omittingEmptySubsequences: false).contains(where: { $0 == ".." }) else { return false }
        let resolved = realPath(path)
        let p = resolved.hasSuffix("/") ? resolved : resolved + "/"
        let given = path.hasSuffix("/") ? path : path + "/"
        // The path as written and as resolved: a mount refused either way.
        if networkRoots.contains(where: { p.hasPrefix($0) || given.hasPrefix($0) }) { return false }
        return localRoots.contains(where: { p.hasPrefix($0) })
    }

    // MARK: Tokenizer

    struct Filter {
        let documentFolder: URL?
        let root: URL?
        var out: [UInt8] = []
        /// Bytes of local pictures still allowed in the page; nil: they stay `file:` URLs.
        var imageBudget: Int?
        /// Inside a `<pre>`; and its spans still open: whether each was given a color.
        private var inPre = false
        private var spans: [Bool] = []

        /// The renderer's own spans in a code block become its colors; any other span is dropped.
        private mutating func span(_ kind: String?) {
            guard inPre else { return }
            let color = kind.flatMap { RichCopyHTML.codeColors[$0] }
            if let color { emit("<font color=\"\(color)\">") }
            spans.append(color != nil)
        }

        private mutating func endSpan() { if spans.popLast() == true { emit("</font>") } }

        /// A block of code begins or ends: a color never reaches past it.
        private mutating func pre(_ opens: Bool) {
            while !spans.isEmpty { endSpan() }
            inPre = opens
        }

        /// `src` for the page: with a budget, a local picture's own bytes, or nil.
        mutating func pageSource(_ src: String) -> String? {
            guard let left = imageBudget, src.hasPrefix("file:") else { return src }
            guard let url = URL(string: src), let root,
                  let below = FolderTree.relativePath(of: url, in: URL(fileURLWithPath: RichCopyHTML.realPath(root.standardizedFileURL.path))),
                  !FolderTree.components(below).contains(where: { $0.utf8.first == 0x2e }),
                  let mime = PreviewScheme.mimeType(forExtension: url.pathExtension),
                  let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), info.isRegularFile == true,
                  let size = info.fileSize, size > 0, size <= left,
                  let data = try? Data(contentsOf: url), data.count <= left else { return nil }
            let embedded = "data:\(mime);base64,\(data.base64EncodedString())"
            guard imageSource(embedded) != nil else { return nil }
            imageBudget = left - data.count
            return embedded
        }

        init(documentFolder: URL?, root: URL?) { self.documentFolder = documentFolder; self.root = root }

        /// `img src`: a raster `data:` URL, a `file:` URL with an empty host or
        /// `localhost` and a local path, or a relative path that resolves, inside
        /// `root`, to a local path. Anything else (http, a named file host, `//host`,
        /// `\\host`, any other scheme) is nil. Returns the URL to emit.
        func imageSource(_ raw: String) -> String? {
            let s = raw.trimmingCharacters(in: RichCopyHTML.asciiSpace)
            guard s.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7f }) else { return nil }
            let l = s.lowercased()
            if l.hasPrefix("data:") {
                let range = NSRange(s.startIndex..., in: s)
                return RichCopyHTML.dataImage.firstMatch(in: s, range: range) != nil ? s : nil
            }
            var path: String
            if l.hasPrefix("file:") {
                var rest = String(s.dropFirst(5))
                if rest.hasPrefix("///") { rest = String(rest.dropFirst(2)) }
                else if rest.lowercased().hasPrefix("//localhost/") { rest = String(rest.dropFirst(11)) }
                else { return nil }
                guard !rest.contains("?"), !rest.contains("#"), let decoded = rest.removingPercentEncoding else { return nil }
                path = decoded
                guard RichCopyHTML.isLocalPath(path) else { return nil }
            } else {
                // A relative path: no scheme, no network-path reference, no query.
                if let colon = s.firstIndex(of: ":"), !s[..<colon].contains("/") { return nil }
                guard !s.isEmpty, !s.hasPrefix("/"), !s.hasPrefix("\\"), !s.contains("\\"), !s.contains("?"), !s.contains("#"),
                      let decoded = s.removingPercentEncoding, let base = documentFolder, let root else { return nil }
                let resolvedPath = RichCopyHTML.realPath(URL(fileURLWithPath: base.path, isDirectory: true).appendingPathComponent(decoded).standardizedFileURL.path)
                let rootPath = RichCopyHTML.realPath(root.standardizedFileURL.path)
                let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
                guard resolvedPath.hasPrefix(prefix) else { return nil }
                path = resolvedPath
                guard RichCopyHTML.isLocalPath(path) else { return nil }
            }
            return URL(fileURLWithPath: path).absoluteString
        }

        static func isSpace(_ c: UInt8) -> Bool { c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D || c == 0x0C }
        static func isAlpha(_ c: UInt8) -> Bool { (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) }
        static func isAlnum(_ c: UInt8) -> Bool { isAlpha(c) || (c >= 0x30 && c <= 0x39) }
        static func lower(_ c: UInt8) -> UInt8 { (c >= 0x41 && c <= 0x5A) ? c + 32 : c }

        mutating func emit(_ s: String) { out.append(contentsOf: Array(s.utf8)) }

        /// Text: `<` and `>` escaped, a well-formed character reference kept (it
        /// is text), any other `&` escaped, NUL and other C0 controls dropped.
        mutating func text(_ b: ArraySlice<UInt8>) {
            var i = b.startIndex
            while i < b.endIndex {
                let c = b[i]
                switch c {
                case 0x3C: out.append(contentsOf: Array("&lt;".utf8))
                case 0x3E: out.append(contentsOf: Array("&gt;".utf8))
                case 0x26:
                    if let end = Self.reference(b, i) { out.append(contentsOf: b[i...end]); i = end } else { out.append(contentsOf: Array("&amp;".utf8)) }
                case 0x00...0x08, 0x0B, 0x0E...0x1F, 0x7F: break
                default: out.append(c)
                }
                i += 1
            }
        }

        /// The index of the `;` ending a character reference at `i`, or nil.
        static func reference(_ b: ArraySlice<UInt8>, _ i: Int) -> Int? {
            var j = i + 1
            guard j < b.endIndex else { return nil }
            var n = 0
            if b[j] == 0x23 {
                j += 1
                var hex = false
                if j < b.endIndex, b[j] == 0x78 || b[j] == 0x58 { hex = true; j += 1 }
                while j + 1 < b.endIndex, b[j] == 0x30, isAlnum(b[j + 1]) { j += 1 }   // leading zeros
                while j < b.endIndex, n < 8, hex ? (isAlnum(b[j]) && (b[j] <= 0x39 || lower(b[j]) <= 0x66)) : (b[j] >= 0x30 && b[j] <= 0x39) { j += 1; n += 1 }
            } else {
                while j < b.endIndex, n < 32, isAlnum(b[j]) { j += 1; n += 1 }
            }
            return n > 0 && j < b.endIndex && b[j] == 0x3B ? j : nil
        }

        mutating func run(_ b: [UInt8]) {
            let n = b.count
            var i = 0
            var textStart = 0
            func flush(_ upTo: Int, _ f: inout Filter) { if upTo > textStart { f.text(b[textStart..<upTo]) } }
            while i < n {
                guard b[i] == 0x3C else { i += 1; continue }
                let next: UInt8 = i + 1 < n ? b[i + 1] : 0
                if next == 0x21 || next == 0x3F {                 // <! <?
                    flush(i, &self)
                    i = Self.skipMarkup(b, i)
                    textStart = i
                    continue
                }
                let closing = next == 0x2F
                let nameAt = closing ? i + 2 : i + 1
                guard nameAt < n, Self.isAlpha(b[nameAt]) else { i += 1; continue }   // a stray "<" stays text
                flush(i, &self)
                var j = nameAt
                while j < n, !Self.isSpace(b[j]), b[j] != 0x2F, b[j] != 0x3E { j += 1 }
                var name = String(decoding: b[nameAt..<j].map(Self.lower), as: UTF8.self)
                // The renderer's `del` (and the old `strike`) are the list's `s`, `ins` its `u`.
                if let alias = Self.aliases[name] { name = alias }
                guard let (attrs, end) = Self.attributes(b, j) else { i = n; textStart = n; break }   // unterminated tag: dropped to the end
                i = end
                textStart = i
                if name == "span" {
                    if closing { endSpan() } else { span(attrs["class"]) }
                    continue
                }
                if name == "pre" { pre(!closing) }
                if closing {
                    if Self.allowedEnd(name) { emit("</\(name)>") }
                    continue
                }
                if RichCopyHTML.dropWithContents.contains(name) {
                    i = Self.skipElement(b, from: i, name: name).end
                    textStart = i
                    continue
                }
                if name == "textarea" {                              // its markup is its text
                    let inner = Self.skipElement(b, from: i, name: name)
                    text(b[i..<inner.contents])
                    i = inner.end
                    textStart = i
                    continue
                }
                if name == "input", attrs["type"]?.lowercased() == "checkbox" {
                    emit(attrs["checked"] != nil ? "\u{2611} " : "\u{2610} ")        // a task list's box, as a character
                    continue
                }
                guard RichCopyHTML.allowed.contains(name) else { continue }
                switch name {
                case "a":
                    if let href = attrs["href"].flatMap(RichCopyHTML.safeHref) { emit("<a href=\"\(Markdown.escape(href))\">") } else { emit("<a>") }
                case "img":
                    if let local = attrs["src"].flatMap(imageSource), let src = pageSource(local) {
                        emit("<img src=\"\(Markdown.escape(src))\">")
                    } else if let alt = attrs["alt"], !alt.isEmpty {
                        // The picture is gone; its words stay. Already decoded: an `&` in them is just that.
                        text(ArraySlice(Array(alt.replacingOccurrences(of: "&", with: "&amp;").utf8)))
                    }
                case "br", "hr": emit("<\(name)>")
                default: emit("<\(name)>")
                }
            }
            flush(n, &self)
            pre(false)
        }

        static let aliases = ["del": "s", "strike": "s", "ins": "u"]

        static func allowedEnd(_ name: String) -> Bool { RichCopyHTML.allowed.contains(name) && name != "br" && name != "hr" && name != "img" }

        /// After `<!` or `<?` at `i`: a comment ends at `-->`, anything else at `>`.
        static func skipMarkup(_ b: [UInt8], _ i: Int) -> Int {
            let n = b.count
            if i + 3 < n, b[i + 1] == 0x21, b[i + 2] == 0x2D, b[i + 3] == 0x2D {
                var j = i + 4
                if j < n, b[j] == 0x3E { return j + 1 }                               // <!-->
                if j + 1 < n, b[j] == 0x2D, b[j + 1] == 0x3E { return j + 2 }         // <!--->
                while j + 2 < n {
                    if b[j] == 0x2D, b[j + 1] == 0x2D, b[j + 2] == 0x3E { return j + 3 }
                    if b[j] == 0x2D, b[j + 1] == 0x2D, b[j + 2] == 0x21, j + 3 < n, b[j + 3] == 0x3E { return j + 4 }   // --!>
                    j += 1
                }
                return n
            }
            var j = i + 2
            while j < n, b[j] != 0x3E { j += 1 }
            return min(j + 1, n)
        }

        /// An element whose contents aren't read as markup: where they end, and just past the
        /// `>` of the next `</name`, or the end of the input. A template's contents are
        /// markup all the same: templates and comments inside it are passed over.
        static func skipElement(_ b: [UInt8], from: Int, name: String) -> (contents: Int, end: Int) {
            let n = b.count
            let want = Array(name.utf8)
            let nests = name == "template"
            var depth = 1
            /// Just past `name` at `at`, if a tag's name there is exactly that.
            func named(_ at: Int) -> Int? {
                let after = at + want.count
                guard after <= n, zip(want, b[at..<after]).allSatisfy({ $0 == lower($1) }) else { return nil }
                return after >= n || isSpace(b[after]) || b[after] == 0x2F || b[after] == 0x3E ? after : nil
            }
            var j = from
            while j + 1 < n {
                guard b[j] == 0x3C else { j += 1; continue }
                if b[j + 1] == 0x2F, let after = named(j + 2) {
                    depth -= 1
                    if depth == 0 {
                        var k = after
                        while k < n, b[k] != 0x3E { k += 1 }
                        return (j, min(k + 1, n))
                    }
                } else if nests, b[j + 1] == 0x21 {
                    j = skipMarkup(b, j)
                    continue
                } else if nests, named(j + 1) != nil {
                    depth += 1
                }
                j += 1
            }
            return (n, n)
        }

        /// The attributes of a tag from just after its name, read as HTML's
        /// tokenizer does (quotes, `/`, duplicates: the first wins), and the
        /// index after its `>`. Values have character references decoded.
        /// nil if the input ends inside the tag.
        static func attributes(_ b: [UInt8], _ from: Int) -> ([String: String], Int)? {
            let n = b.count
            var i = from
            var attrs: [String: String] = [:]
            while true {
                while i < n, isSpace(b[i]) || b[i] == 0x2F { i += 1 }
                guard i < n else { return nil }
                if b[i] == 0x3E { return (attrs, i + 1) }
                let nameStart = i
                i += 1                                                   // a first "=" belongs to the name
                while i < n, !isSpace(b[i]), b[i] != 0x2F, b[i] != 0x3E, b[i] != 0x3D { i += 1 }
                let name = String(decoding: b[nameStart..<i].map(lower), as: UTF8.self)
                while i < n, isSpace(b[i]) { i += 1 }
                var value = ""
                if i < n, b[i] == 0x3D {
                    i += 1
                    while i < n, isSpace(b[i]) { i += 1 }
                    guard i < n else { return nil }
                    if b[i] == 0x22 || b[i] == 0x27 {
                        let q = b[i]
                        let s = i + 1
                        i = s
                        while i < n, b[i] != q { i += 1 }
                        guard i < n else { return nil }
                        value = decode(b[s..<i])
                        i += 1
                    } else {
                        let s = i
                        while i < n, !isSpace(b[i]), b[i] != 0x3E { i += 1 }
                        value = decode(b[s..<i])
                    }
                }
                if attrs[name] == nil { attrs[name] = value }
            }
        }

        /// A letter, digit or `=` right after a named reference.
        static func continuesAttributeReference(_ rest: Substring) -> Bool {
            guard let c = rest.utf8.first else { return false }
            return c == 0x3D || isAlnum(c)
        }

        /// A value's character references, for what the tokenizer would see:
        /// numeric ones and the few named ones that matter in a URL. The
        /// result is validated and re-escaped as it stands, so a reference
        /// read differently by a browser cannot change what is emitted.
        static func decode(_ b: ArraySlice<UInt8>) -> String {
            let s = String(decoding: b, as: UTF8.self)
            guard s.contains("&") else { return s }
            var out = ""
            var rest = Substring(s)
            while let amp = rest.firstIndex(of: "&") {
                out += rest[..<amp]
                rest = rest[amp...]
                if let m = rest.prefixMatch(of: #/&#([xX]0*[0-9a-fA-F]{1,8}|0*[0-9]{1,8});?/#) {
                    let t = m.1
                    let v = t.hasPrefix("x") || t.hasPrefix("X") ? UInt32(t.dropFirst(), radix: 16) : UInt32(t)
                    if let v, let u = Unicode.Scalar(v), v != 0 { out.unicodeScalars.append(u) }
                    rest = rest[m.range.upperBound...]
                } else if let m = rest.prefixMatch(of: #/&(amp|lt|gt|quot|apos|colon|tab|newline|nbsp|sol|bsol|lpar|rpar|period|comma|semi|equals|num|percnt|quest|excl);?/#),
                          // As HTML's tokenizer reads an attribute value: a named
                          // reference without its `;` stays text when a letter,
                          // digit or `=` follows (`?q=1&tab=2`, richcopy-href-01).
                          m.0.hasSuffix(";") || !Self.continuesAttributeReference(rest[m.range.upperBound...]) {
                    let table: [String: String] = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "colon": ":", "tab": "\t",
                                                   "newline": "\n", "nbsp": "\u{A0}", "sol": "/", "bsol": "\\", "lpar": "(", "rpar": ")",
                                                   "period": ".", "comma": ",", "semi": ";", "equals": "=", "num": "#", "percnt": "%",
                                                   "quest": "?", "excl": "!"]
                    out += table[String(m.1)] ?? ""
                    rest = rest[m.range.upperBound...]
                } else {
                    out += "&"
                    rest = rest.dropFirst()
                }
            }
            return out + rest
        }
    }
}
