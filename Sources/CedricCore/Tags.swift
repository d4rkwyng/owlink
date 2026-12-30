import Foundation

/// Obsidian-style tags in notes (0.6): inline `#tag` and `#nested/tag`,
/// and front matter `tags:` (a YAML list or an inline value). Pure and
/// Foundation only: the line parser, a note's tags with their lines (for
/// the Tags pane, read by `BacklinkScan` in the same pass as the links),
/// and the folder's tag tree with counts.
///
/// Inline rules, one line at a time: a `#` starts a tag only at the start
/// of the line or after white space (so a URL's or a link's `#anchor`,
/// `a#b` and `&#123;` are not tags; `# Heading` and `## Heading` are
/// headings, not tags); `\#` is text; code spans are skipped (fenced code
/// is skipped by `refs`). The name runs over letters, marks, digits,
/// emoji, `_`, `-` and `/`; it needs one character that is not a digit
/// (`#123` and `#2024/11` are not tags). `/` nests (`#a/b`); empty parts
/// are dropped (`#a//b/` is `a/b`). Names compare ignoring case.
public enum Tags {
    /// The longest tag name looked at (UTF-16 units).
    public static let maxLength = 256

    static let hash: UInt16 = 35, slash: UInt16 = 47, bs: UInt16 = 92, tick: UInt16 = 96

    /// A tag in one line: its name (as written, normalized) and the range of `#name` in the line.
    public struct Found: Equatable, Sendable {
        public var name: String
        public var range: NSRange
    }

    @inline(__always)
    static func isSpace(_ c: UInt16) -> Bool { c == 32 || c == 9 || c == 0xA0 || c == 0x3000 || (c >= 0x2000 && c <= 0x200A) }

    /// Whether `s` can be in a tag name.
    static func isTagScalar(_ s: Unicode.Scalar) -> Bool {
        switch s.value {
        case 0x5F, 0x2D, 0x2F: return true // _ - /
        case 0x200D, 0xFE0F: return true // emoji joiner, emoji presentation
        default: break
        }
        if s.value < 0x80 {
            return (s.value >= 0x30 && s.value <= 0x39) || (s.value | 0x20 >= 0x61 && s.value | 0x20 <= 0x7A)
        }
        let p = s.properties
        switch p.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .nonspacingMark, .spacingMark, .enclosingMark, .decimalNumber, .letterNumber, .otherNumber:
            return true
        case .otherSymbol, .modifierSymbol:
            // Emoji, and their skin tones.
            return p.isEmoji
        default:
            return false
        }
    }

    /// The tag name starting at `start` (just past the `#`): where it ends.
    @inline(__always)
    static func nameEnd(_ b: UnsafeBufferPointer<UInt16>, from start: Int) -> Int {
        let n = b.count
        var j = start
        while j < n, j - start < maxLength {
            let c = b[j]
            if c < 0x80 {
                guard isTagScalar(Unicode.Scalar(UInt8(c))) else { break }
                j += 1
                continue
            }
            if UTF16.isLeadSurrogate(c) {
                guard j + 1 < n, UTF16.isTrailSurrogate(b[j + 1]) else { break }
                let v = 0x10000 + ((UInt32(c) - 0xD800) << 10) + (UInt32(b[j + 1]) - 0xDC00)
                guard let s = Unicode.Scalar(v), isTagScalar(s) else { break }
                j += 2
                continue
            }
            guard let s = Unicode.Scalar(c), isTagScalar(s) else { break }
            j += 1
        }
        return j
    }

    /// `raw` as a tag name: empty parts dropped; nil when nothing is left
    /// or it is only digits (and slashes), in any script.
    public static func normalize<S: StringProtocol>(_ raw: S) -> String? {
        let parts = raw.split(separator: "/", omittingEmptySubsequences: true)
        guard !parts.isEmpty else { return nil }
        let name = parts.joined(separator: "/")
        guard name.unicodeScalars.contains(where: { $0 != "/" && !isDigit($0) }) else { return nil }
        return name
    }

    /// A digit by its Unicode numeric type (`٣`, `३`, `²`), not a letter
    /// with a numeric value (`一`, `Ⅻ`).
    static func isDigit(_ s: Unicode.Scalar) -> Bool {
        if s.value < 0x80 { return s.value >= 0x30 && s.value <= 0x39 }
        let t = s.properties.numericType
        return t == .decimal || t == .digit
    }

    /// The inline tags in one line (no line break), outside code spans.
    public static func tags(inLine b: UnsafeBufferPointer<UInt16>) -> [Found] {
        var out: [Found] = []
        forEachTag(inLine: b) { out.append($0); return true }
        return out
    }

    /// The tags `tags(inLine:)` finds, handed to `body` one at a time as
    /// they are parsed; `body` returns false to stop. `cancelled` is asked
    /// every `WikiLinks.cancelInterval` units. False when stopped either way.
    @discardableResult
    public static func forEachTag(inLine b: UnsafeBufferPointer<UInt16>, cancelled: () -> Bool = { false },
                                  _ body: (Found) -> Bool) -> Bool {
        let counter = ParseCounter.current
        let n = b.count
        var i = 0
        var check = WikiLinks.cancelInterval
        while i < n {
            if i >= check {
                if cancelled() { return false }
                check = i + WikiLinks.cancelInterval
            }
            let c = b[i]
            if c == bs { i += 2; continue }
            if c == tick {
                let (runEnd, span) = WikiLinks.codeSpanEnd(b, at: i)
                i = span ?? runEnd
                continue
            }
            if c == hash, i == 0 || isSpace(b[i - 1]) {
                let e = nameEnd(b, from: i + 1)
                if e > i + 1 {
                    let raw = String(decoding: UnsafeBufferPointer(rebasing: b[(i + 1)..<e]), as: UTF16.self)
                    if let name = normalize(raw) {
                        counter?.produced += 1
                        guard body(Found(name: name, range: NSRange(location: i, length: e - i))) else { return false }
                    }
                }
                i = max(e, i + 1)
                continue
            }
            i += 1
        }
        return true
    }

    public static func tags(inLine s: String) -> [Found] {
        let u = Array(s.utf16)
        return u.withUnsafeBufferPointer { tags(inLine: $0) }
    }

    /// A tag found in a note, for the Tags pane.
    public struct Ref: Equatable, Sendable {
        public var name: String
        /// 0-based line.
        public var line: Int
        /// The line, trimmed and shortened (as Backlinks' snippets).
        public var snippet: String

        public init(name: String, line: Int, snippet: String) {
            self.name = name
            self.line = line
            self.snippet = snippet
        }
    }

    /// The tags in `text`: front matter `tags:` first, then inline tags
    /// outside fenced code, each tag once (its first place; names compare
    /// ignoring case), in order.
    public static func refs(in text: String) -> [Ref] {
        var out: [Ref] = []
        forEachRef(in: text) { out.append($0); return true }
        return out
    }

    /// The tags `refs(in:)` finds, handed to `body` one at a time as each
    /// line is parsed; `body` returns false to stop. `cancelled` is asked
    /// before each line. False when stopped either way.
    @discardableResult
    public static func forEachRef(in text: String, cancelled: () -> Bool = { false }, _ body: (Ref) -> Bool) -> Bool {
        // `enumerateLines` takes an escaping closure; these don't outlive this call.
        withoutActuallyEscaping(cancelled) { cancelled in
            withoutActuallyEscaping(body) { body in eachRef(in: text, cancelled: cancelled, body) }
        }
    }

    private static func eachRef(in text: String, cancelled: @escaping () -> Bool, _ body: @escaping (Ref) -> Bool) -> Bool {
        var seen = Set<String>()
        var finished = true
        var line = 0
        // The current line's snippet, made once and only for a tag kept.
        var snippetLine = -1
        var snippet = ""
        func add(_ name: String, _ l: String) -> Bool {
            guard seen.insert(name.lowercased()).inserted else { return true }
            if snippetLine != line { snippet = WikiLinks.snippet(l); snippetLine = line }
            if !body(Ref(name: name, line: line, snippet: snippet)) { finished = false; return false }
            return true
        }
        var fence: (UInt16, Int)?
        // Front matter: from a first line `---` to the next `---` or `...`.
        var front: FrontMatter? = nil
        text.enumerateLines { l, stop in
            defer { line += 1; if !finished { stop = true } }
            if cancelled() { finished = false; return }
            // A leading U+FEFF on line 0 is a UTF-8 BOM. Drop it for the
            // front-matter test, the inline scan, and the snippet.
            var l = l
            while line == 0, l.hasPrefix("\u{FEFF}") { l.removeFirst() }   // a file can start with two (grok17-01)
            if line == 0 {
                if l.trimmingCharacters(in: .whitespaces) == "---" { front = FrontMatter(); return }
            }
            if front != nil {
                let t = l.trimmingCharacters(in: .whitespaces)
                if t == "---" || t == "..." { front = nil; return }
                if !front!.feed(l, cancelled: cancelled, { add($0, l) }) { finished = false }
                return
            }
            let u = Array(l.utf16)
            if WikiLinks.fenceLine(u, fence: &fence) { return }
            guard u.count >= 2, u.contains(hash) else { return }
            let done = u.withUnsafeBufferPointer { b in forEachTag(inLine: b, cancelled: cancelled) { add($0.name, l) } }
            if !done { finished = false }
        }
        return finished
    }

    /// Reads front matter one line at a time, for its `tags:` (or `tag:`).
    struct FrontMatter {
        /// In a `tags:` with nothing after it: the list items that follow.
        var inList = false

        /// The tags `l` holds, handed to `emit` one at a time (it returns
        /// false to stop). False when stopped, or when `cancelled` said so
        /// (asked every `WikiLinks.cancelInterval` characters).
        mutating func feed(_ l: String, cancelled: () -> Bool = { false }, _ emit: (String) -> Bool) -> Bool {
            let counter = ParseCounter.current
            func out(_ name: String?) -> Bool {
                guard let name else { return true }
                counter?.produced += 1
                return emit(name)
            }
            let first = l.first
            if inList {
                let t = l.trimmingCharacters(in: .whitespaces)
                if t.hasPrefix("- ") || t == "-" {
                    return out(Tags.item(Tags.uncommented(t.dropFirst())))
                }
                // Blank lines and comments keep the list; another key ends it.
                if t.isEmpty || t.hasPrefix("#") { return true }
                if first == " " || first == "\t" { return true }
                inList = false
            }
            guard let colon = l.firstIndex(of: ":"), first != " ", first != "\t" else { return true }
            let key = l[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            guard key == "tags" || key == "tag" else { return true }
            var value = l[l.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            // A flow list (its items may be written `#tag`), up to its `]`.
            if value.hasPrefix("[") {
                var inner = value.dropFirst()
                if let close = inner.firstIndex(of: "]") { inner = inner[..<close] }
                return Tags.eachPiece(inner, cancelled: cancelled, separator: { $0 == "," }) { out(Tags.item($0)) }
            }
            // A YAML comment after the value.
            value = Tags.uncommented(Substring(value)).trimmingCharacters(in: .whitespaces)
            if value.hasPrefix("#") { value = "" }
            if value.isEmpty { inList = true; return true }
            // Inline: separated by commas or spaces.
            return Tags.eachPiece(Substring(value), cancelled: cancelled, separator: { $0 == "," || $0 == " " || $0 == "\t" }) {
                out(Tags.item($0))
            }
        }
    }

    /// `s` split as `split(whereSeparator:)` splits it (empty pieces
    /// left out), each piece handed to `body` as it is found (it returns
    /// false to stop), `cancelled` asked every `WikiLinks.cancelInterval`
    /// characters. False when stopped either way.
    static func eachPiece(_ s: Substring, cancelled: () -> Bool, separator: (Character) -> Bool,
                          _ body: (Substring) -> Bool) -> Bool {
        var start = s.startIndex
        var i = start
        var count = 0
        while i < s.endIndex {
            count += 1
            if count >= WikiLinks.cancelInterval {
                count = 0
                if cancelled() { return false }
            }
            if separator(s[i]) {
                if start < i, !body(s[start..<i]) { return false }
                start = s.index(after: i)
            }
            i = s.index(after: i)
        }
        return start < s.endIndex ? body(s[start...]) : true
    }

    /// `s` up to a YAML comment: a `#` after white space, past the start of
    /// the value and outside a quoted value (`- a # note` is `a`; `"a # b"`
    /// keeps its `#`). A leading `#` stays (`- #tag` is read as `tag`).
    static func uncommented(_ s: Substring) -> Substring {
        var i = s.startIndex
        while i < s.endIndex, s[i] == " " || s[i] == "\t" { i = s.index(after: i) }
        guard i < s.endIndex else { return s }
        // A quoted value: comments start only after its closing quote.
        if s[i] == "\"" || s[i] == "'" {
            let q = s[i]
            var j = s.index(after: i)
            while j < s.endIndex, s[j] != q {
                if q == "\"", s[j] == "\\" { j = s.index(after: j); if j == s.endIndex { break } }
                j = s.index(after: j)
            }
            i = j < s.endIndex ? s.index(after: j) : j
        } else {
            i = s.index(after: i)
        }
        var prevSpace = false
        while i < s.endIndex {
            let c = s[i]
            if c == "#", prevSpace { return s[..<i] }
            prevSpace = c == " " || c == "\t"
            i = s.index(after: i)
        }
        return s
    }

    /// One front-matter value as a tag: quotes and a leading `#` taken off.
    static func item<S: StringProtocol>(_ raw: S) -> String? {
        var t = raw.trimmingCharacters(in: .whitespaces)
        if t.count >= 2, let f = t.first, let l = t.last, (f == "\"" && l == "\"") || (f == "'" && l == "'") {
            t = String(t.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        }
        if t.hasPrefix("#") { t.removeFirst() }
        guard !t.isEmpty, t.utf16.count <= maxLength, t.unicodeScalars.allSatisfy(isTagScalar) else { return nil }
        return normalize(t)
    }
}

/// The folder's tags as a tree, with the notes that have each: made from
/// each note's `Tags.Ref`s (`BacklinkScan`'s cache), off the main thread.
///
/// A tag's count is the notes that have it or a tag nested under it
/// (`#a/b` counts for `a` too). Siblings go by count, most first, then by
/// name. A name is shown as first written (by note path, then line);
/// names compare ignoring case.
public struct TagTree: Sendable {
    public struct Node: Equatable, Sendable {
        /// The last part of the name (`b` for `a/b`).
        public var name: String
        /// The whole name (`a/b`).
        public var path: String
        public var count: Int
        public var children: [Node]
    }

    /// A note with a tag: where it is first in that note.
    public struct Hit: Equatable, Sendable {
        /// The note (relative path).
        public var source: String
        public var tag: String
        public var line: Int
        public var snippet: String
    }

    public let roots: [Node]
    /// Distinct tags (nested ones and the tags above them each count).
    public let tagCount: Int
    /// Lowercased tag path → its notes (its own and those under it), by path.
    let hits: [String: [Hit]]

    /// The tree was cut at `maxEntries`: some tags (or the notes under
    /// one) are left out.
    public let truncated: Bool

    /// `cancelled` is asked every 256 tags while they are expanded, every
    /// 256 tags while the parent map is made, every 256 comparisons while
    /// notes and siblings are sorted, and before each node is made: once it says stop, the tree is cut short
    /// there (the caller drops it). `maxEntries`: the most (tag, note)
    /// entries kept, a nested tag counting for each tag above it too;
    /// past it the rest is left out and `truncated` is set.
    public init(files: [String: [Tags.Ref]], cancelled: () -> Bool = { false }, maxEntries: Int = .max) {
        let counter = ParseCounter.current
        // Lowercased path → (shown path, note → its first hit).
        var shown: [String: String] = [:]
        var byKey: [String: [String: Hit]] = [:]
        var entries = 0
        var full = false
        var stopped = false
        var sinceCheck = 0
        expand: for src in files.keys.sorted() {
            if cancelled() { stopped = true; break }
            for r in files[src] ?? [] {
                sinceCheck += 1
                if sinceCheck >= 256 {
                    sinceCheck = 0
                    if cancelled() { stopped = true; break expand }
                }
                let parts = r.name.split(separator: "/").map(String.init)
                var lower = ""
                var display = ""
                for (k, p) in parts.enumerated() {
                    lower += (k == 0 ? "" : "/") + p.lowercased()
                    display += (k == 0 ? "" : "/") + p
                    let old = byKey[lower]?[src]
                    if let old, old.line <= r.line { continue }
                    if old == nil {
                        guard entries < maxEntries else { full = true; break expand }
                        entries += 1
                    }
                    counter?.treeWork += 1
                    if shown[lower] == nil { shown[lower] = display }
                    byKey[lower, default: [:]][src] = Hit(source: src, tag: r.name, line: r.line, snippet: r.snippet)
                }
            }
        }
        truncated = full
        // Sorting asks `cancelled` every 256 comparisons and is abandoned
        // (thrown out of) once it says stop.
        struct Stop: Error {}
        var compared = 0
        func compare() throws {
            counter?.treeWork += 1
            compared += 1
            if compared % 256 == 0, cancelled() { throw Stop() }
        }
        var hits: [String: [Hit]] = [:]
        if !stopped {
            for (k, v) in byKey {
                if cancelled() { stopped = true; break }
                do {
                    hits[k] = try v.values.sorted { try compare(); return $0.source < $1.source }
                } catch { stopped = true; break }
            }
        }
        self.hits = hits
        tagCount = hits.count
        // Children by parent key.
        var kids: [String: [String]] = [:]
        if !stopped {
            var mapped = 0
            for k in hits.keys {
                counter?.treeWork += 1
                mapped += 1
                if mapped % 256 == 0, cancelled() { stopped = true; break }
                let parent = (k as NSString).deletingLastPathComponent
                kids[k.contains("/") ? parent : "", default: []].append(k)
            }
        }
        func build(_ parent: String) -> [Node] {
            var nodes: [Node] = []
            for k in kids[parent] ?? [] {
                if stopped || cancelled() { stopped = true; return nodes }
                let path = shown[k] ?? k
                counter?.treeWork += 1
                nodes.append(Node(name: (path as NSString).lastPathComponent, path: path, count: hits[k]?.count ?? 0, children: build(k)))
            }
            if stopped || cancelled() { stopped = true; return nodes }
            do {
                return try nodes.sorted { a, b in
                    try compare()
                    if a.count != b.count { return a.count > b.count }
                    let c = a.name.localizedCaseInsensitiveCompare(b.name)
                    return c != .orderedSame ? c == .orderedAscending : a.name < b.name
                }
            } catch {
                stopped = true
                return nodes
            }
        }
        let built = stopped ? [] : build("")
        roots = stopped ? [] : built
    }

    /// The notes with `tag` or a tag under it, by path, each once at its first such line.
    public func notes(for tag: String) -> [Hit] { hits[tag.lowercased()] ?? [] }

    /// The node for `tag` (ignoring case), if any.
    public func node(_ tag: String) -> Node? {
        let want = tag.lowercased()
        var level = roots
        var found: Node?
        for part in want.split(separator: "/") {
            guard let n = level.first(where: { $0.name.lowercased() == part }) else { return nil }
            found = n
            level = n.children
        }
        return found
    }
}
