import Foundation

/// A small Markdown → HTML renderer for the preview: CommonMark's common
/// constructs (emphasis by CommonMark's delimiter-run rules, reference
/// links) plus GitHub's tables, task lists, strikethrough, autolinks,
/// footnotes and alerts (`> [!NOTE]`), and YAML frontmatter shown as a
/// small metadata table. Not a full CommonMark implementation (no lazy
/// continuation in quotes, simplified HTML blocks); good enough to preview
/// READMEs and notes, with no dependencies.
///
/// Blocks carry `data-line="N"` (0-based source line), list items and
/// blocks inside lists and quotes too, so the preview can scroll in step
/// with the editor both ways.
public enum Markdown {
    /// What to render beyond the plain HTML.
    public struct Options: Sendable {
        /// Fenced code coloured by its language, as `<span class="tk-…">`
        /// (CodeHTML: Cedric's own tokenizers, no script in the page).
        public var highlightCode = false
        /// Obsidian's syntax: `[[wikilinks]]`, `![[embeds]]`, callouts
        /// (`> [!info] Title`, foldable with `-`/`+`), `==highlight==`,
        /// `%%comments%%` (hidden) and `#tags`. Never inside code.
        public var obsidian = false
        /// Where wikilinks and embeds resolve (nil: every wikilink is shown
        /// unresolved and embeds stay as typed).
        public var vault: WikiVault?
        /// Embeds inside an embedded note stay links (transclusion is one level).
        var embedDepth = 0
        /// For a file that leaves the app (exported HTML or PDF, copied
        /// HTML): wikilinks and embeds point at their files by a path
        /// relative to the document's folder, not by a `cedric-doc:` URL,
        /// and an unresolved wikilink is plain text.
        public var exportLinks = false
        /// YAML front matter is a collapsed `<details>` block ("Front
        /// matter · title"); true renders it open (the reader's last
        /// choice, or a page that leaves the app). Works with page
        /// JavaScript off: `<details>` opens by itself.
        public var frontMatterExpanded = false
        /// TeX math for KaTeX (the preview with Allow JavaScript on):
        /// `$…$` inline, `$$…$$` and `\[…\]` display, as
        /// `<span class="math math-inline">` / `math-display` holding the
        /// escaped TeX (PreviewRich draws them). `\$` is a literal dollar;
        /// never inside code; a `$` followed by a space, or a closing `$`
        /// after a space or before a digit, is no delimiter ("$5 and $10").
        /// Off, and wherever a document has no math, the output is the same
        /// as without it.
        public var math = false
        public init(highlightCode: Bool = false, obsidian: Bool = false, vault: WikiVault? = nil, exportLinks: Bool = false,
                    frontMatterExpanded: Bool = false, math: Bool = false) {
            self.highlightCode = highlightCode
            self.obsidian = obsidian
            self.vault = vault
            self.exportLinks = exportLinks
            self.frontMatterExpanded = frontMatterExpanded
            self.math = math
        }
        /// The live preview's (and export's) options.
        public static let preview = Options(highlightCode: true, obsidian: true)
        /// `preview`, resolving wikilinks in `vault`.
        public static func preview(vault: WikiVault?, frontMatterExpanded: Bool = false) -> Options {
            Options(highlightCode: true, obsidian: true, vault: vault, frontMatterExpanded: frontMatterExpanded)
        }
        /// `preview(vault:)` for export (see `exportLinks`). The front
        /// matter is open: a printed or exported page has no one to tap it.
        public static func export(vault: WikiVault?) -> Options {
            Options(highlightCode: true, obsidian: true, vault: vault, exportLinks: true, frontMatterExpanded: true)
        }
    }

    public static func render(_ source: String, options: Options = Options()) -> String {
        MarkdownRenderer(options: options).render(source)
    }

    /// One line of inline Markdown, for tests.
    static func inline(_ text: String) -> String {
        let (marks, exhausted) = MarkdownRenderer.Marks.choose(for: text, excluding: [])
        let r = MarkdownRenderer(options: Options(), marks: marks, state: .init(scrub: exhausted))
        return r.inline(r.external(text))
    }

    public static func escape(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.utf8.count)
        for ch in s.unicodeScalars {
            switch ch {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            default: out.unicodeScalars.append(ch)
            }
        }
        return out
    }

    /// A heading's anchor, as GitHub makes it: lower case, letters, digits,
    /// `-` and `_`, spaces as `-`.
    static func slug(_ text: String) -> String {
        let lowered = text.lowercased()
        var out = ""
        for ch in lowered {
            if ch.isLetter || ch.isNumber || ch == "_" { out.append(ch) } else if ch == " " || ch == "-" { out.append("-") }
        }
        return escape(out)
    }

    /// A link label as matched: case-folded, inner white space collapsed.
    /// `en_US_POSIX` keeps the fold locale-independent. `locale: nil` follows
    /// the current locale, and Turkish maps ASCII I to dotless ı, so `[FILE]`
    /// would miss `[file]`.
    static func normalizeLabel<S: StringProtocol>(_ label: S) -> String {
        label.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" }).joined(separator: " ")
            .folding(options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }
}

/// One render: holds the document's link and footnote definitions and the
/// heading anchors handed out so far.
final class MarkdownRenderer {
    let options: Markdown.Options
    /// `[label]: url "title"` definitions, by normalized label.
    private var refs: [String: (url: String, title: String?)] = [:]
    /// `[^label]: text` definitions (their lines, continuation unindented).
    private var footnoteDefs: [String: [String]] = [:]
    /// Footnotes in the order of their first reference, and their numbers.
    private var footnoteOrder: [String] = []
    private var footnoteNumber: [String: Int] = [:]
    private var footnoteRefs: [String: Int] = [:]
    private var slugs: [String: Int] = [:]
    /// Lists and quotes inside each other so far. Past `maxNesting` the
    /// rest renders as plain text: a 2 000-deep crafted list took 45 s and
    /// deep recursion can overflow a render thread's stack.
    private var nesting = 0
    private var linkDepth = 0
    static let maxNesting = 64
    /// Math was rendered (Options.math), and a `\$` was held as `dollarMark`.
    private var mathSeen = false
    private var escapedDollar = false

    /// Lines past the nesting cap: shown as their text, not parsed further.
    private func flat(_ lines: ArraySlice<String>, attr: String) -> String {
        let text = lines.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: "\n")
        guard !text.isEmpty else { return "" }
        let html = escape(text)
        return "<p\(attr)\(Self.direction(html))>\(html)</p>\n"
    }

    /// The four private-use characters this render uses internally (see
    /// `Marks`), none of them in the text it renders.
    let marks: Marks
    private let openMark: Character, closeMark: Character, dollarMark: Character
    private let breakMark: String
    /// Shared by a render and the embedded notes it renders.
    private let state: MarkState?
    private let pool: [ClosedRange<UInt32>]

    /// `marks` and `state` are given to an embedded note's renderer (and by
    /// `render` to each attempt); a renderer made without them is a top-level
    /// one, whose `render` chooses its marks.
    init(options: Markdown.Options, marks: Marks = .standard, state: MarkState? = nil, pool: [ClosedRange<UInt32>] = Marks.pool) {
        self.options = options
        self.marks = marks
        self.state = state
        self.pool = pool
        openMark = Character(marks.open)
        closeMark = Character(marks.close)
        dollarMark = Character(marks.dollar)
        breakMark = String(marks.brk)
    }

    func escape(_ s: String) -> String { Markdown.escape(s) }

    /// A top-level render: marks absent from `source` are chosen, and if an
    /// embedded note or a vault path turns out to hold one of them, the
    /// render starts again with every candidate character of all the outside
    /// text that attempt read excluded, so one restart settles it (never
    /// needed for an ordinary document; a second only for a path inside a
    /// note the first attempt skipped). Every restart excludes at least the
    /// mark that collided, so restarts end when the pool does: only when
    /// fewer than four free characters are left do the offending characters
    /// of outside text (or, past that, of the document itself) become
    /// U+FFFD. That takes outside text holding about a million distinct
    /// characters, and still cannot trap.
    func render(_ source: String) -> String {
        guard state == nil else { return renderOnce(source, ownSource: false) }
        var excluded = ScalarSet()
        var stalled = false
        while true {
            let (marks, exhausted) = Marks.choose(for: source, excluding: excluded, pool: pool)
            let state = MarkState(scrub: exhausted || stalled)
            let out = MarkdownRenderer(options: options, marks: marks, state: state, pool: pool)
                .renderOnce(source, ownSource: !exhausted)
            if !state.collided { return out }
            // Grows by the colliding mark at least (it was not excluded).
            var grew = false
            for s in state.seen {
                for u in s.unicodeScalars where u.value >= Marks.lowest { grew = excluded.insert(u.value) || grew }
            }
            // (Cannot happen; if it did, scrub rather than loop.)
            stalled = !grew
        }
    }

    /// `ownSource`: the top-level document, whose marks were chosen from
    /// characters it lacks (so it is not scanned again).
    private func renderOnce(_ source: String, ownSource: Bool) -> String {
        // An embedded note's text, or (only when no free mark is left) the
        // document's own: checked like any other text from outside.
        let source = ownSource ? source : external(source)
        if state?.collided == true { return "" }
        var lines = source.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var out = ""
        var start = 0
        if let end = frontmatterEnd(lines) {
            out += frontmatter(lines[1..<end])
            start = end + 1
        }
        if options.obsidian, source.contains("%%") { stripComments(&lines, from: start) }
        collectDefinitions(&lines, from: start)
        renderBlocks(lines[start...], firstLine: start, into: &out)
        out += footnotesSection()
        // `\$` is a dollar only in a document with math: elsewhere it stays as
        // typed, as without Options.math.
        if escapedDollar {
            out = mathSeen ? out.replacingOccurrences(of: "\\" + String(dollarMark), with: "$")
                           : out.replacingOccurrences(of: String(dollarMark), with: "$")
        }
        return out
    }

    // MARK: Frontmatter

    /// The line closing a YAML frontmatter block that opens on line 0.
    func frontmatterEnd(_ lines: [String]) -> Int? {
        guard let first = lines.first, first.trimmingCharacters(in: .whitespaces) == "---", lines.count > 1 else { return nil }
        for k in 1..<min(lines.count, 2_000) {
            let t = lines[k].trimmingCharacters(in: .whitespaces)
            if t == "---" || t == "..." { return k }
        }
        return nil
    }

    /// The frontmatter as a collapsible block: `<details>`, closed unless
    /// `frontMatterExpanded`, its summary "Front matter · <title>" (the
    /// `title` key's value when there is one), then the values as a
    /// key/value table, nested maps as nested tables and lists as lists.
    /// Every key and value is escaped.
    func frontmatter(_ lines: ArraySlice<String>) -> String {
        let value = FrontMatter.parse(lines)
        var summary = String(localized: "Front matter")
        if let title = FrontMatter.title(value) { summary += " · " + title }
        var out = "<details class=\"frontmatter\" data-line=\"0\"\(options.frontMatterExpanded ? " open" : "")>\n"
        out += "<summary>\(escape(summary))</summary>\n"
        switch value {
        case .map: out += frontmatterHTML(value, top: true)
        default: out += "<table class=\"frontmatter\">\n<tbody>\n<tr><td>\(frontmatterHTML(value, top: false))</td></tr>\n</tbody>\n</table>\n"
        }
        return out + "</details>\n"
    }

    private func frontmatterHTML(_ value: FrontMatter.Value, top: Bool) -> String {
        switch value {
        case .scalar(let s):
            return escape(s)
        case .list(let items):
            return "<ul class=\"fm-list\">" + items.map { "<li>\(frontmatterHTML($0, top: false))</li>" }.joined() + "</ul>"
        case .map(let pairs):
            var out = top ? "<table class=\"frontmatter\">\n<tbody>\n" : "<table class=\"fm-map\"><tbody>"
            for (k, v) in pairs { out += "<tr><th>\(escape(k))</th><td>\(frontmatterHTML(v, top: false))</td></tr>" + (top ? "\n" : "") }
            return out + (top ? "</tbody>\n</table>\n" : "</tbody></table>")
        }
    }

    // MARK: Definitions

    /// Takes the link reference and footnote definitions out of `lines`
    /// (outside code), leaving blank lines so the line numbers stay.
    func collectDefinitions(_ lines: inout [String], from start: Int) {
        var fence: String?
        var i = start
        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let indent = leadingSpaces(line)
            if let f = fence {
                if indent <= 3, trimmed.hasPrefix(f), trimmed.allSatisfy({ $0 == f.first }) { fence = nil }
                i += 1
                continue
            }
            if indent <= 3, let f = fenceMarker(trimmed) { fence = f; i += 1; continue }
            guard indent <= 3, trimmed.hasPrefix("["), let close = trimmed.firstIndex(of: "]"),
                  trimmed.index(after: close) < trimmed.endIndex, trimmed[trimmed.index(after: close)] == ":" else { i += 1; continue }
            let label = trimmed[trimmed.index(after: trimmed.startIndex)..<close]
            let rest = trimmed[trimmed.index(close, offsetBy: 2)...].trimmingCharacters(in: .whitespaces)
            if label.hasPrefix("^"), label.count > 1 {
                var body = [rest]
                lines[i] = ""
                var j = i + 1
                // Continuation: indented lines, and blank lines followed by one.
                while j < lines.count {
                    if leadingSpaces(lines[j]) >= 4 { body.append(dropLeading(lines[j], 4, spacesOnly: true)); lines[j] = ""; j += 1; continue }
                    if lines[j].trimmingCharacters(in: .whitespaces).isEmpty, j + 1 < lines.count, leadingSpaces(lines[j + 1]) >= 4,
                       !lines[j + 1].trimmingCharacters(in: .whitespaces).isEmpty {
                        body.append(""); j += 1; continue
                    }
                    break
                }
                let key = Markdown.normalizeLabel(label.dropFirst())
                if footnoteDefs[key] == nil { footnoteDefs[key] = body }
                i = j
                continue
            }
            guard !label.isEmpty, !rest.isEmpty, let def = linkDestination(Array(rest), from: 0, needsClose: false),
                  def.end == rest.count else { i += 1; continue }
            let key = Markdown.normalizeLabel(label)
            if refs[key] == nil { refs[key] = (def.url, def.title) }
            lines[i] = ""
            i += 1
        }
    }

    func footnotesSection() -> String {
        guard !footnoteOrder.isEmpty else { return "" }
        var out = "<section class=\"footnotes\">\n<hr>\n<ol>\n"
        var k = 0
        // A footnote may refer to another one: the list grows as it is rendered.
        while k < footnoteOrder.count {
            let label = footnoteOrder[k]
            k += 1
            let id = Markdown.slug(label)
            var inner = ""
            renderBlocks((footnoteDefs[label] ?? [])[...], firstLine: nil, into: &inner)
            let back = "<a href=\"#fnref-\(id)\" class=\"footnote-backref\">↩</a>"
            if inner.hasSuffix("</p>\n") {
                inner = String(inner.dropLast(5)) + " \(back)</p>\n"
            } else {
                inner += back + "\n"
            }
            out += "<li id=\"fn-\(id)\">\n\(inner)</li>\n"
        }
        return out + "</ol>\n</section>\n"
    }

    func uniqueSlug(_ text: String) -> String {
        // The anchor of the heading's text, not its Markdown.
        probing = true
        let plain = Self.stripTags(inline(text))
        probing = false
        let base = Markdown.slug(Self.unescapeEntities(plain))
        let n = slugs[base, default: 0]
        slugs[base] = n + 1
        return n == 0 ? base : "\(base)-\(n)"
    }

    static func stripTags(_ html: String) -> String {
        guard html.contains("<") else { return html }
        return html.replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)
    }

    static func unescapeEntities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        return s.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&amp;", with: "&")
    }

    /// `> [!NOTE]` and its kin: the alert's kind, lower case.
    func alertKind(_ line: String) -> String? {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard t.hasPrefix("[!"), t.hasSuffix("]") else { return nil }
        let kind = t.dropFirst(2).dropLast().lowercased()
        return ["note", "tip", "important", "warning", "caution"].contains(kind) ? kind : nil
    }

    /// Obsidian `%%comments%%`, inline or across lines, taken out (lines
    /// kept, emptied, so data-line numbers still match the source); not
    /// inside fenced code, indented code, or code spans. An open comment
    /// still reads every following line, indented or not, through its
    /// closer. Indent matters only while no comment is open. Indented code
    /// is whatever `renderBlocks` would put in a code block: four columns at
    /// a block boundary, including after a list or quote marker is removed.
    func stripComments(_ lines: inout [String], from start: Int) {
        let indented = indentedCodeLines(lines, from: start)
        var fence: String?
        var inComment = false
        for k in start..<lines.count {
            let line = lines[k]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if !inComment {
                if let f = fence {
                    if trimmed.hasPrefix(f), trimmed.drop(while: { $0 == f.first }).allSatisfy(\.isWhitespace) { fence = nil }
                    continue
                }
                // %% on this line is text. An indented fence opener is code,
                // so it must not open a fence the block renderer would not see.
                if indented[k] { continue }
                if let f = fenceMarker(trimmed) { fence = f; continue }
            }
            guard inComment || line.contains("%%") else { continue }
            var out = ""
            var ticks = 0
            var chars = Array(line)
            var i = 0
            while i < chars.count {
                if inComment {
                    if chars[i] == "%", i + 1 < chars.count, chars[i + 1] == "%" { inComment = false; i += 2 } else { i += 1 }
                    continue
                }
                if chars[i] == "`" {
                    var run = 0
                    while i + run < chars.count, chars[i + run] == "`" { run += 1 }
                    ticks = ticks == 0 ? run : (ticks == run ? 0 : ticks)
                    out += String(repeating: "`", count: run)
                    i += run
                    continue
                }
                if ticks == 0, chars[i] == "%", i + 1 < chars.count, chars[i + 1] == "%" { inComment = true; i += 2; continue }
                out.append(chars[i])
                i += 1
            }
            chars = []
            lines[k] = out.allSatisfy(\.isWhitespace) && !line.allSatisfy(\.isWhitespace) ? "" : out
        }
    }

    /// Source lines `renderBlocks` would render as indented code. A line
    /// counts only at a block boundary (not inside a paragraph, fence, or
    /// HTML block), after list and quote markers are removed the way the
    /// renderer removes them. `%%` on those lines is literal text.
    func indentedCodeLines(_ lines: [String], from start: Int) -> [Bool] {
        var mask = [Bool](repeating: false, count: lines.count)
        guard start < lines.count else { return mask }
        markIndentedCode(Array(lines[start...]), origin: Array(start..<lines.count), depth: 0, into: &mask)
        return mask
    }

    /// `depth` matches `nesting` in `renderBlocks`: at `maxNesting` a list
    /// or quote is not parsed further, so nothing inside it is indented code.
    func markIndentedCode(_ text: [String], origin: [Int], depth: Int, into mask: inout [Bool]) {
        let end = text.count
        var i = 0
        while i < end {
            let line = text[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let indent = leadingSpaces(line)
            if trimmed.isEmpty { i += 1; continue }

            if indent <= 3, let fence = fenceMarker(trimmed) {
                var j = i + 1
                while j < end {
                    let t = text[j].trimmingCharacters(in: .whitespaces)
                    if leadingSpaces(text[j]) <= 3, t.hasPrefix(fence), t.allSatisfy({ $0 == fence.first }) { break }
                    j += 1
                }
                i = min(end, j + 1)
                continue
            }

            if options.math, indent <= 3, let (_, next) = displayMath(text[...], from: i, end: end) {
                i = next
                continue
            }

            // Same check as `renderBlocks`: four columns, and only when this
            // line is the start of a block (a paragraph already consumed a
            // continuation, and a list or quote already took its own lines).
            if indent >= 4 {
                var j = i
                while j < end, leadingSpaces(text[j]) >= 4 || text[j].trimmingCharacters(in: .whitespaces).isEmpty {
                    if leadingSpaces(text[j]) >= 4, !text[j].trimmingCharacters(in: .whitespaces).isEmpty {
                        mask[origin[j]] = true
                    }
                    j += 1
                }
                i = j
                continue
            }

            if trimmed.hasPrefix("#") {
                let level = trimmed.prefix { $0 == "#" }.count
                let rest = trimmed.dropFirst(level)
                if level <= 6, rest.isEmpty || rest.first == " " || rest.first == "\t" {
                    i += 1
                    continue
                }
            }

            if isThematicBreak(trimmed) { i += 1; continue }

            if trimmed.hasPrefix(">") {
                var innerText: [String] = []
                var innerOrigin: [Int] = []
                var j = i
                while j < end {
                    let t = text[j].trimmingCharacters(in: .whitespaces)
                    guard t.hasPrefix(">") else { break }
                    let rest = t.dropFirst()
                    if rest.first == " " || rest.first == "\t" {
                        innerText.append(dropColumns(rest, 1, from: leadingSpaces(text[j]) + 1))
                    } else {
                        innerText.append(String(rest))
                    }
                    innerOrigin.append(origin[j])
                    j += 1
                }
                if depth < Self.maxNesting {
                    markIndentedCode(innerText, origin: innerOrigin, depth: depth + 1, into: &mask)
                }
                i = j
                continue
            }

            if let marker = listMarker(line) {
                i = markListCode(text, origin: origin, from: i, first: marker, depth: depth, into: &mask)
                continue
            }

            if indent <= 3, let kind = htmlBlockKind(trimmed) {
                var j = i
                if kind <= 5 {
                    while j < end, !htmlBlockEnds(kind, text[j]) { j += 1 }
                    j = min(j + 1, end)
                } else {
                    while j < end, !text[j].trimmingCharacters(in: .whitespaces).isEmpty { j += 1 }
                }
                i = j
                continue
            }

            if trimmed.contains("|"), i + 1 < end, isTableDelimiter(text[i + 1]) {
                var j = i + 2
                while j < end {
                    let t = text[j].trimmingCharacters(in: .whitespaces)
                    if t.isEmpty || !t.contains("|") { break }
                    j += 1
                }
                i = j
                continue
            }

            var j = i + 1
            while j < end {
                let t = text[j].trimmingCharacters(in: .whitespaces)
                if t.isEmpty { break }
                if !t.isEmpty, t.allSatisfy({ $0 == "=" }) { j += 1; break }
                if t.count >= 1, t.allSatisfy({ $0 == "-" }), leadingSpaces(text[j]) <= 3 { j += 1; break }
                if leadingSpaces(text[j]) <= 3,
                   fenceMarker(t) != nil || t.hasPrefix("#") || t.hasPrefix(">") || isThematicBreak(t) || listMarker(text[j]) != nil
                    || isHTMLBlockStart(t) {
                    break
                }
                j += 1
            }
            i = j
        }
    }

    /// Walks one list the way `renderList` does, then looks for indented
    /// code in each item after the marker's columns are removed.
    func markListCode(_ text: [String], origin: [Int], from start: Int, first: ListMarker, depth: Int, into mask: inout [Bool]) -> Int {
        var i = start
        let end = text.count
        while i < end, let m = listMarker(text[i]), m.ordered == first.ordered, m.bullet == first.bullet {
            var itemText = [dropLeading(text[i], m.contentIndent)]
            var itemOrigin = [origin[i]]
            var j = i + 1
            var sawBlank = false
            while j < end {
                let l = text[j]
                if isBlank(l) {
                    sawBlank = true
                    itemText.append("")
                    itemOrigin.append(origin[j])
                    j += 1
                    continue
                }
                if leadingSpaces(l) >= m.contentIndent {
                    sawBlank = false
                    itemText.append(dropColumns(l, m.contentIndent))
                    itemOrigin.append(origin[j])
                    j += 1
                    continue
                }
                if sawBlank { break }
                let t = l.trimmingCharacters(in: .whitespaces)
                if listMarker(l) == nil, !t.hasPrefix("#"), !t.hasPrefix(">"), fenceMarker(t) == nil {
                    itemText.append(t)
                    itemOrigin.append(origin[j])
                    j += 1
                    continue
                }
                break
            }
            while itemText.last == "" {
                itemText.removeLast()
                itemOrigin.removeLast()
            }
            if depth < Self.maxNesting {
                markIndentedCode(itemText, origin: itemOrigin, depth: depth + 1, into: &mask)
            }
            i = j
            while i < end, text[i].trimmingCharacters(in: .whitespaces).isEmpty,
                  i + 1 < end, let next = listMarker(text[i + 1]), next.ordered == first.ordered, next.bullet == first.bullet {
                i += 1
            }
        }
        return i
    }

    /// An Obsidian callout's first line, `[!type]` with an optional `-`
    /// (folded) or `+` (foldable, open) and a title.
    struct Callout { var type: String; var fold: Character?; var title: String }

    func callout(_ line: String) -> Callout? {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard t.hasPrefix("[!"), let close = t.firstIndex(of: "]") else { return nil }
        let type = t[t.index(t.startIndex, offsetBy: 2)..<close].lowercased()
        guard !type.isEmpty, type.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else { return nil }
        var rest = t[t.index(after: close)...]
        var fold: Character?
        if let f = rest.first, f == "-" || f == "+" { fold = f; rest = rest.dropFirst() }
        return Callout(type: type, fold: fold, title: rest.trimmingCharacters(in: .whitespaces))
    }

    /// Obsidian's callout types (aliases to their family) and their icons.
    static let calloutFamily: [String: String] = [
        "note": "note", "abstract": "abstract", "summary": "abstract", "tldr": "abstract", "info": "info", "todo": "todo",
        "tip": "tip", "hint": "tip", "important": "important", "success": "success", "check": "success", "done": "success",
        "question": "question", "help": "question", "faq": "question", "warning": "warning", "attention": "warning",
        "caution": "caution", "failure": "failure", "fail": "failure", "missing": "failure", "danger": "danger", "error": "danger",
        "bug": "bug", "example": "example", "quote": "quote", "cite": "quote",
    ]
    static let calloutIcon: [String: String] = [
        "note": "✎", "abstract": "☰", "info": "ℹ︎", "todo": "☑︎", "tip": "✦", "important": "❗︎", "success": "✔︎",
        "question": "?", "warning": "⚠︎", "caution": "⚠︎", "failure": "✘", "danger": "⚡︎", "bug": "🐞︎", "example": "☷", "quote": "❝",
    ]

    // MARK: Blocks

    /// Hebrew through Arabic Extended-A, Hebrew and Arabic presentation
    /// forms, Arabic Extended-C and Arabic Mathematical Alphabetic Symbols.
    /// Only letters count, even in blocks containing digits or noncharacters.
    private static func isRTLLetter(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF, 0x10EC0...0x10EFF, 0x1EE00...0x1EEFF:
            switch scalar.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter: return true
            default: return false
            }
        default: return false
        }
    }

    /// Decide independently for each block. A letter in a link URL or
    /// another HTML attribute alone does not set the direction.
    private static func direction(_ html: String) -> String {
        guard html.unicodeScalars.contains(where: isRTLLetter) else { return "" }
        if html.contains("<"), !stripTags(html).unicodeScalars.contains(where: isRTLLetter) { return "" }
        return " dir=\"auto\""
    }

    /// `firstLine`: the source line of `lines.first` (nil: no data-line).
    /// Each slice line is one source line, so nested blocks know theirs.
    func renderBlocks(_ lines: ArraySlice<String>, firstLine: Int?, into out: inout String) {
        var i = lines.startIndex
        let end = lines.endIndex
        func srcLine(_ idx: Int) -> Int? { firstLine.map { $0 + idx - lines.startIndex } }
        func attr(_ idx: Int) -> String { srcLine(idx).map { " data-line=\"\($0)\"" } ?? "" }

        while i < end {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let indent = leadingSpaces(line)
            if trimmed.isEmpty { i += 1; continue }

            // Fenced code.
            if indent <= 3, let fence = fenceMarker(trimmed) {
                let info = trimmed.dropFirst(fence.count).trimmingCharacters(in: .whitespaces)
                var body: [String] = []
                var j = i + 1
                while j < end, !(leadingSpaces(lines[j]) <= 3 && lines[j].trimmingCharacters(in: .whitespaces).hasPrefix(fence)
                                 && lines[j].trimmingCharacters(in: .whitespaces).allSatisfy({ $0 == fence.first })) {
                    body.append(dropLeading(lines[j], min(indent, leadingSpaces(lines[j])), keepingTabs: true))
                    j += 1
                }
                let lang = info.split(separator: " ").first.map { " class=\"language-\(escape(String($0)))\"" } ?? ""
                let code = body.joined(separator: "\n")
                let html = options.highlightCode ? Language(fenceInfo: info).map { CodeHTML.highlight(code, language: $0) } ?? escape(code) : escape(code)
                out += "<pre\(attr(i))><code\(lang)>\(html)\(body.isEmpty ? "" : "\n")</code></pre>\n"
                i = min(end, j + 1)
                continue
            }

            // Display math: `$$` or `\[` opening a line, up to the line ending
            // in `$$` / `\]` (no blank line between).
            if options.math, indent <= 3, let (tex, next) = displayMath(lines, from: i, end: end) {
                out += "<div\(attr(i)) class=\"math math-display\">\(escape(tex))</div>\n"
                mathSeen = true
                i = next
                continue
            }

            // Indented code.
            if indent >= 4 {
                var body: [String] = []
                var j = i
                while j < end, leadingSpaces(lines[j]) >= 4 || lines[j].trimmingCharacters(in: .whitespaces).isEmpty {
                    body.append(dropLeading(lines[j], min(4, leadingSpaces(lines[j]))))
                    j += 1
                }
                while body.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { body.removeLast() }
                out += "<pre\(attr(i))><code>\(escape(body.joined(separator: "\n")))\n</code></pre>\n"
                i = j
                continue
            }

            // ATX heading.
            if trimmed.hasPrefix("#") {
                let level = trimmed.prefix { $0 == "#" }.count
                let rest = trimmed.dropFirst(level)
                if level <= 6, rest.isEmpty || rest.first == " " || rest.first == "\t" {
                    var text = rest.trimmingCharacters(in: .whitespaces)
                    // Optional closing #s. After a tab separator they need
                    // whitespace before them (or to be the whole text), so
                    // the `#` ending a word (`C#`) is kept.
                    if rest.first == "\t" {
                        var cut = text.endIndex
                        while cut > text.startIndex, text[text.index(before: cut)] == "#" { cut = text.index(before: cut) }
                        if cut == text.startIndex || text[text.index(before: cut)] == " " || text[text.index(before: cut)] == "\t" {
                            text = String(text[..<cut])
                        }
                    } else {
                        while text.hasSuffix("#") { text.removeLast() }
                    }
                    text = text.trimmingCharacters(in: .whitespaces)
                    out += heading(level, text: text, attr: attr(i))
                    i += 1
                    continue
                }
            }

            // Thematic break.
            if isThematicBreak(trimmed) {
                out += "<hr\(attr(i))>\n"
                i += 1
                continue
            }

            // Block quote.
            if trimmed.hasPrefix(">") {
                var inner: [String] = []
                var j = i
                while j < end {
                    let t = lines[j].trimmingCharacters(in: .whitespaces)
                    guard t.hasPrefix(">") else { break }
                    // The optional space after `>`: a tab gives one column
                    // of its width, the rest of it stays as spaces.
                    let rest = t.dropFirst()
                    if rest.first == " " || rest.first == "\t" {
                        inner.append(dropColumns(rest, 1, from: leadingSpaces(lines[j]) + 1))
                    } else {
                        inner.append(String(rest))
                    }
                    j += 1
                }
                if nesting >= Self.maxNesting {
                    let body = flat(inner[...], attr: "")
                    out += "<blockquote\(attr(i))\(Self.direction(body))>\n\(body)</blockquote>\n"
                    i = j
                    continue
                }
                nesting += 1
                defer { nesting -= 1 }
                if options.obsidian, let first = inner.first, alertKind(first) == nil, let c = callout(first) {
                    // An Obsidian callout: > [!info] Title, folded with `-`.
                    let family = Self.calloutFamily[c.type] ?? "note"
                    let icon = Self.calloutIcon[family] ?? "✎"
                    let name = c.type.prefix(1).uppercased() + c.type.dropFirst().replacingOccurrences(of: "-", with: " ")
                    let title = "<span class=\"callout-icon\" aria-hidden=\"true\">\(icon)</span> " + (c.title.isEmpty ? escape(name) : inline(c.title))
                    let cls = "markdown-alert markdown-alert-\(family) callout"
                    let typeAttr = " data-callout=\"\(escape(c.type))\""
                    if let fold = c.fold {
                        out += "<details\(attr(i)) class=\"\(cls)\"\(typeAttr)\(fold == "+" ? " open" : "")>\n<summary class=\"markdown-alert-title\">\(title)</summary>\n"
                        renderBlocks(inner[(inner.startIndex + 1)...], firstLine: srcLine(i).map { $0 + 1 }, into: &out)
                        out += "</details>\n"
                    } else {
                        out += "<div\(attr(i)) class=\"\(cls)\"\(typeAttr)>\n<p class=\"markdown-alert-title\">\(title)</p>\n"
                        renderBlocks(inner[(inner.startIndex + 1)...], firstLine: srcLine(i).map { $0 + 1 }, into: &out)
                        out += "</div>\n"
                    }
                } else if let kind = inner.first.flatMap(alertKind) {
                    // A GitHub alert: > [!NOTE], [!TIP], [!IMPORTANT], [!WARNING], [!CAUTION].
                    out += "<div\(attr(i)) class=\"markdown-alert markdown-alert-\(kind)\">\n<p class=\"markdown-alert-title\">\(kind.prefix(1).uppercased() + kind.dropFirst())</p>\n"
                    renderBlocks(inner[(inner.startIndex + 1)...], firstLine: srcLine(i).map { $0 + 1 }, into: &out)
                    out += "</div>\n"
                } else {
                    var body = ""
                    renderBlocks(inner[...], firstLine: srcLine(i), into: &body)
                    out += "<blockquote\(attr(i))\(Self.direction(body))>\n\(body)</blockquote>\n"
                }
                i = j
                continue
            }

            // Lists.
            if let marker = listMarker(line) {
                i = renderList(lines, from: i, first: marker, firstLine: srcLine(i), into: &out)
                continue
            }

            // HTML block (CommonMark 4.6): conditions 1-5 run to their end
            // marker, 6 and 7 to a blank line.
            if indent <= 3, let kind = htmlBlockKind(trimmed) {
                var j = i
                if kind <= 5 {
                    while j < end, !htmlBlockEnds(kind, lines[j]) { j += 1 }
                    j = min(j + 1, end)
                } else {
                    while j < end, !lines[j].trimmingCharacters(in: .whitespaces).isEmpty { j += 1 }
                }
                out += lines[i..<j].joined(separator: "\n") + "\n"
                i = j
                continue
            }

            // Table: a header row, then a delimiter row.
            if trimmed.contains("|"), i + 1 < end, isTableDelimiter(lines[i + 1]) {
                i = renderTable(lines, from: i, attr: attr(i), into: &out)
                continue
            }

            // Paragraph (or setext heading).
            var para: [String] = [line.hasSuffix("  ") ? trimmed + "  " : trimmed]
            var j = i + 1
            var setext = 0
            while j < end {
                let t = lines[j].trimmingCharacters(in: .whitespaces)
                if t.isEmpty { break }
                if !t.isEmpty, t.allSatisfy({ $0 == "=" }) { setext = 1; j += 1; break }
                if t.count >= 1, t.allSatisfy({ $0 == "-" }), leadingSpaces(lines[j]) <= 3 { setext = 2; j += 1; break }
                if leadingSpaces(lines[j]) <= 3,
                   fenceMarker(t) != nil || t.hasPrefix("#") || t.hasPrefix(">") || isThematicBreak(t) || listMarker(lines[j]) != nil
                    || isHTMLBlockStart(t) {
                    break
                }
                para.append(lines[j].hasSuffix("  ") ? t + "  " : t)
                j += 1
            }
            if setext > 0 {
                let text = para.joined(separator: " ")
                out += heading(setext, text: text, attr: attr(i))
            } else {
                let html = inlineLines(para)
                out += "<p\(attr(i))\(Self.direction(html))>\(html)</p>\n"
            }
            i = j
        }
    }

    private func heading(_ level: Int, text: String, attr: String) -> String {
        let id = uniqueSlug(text)
        let html = inline(text)
        return "<h\(level)\(attr) id=\"\(id)\"\(Self.direction(html))>\(html)</h\(level)>\n"
    }

    struct ListMarker {
        var ordered: Bool
        var start: Int
        var bullet: Character
        /// Columns from the line start to the item's content.
        var contentIndent: Int
    }

    func listMarker(_ line: String) -> ListMarker? {
        let indent = leadingSpaces(line)
        guard indent <= 3 else { return nil }
        // At most 3 columns of indent: spaces only, as a tab is 4.
        let rest = line.dropFirst(indent)
        guard let f = rest.first else { return nil }
        if f == "-" || f == "*" || f == "+" {
            let after = rest.dropFirst()
            guard after.isEmpty || after.first == " " || after.first == "\t" else { return nil }
            if isThematicBreak(String(rest).trimmingCharacters(in: .whitespaces)) { return nil }
            let pad = min(4, max(1, whitespaceColumns(after, from: indent + 1)))
            return ListMarker(ordered: false, start: 1, bullet: f, contentIndent: indent + 1 + (after.isEmpty ? 1 : pad))
        }
        let digits = rest.prefix { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty, digits.count <= 9 else { return nil }
        let after = rest.dropFirst(digits.count)
        guard let delim = after.first, delim == "." || delim == ")" else { return nil }
        let afterDelim = after.dropFirst()
        guard afterDelim.isEmpty || afterDelim.first == " " || afterDelim.first == "\t" else { return nil }
        let pad = min(4, max(1, whitespaceColumns(afterDelim, from: indent + digits.count + 1)))
        return ListMarker(ordered: true, start: Int(digits) ?? 1, bullet: delim, contentIndent: indent + digits.count + 1 + pad)
    }

    func renderList(_ lines: ArraySlice<String>, from start: Int, first: ListMarker, firstLine: Int?,
                                   into out: inout String) -> Int {
        let attr = firstLine.map { " data-line=\"\($0)\"" } ?? ""
        var items: [[String]] = []
        var itemLines: [Int?] = []
        var loose = false
        var i = start
        let end = lines.endIndex
        var marker = first
        while i < end, let m = listMarker(lines[i]), m.ordered == first.ordered, m.bullet == first.bullet {
            marker = m
            var item: [String] = [dropLeading(lines[i], m.contentIndent)]
            var j = i + 1
            var sawBlank = false
            while j < end {
                let l = lines[j]
                if isBlank(l) { sawBlank = true; item.append(""); j += 1; continue }
                if leadingSpaces(l) >= marker.contentIndent {
                    if sawBlank { loose = true }
                    item.append(dropColumns(l, marker.contentIndent))
                    sawBlank = false
                    j += 1
                    continue
                }
                if sawBlank { break }
                // Lazy continuation of the item's paragraph.
                let t = l.trimmingCharacters(in: .whitespaces)
                if listMarker(l) == nil, !t.hasPrefix("#"), !t.hasPrefix(">"), fenceMarker(t) == nil {
                    item.append(t)
                    j += 1
                    continue
                }
                break
            }
            while item.last == "" { item.removeLast() }
            items.append(item)
            itemLines.append(firstLine.map { $0 + i - start })
            // A blank line before the next item makes the list loose.
            if j > i + 1, j < end, lines[j - 1].trimmingCharacters(in: .whitespaces).isEmpty, listMarker(lines[j]) != nil { loose = true }
            i = j
            while i < end, lines[i].trimmingCharacters(in: .whitespaces).isEmpty,
                  i + 1 < end, let next = listMarker(lines[i + 1]), next.ordered == first.ordered, next.bullet == first.bullet {
                loose = true
                i += 1
            }
        }
        let tag = first.ordered ? "ol" : "ul"
        let startAttr = first.ordered && first.start != 1 ? " start=\"\(first.start)\"" : ""
        out += "<\(tag)\(attr)\(startAttr)>\n"
        for (k, item) in items.enumerated() {
            var body = item
            var checkbox = ""
            if let firstLine = body.first, firstLine.hasPrefix("[ ] ") || firstLine.hasPrefix("[x] ") || firstLine.hasPrefix("[X] ") {
                checkbox = firstLine.hasPrefix("[ ]") ? "<input type=\"checkbox\" disabled> " : "<input type=\"checkbox\" checked disabled> "
                body[0] = String(firstLine.dropFirst(4))
            }
            var inner = ""
            if nesting >= Self.maxNesting {
                inner = flat(body[...], attr: "")
            } else {
                nesting += 1
                renderBlocks(body[...], firstLine: itemLines[k], into: &inner)
                nesting -= 1
            }
            if !loose {
                // Tight: unwrap the item's paragraphs.
                inner = inner.replacingOccurrences(of: #"<p( data-line="\d+")?( dir="auto")?>"#, with: "", options: .regularExpression)
                    .replacingOccurrences(of: "</p>\n", with: "\n")
            }
            while inner.hasSuffix("\n") { inner.removeLast() }
            let liAttr = itemLines[k].map { " data-line=\"\($0)\"" } ?? ""
            out += "<li\(liAttr)\(Self.direction(inner))>\(checkbox)\(inner)</li>\n"
        }
        out += "</\(tag)>\n"
        return i
    }

    func renderTable(_ lines: ArraySlice<String>, from start: Int, attr: String, into out: inout String) -> Int {
        let header = cells(lines[start])
        let aligns: [String?] = cells(lines[start + 1]).map { c in
            let t = c.trimmingCharacters(in: .whitespaces)
            switch (t.hasPrefix(":"), t.hasSuffix(":")) {
            case (true, true): return "center"
            case (false, true): return "right"
            case (true, false): return "left"
            default: return nil
            }
        }
        var tableDir = ""
        func cellTag(_ tag: String, _ k: Int, _ text: String) -> String {
            let a = k < aligns.count ? aligns[k].map { " style=\"text-align:\($0)\"" } ?? "" : ""
            let html = inline(text)
            let dir = Self.direction(html)
            if !dir.isEmpty { tableDir = dir }
            return "<\(tag)\(a)\(dir)>\(html)</\(tag)>"
        }
        let headings = header.enumerated().map { cellTag("th", $0.offset, $0.element) }.joined()
        var i = start + 2
        var rows = ""
        while i < lines.endIndex {
            let t = lines[i].trimmingCharacters(in: .whitespaces)
            if t.isEmpty || !t.contains("|") { break }
            let row = cells(lines[i])
            rows += "<tr>" + (0..<header.count).map { cellTag("td", $0, $0 < row.count ? row[$0] : "") }.joined() + "</tr>\n"
            i += 1
        }
        out += "<table\(attr)\(tableDir)>\n<thead>\n<tr>\(headings)</tr>\n</thead>\n"
        if !rows.isEmpty { out += "<tbody>\n\(rows)</tbody>\n" }
        out += "</table>\n"
        return i
    }

    func cells(_ line: String) -> [String] {
        var t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("|") { t.removeFirst() }
        if t.hasSuffix("|"), !t.hasSuffix("\\|") { t.removeLast() }
        // The same split as the editor's table (Tab, Format Table): not at an escaped
        // pipe or inside a code span, and a backtick run nothing closes is plain text.
        let u = Array(t.utf16)
        var result: [String] = []
        var from = 0
        for end in MarkdownTable.pipes(t) + [u.count] {
            let cell = String(decoding: u[from..<end], as: UTF16.self).replacingOccurrences(of: "\\|", with: "|")
            result.append(cell.trimmingCharacters(in: .whitespaces))
            from = end + 1
        }
        return result
    }

    func isTableDelimiter(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard t.contains("-"), t.contains("|") || t.hasPrefix(":") else { return false }
        return cells(line).allSatisfy { c in
            let s = c.trimmingCharacters(in: .whitespaces)
            return !s.isEmpty && s.allSatisfy { $0 == "-" || $0 == ":" } && s.contains("-")
        }
    }

    /// The longest display-math block looked for, in lines: a run of
    /// openers that never close (`\[a` and `# h` alternating, no blank
    /// line) would otherwise be rescanned from each opener.
    static let maxDisplayMathLines = 200

    /// A display-math block starting at line `i`: its TeX and the line after it.
    func displayMath(_ lines: ArraySlice<String>, from i: Int, end: Int) -> (String, Int)? {
        let first = lines[i].trimmingCharacters(in: .whitespaces)
        let close: String
        if first.hasPrefix("$$") { close = "$$" } else if first.hasPrefix("\\[") { close = "\\]" } else { return nil }
        let rest = String(first.dropFirst(2))
        var body: [String]
        var next: Int
        if let r = rest.range(of: close) {
            // On one line: nothing after the closing delimiter.
            guard r.upperBound == rest.endIndex else { return nil }
            body = [String(rest[..<r.lowerBound])]
            next = i + 1
        } else {
            body = [rest]
            var j = i + 1
            var closed = false
            while j < end, j - i <= Self.maxDisplayMathLines {
                let t = lines[j].trimmingCharacters(in: .whitespaces)
                if t.isEmpty { return nil }
                if let r = t.range(of: close) {
                    guard r.upperBound == t.endIndex else { return nil }
                    body.append(String(t[..<r.lowerBound]))
                    closed = true
                    break
                }
                body.append(t)
                j += 1
            }
            guard closed else { return nil }
            next = j + 1
        }
        let tex = body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return tex.isEmpty ? nil : (tex, next)
    }

    func fenceMarker(_ trimmed: String) -> String? {
        for f in ["```", "~~~"] where trimmed.hasPrefix(f) {
            let ch = f.first!
            let run = trimmed.prefix { $0 == ch }
            if f == "```", trimmed.dropFirst(run.count).contains("`") { return nil }
            return String(run)
        }
        return nil
    }

    func isThematicBreak(_ trimmed: String) -> Bool {
        guard let f = trimmed.first, f == "-" || f == "*" || f == "_" else { return false }
        let chars = trimmed.filter { $0 != " " && $0 != "\t" }
        return chars.count >= 3 && chars.allSatisfy { $0 == f }
    }

    /// CommonMark 0.31 section 4.6, condition 6: the block-level tag names.
    /// (`img`, `picture` and `video` are inline and are not in the list;
    /// `script`, `style` and `pre` are condition 1.)
    static let htmlBlockTags: Set<String> = ["address", "article", "aside", "base", "basefont", "blockquote", "body",
        "caption", "center", "col", "colgroup", "dd", "details", "dialog", "dir", "div", "dl", "dt", "fieldset",
        "figcaption", "figure", "footer", "form", "frame", "frameset", "h1", "h2", "h3", "h4", "h5", "h6", "head",
        "header", "hr", "html", "iframe", "legend", "li", "link", "main", "menu", "menuitem", "nav", "noframes", "ol",
        "optgroup", "option", "p", "param", "search", "section", "summary", "table", "tbody", "td", "tfoot", "th",
        "thead", "title", "tr", "track", "ul"]

    /// Condition 7: a complete open or closing tag alone on its line.
    nonisolated(unsafe) static let completeTagLine = try! NSRegularExpression(pattern:
        #"^(?:<[A-Za-z][A-Za-z0-9-]*(?:\s+[A-Za-z_:][A-Za-z0-9_.:-]*(?:\s*=\s*(?:[^\s"'=<>`]+|'[^']*'|"[^"]*"))?)*\s*/?>|</[A-Za-z][A-Za-z0-9-]*\s*>)\s*$"#)

    /// Which CommonMark HTML block (1...7) a line starts, if any.
    func htmlBlockKind(_ trimmed: String) -> Int? {
        guard trimmed.hasPrefix("<") else { return nil }
        let lower = trimmed.lowercased()
        for tag in ["script", "pre", "style", "textarea"] where lower.hasPrefix("<" + tag) {
            let rest = lower.dropFirst(tag.count + 1)
            if rest.isEmpty || rest.first == ">" || rest.first == " " || rest.first == "\t" { return 1 }
        }
        if lower.hasPrefix("<!--") { return 2 }
        if lower.hasPrefix("<?") { return 3 }
        if lower.hasPrefix("<![cdata[") { return 5 }
        if lower.hasPrefix("<!"), let c = lower.dropFirst(2).first, c.isASCII, c.isLetter { return 4 }
        let name = lower.dropFirst().drop { $0 == "/" }.prefix { $0.isASCII && ($0.isLetter || $0.isNumber) }
        if Self.htmlBlockTags.contains(String(name)) {
            let slash = lower.dropFirst().first == "/" ? 1 : 0
            let rest = lower.dropFirst(1 + slash + name.count)
            if rest.isEmpty || rest.first == ">" || rest.first == " " || rest.first == "\t" || rest.hasPrefix("/>") { return 6 }
        }
        let range = NSRange(trimmed.startIndex..., in: trimmed)
        if Self.completeTagLine.firstMatch(in: trimmed, range: range) != nil { return 7 }
        return nil
    }

    /// Whether `line` ends an HTML block of condition 1...5.
    func htmlBlockEnds(_ kind: Int, _ line: String) -> Bool {
        let l = line.lowercased()
        switch kind {
        case 1: return l.contains("</script>") || l.contains("</pre>") || l.contains("</style>") || l.contains("</textarea>")
        case 2: return l.contains("-->")
        case 3: return l.contains("?>")
        case 4: return l.contains(">")
        default: return l.contains("]]>")
        }
    }

    /// An HTML block that may interrupt a paragraph (not condition 7).
    func isHTMLBlockStart(_ trimmed: String) -> Bool {
        if let k = htmlBlockKind(trimmed) { return k <= 6 }
        return false
    }

    func leadingSpaces(_ line: String) -> Int {
        var n = 0
        for b in line.utf8 {
            if b == 0x20 { n += 1 } else if b == 0x09 { n += 4 - n % 4 } else { break }
        }
        return n
    }

    /// `line` without its first `k` columns, `line` itself starting at
    /// column `start`. A tab advances to the next multiple of 4 (CommonMark
    /// tab stops), so it can be worth up to four columns; when only part of
    /// one is dropped, the rest of it is kept as spaces. When the cut is not
    /// on a tab stop, the tabs still leading the rest are written as spaces
    /// too, so that indent keeps its width once the rest starts at column 0;
    /// not with `keepingTabs`, for a fenced code line, where what is left is
    /// the code itself. Tabs after the indent are kept as they are. Any
    /// other character is one column (only list and quote markers are
    /// dropped with the indent).
    func dropColumns<S: StringProtocol>(_ line: S, _ k: Int, from start: Int = 0, keepingTabs: Bool = false) -> String {
        let u = line.utf8
        let target = start + k
        var i = u.startIndex
        var col = start
        var pad = 0
        while col < target, i < u.endIndex {
            let b = u[i]
            if b == 0x09 {
                let next = col + 4 - col % 4
                if next > target { pad = next - target }
                col = next
                i = u.index(after: i)
            } else if b < 0x80 {
                col += 1
                i = u.index(after: i)
            } else {
                col += 1
                i = line.index(after: i)
            }
        }
        var lead = String(repeating: " ", count: pad)
        if target % 4 != 0, !keepingTabs {
            col = target + pad
            while i < u.endIndex, u[i] == 0x20 || u[i] == 0x09 {
                let w = u[i] == 0x09 ? 4 - col % 4 : 1
                lead += String(repeating: " ", count: w)
                col += w
                i = u.index(after: i)
            }
        }
        return lead + String(line[i...])
    }

    /// `dropColumns` for a line with a tab in it. A line without one loses
    /// its first `k` characters, exactly as before tabs were counted in
    /// columns (`spacesOnly`: at most as many as it has leading space
    /// characters), so that tab-free text renders as it always did.
    func dropLeading(_ line: String, _ k: Int, spacesOnly: Bool = false, keepingTabs: Bool = false) -> String {
        if line.utf8.contains(0x09) { return dropColumns(line, k, keepingTabs: keepingTabs) }
        return String(line.dropFirst(spacesOnly ? min(k, line.prefix { $0 == " " }.count) : k))
    }

    /// Columns of the spaces and tabs at the start of `s`, which itself
    /// starts at column `start`. By characters: a space or tab carrying a
    /// combining mark is text, not padding.
    func whitespaceColumns<S: StringProtocol>(_ s: S, from start: Int) -> Int {
        var col = start
        for c in s {
            if c == " " { col += 1 } else if c == "\t" { col += 4 - col % 4 } else { break }
        }
        return col - start
    }

    /// Only spaces and tabs (what `trimmingCharacters(in: .whitespaces).isEmpty`
    /// says for Markdown's purposes), without making a trimmed copy.
    func isBlank(_ line: String) -> Bool {
        for b in line.utf8 where b != 0x20 && b != 0x09 {
            // ASCII: not blank. Otherwise maybe a Unicode space: ask Foundation.
            return b >= 0x80 && line.trimmingCharacters(in: .whitespaces).isEmpty
        }
        return true
    }

    // MARK: Inline

    /// A paragraph's lines: hard breaks (two spaces or a backslash at the
    /// end) become <br>; emphasis may run across the lines.
    func inlineLines(_ lines: [String]) -> String {
        var text = ""
        for (k, l) in lines.enumerated() {
            let last = k == lines.count - 1
            if !last, l.hasSuffix("  ") {
                text += l.trimmingCharacters(in: .whitespaces) + breakMark + "\n"
            } else if !last, l.hasSuffix("\\"), !l.hasSuffix("\\\\") {
                text += String(l.dropLast()) + breakMark + "\n"
            } else {
                text += l.trimmingCharacters(in: .whitespaces) + (last ? "" : "\n")
            }
        }
        return inline(text)
    }

    // MARK: Marks

    /// The characters the inline pass writes into the text: a placeholder
    /// (`open` index `close`) for held HTML, `brk` for a hard line break
    /// until the placeholders are restored, and `dollar` for the dollar of a
    /// `\$` with Options.math, until the render knows whether it has math
    /// (then `\$` is `$`; else it stays as typed).
    ///
    /// They are chosen per render from characters the text does not have,
    /// so nothing the user typed is read as one and the text is never
    /// changed (its length and grapheme clusters count as typed):
    /// U+E000…U+E003 (so a document without those is rendered as ever),
    /// else the next free ones of U+E000…U+F8FF, then planes 15 and 16,
    /// then (only for a text holding every private-use character) any other
    /// scalar from U+0100 up that stands alone as a character and is no
    /// letter, digit, punctuation or symbol, nor a noncharacter (see
    /// `usable`).
    struct Marks: Equatable {
        let open: Unicode.Scalar, close: Unicode.Scalar, brk: Unicode.Scalar, dollar: Unicode.Scalar
        static let standard = Marks(open: "\u{E000}", close: "\u{E001}", brk: "\u{E002}", dollar: "\u{E003}")
        /// Candidates, in order of preference: every scalar from U+0100 up
        /// but surrogates (no scalars) and noncharacters (U+FDD0…U+FDEF and
        /// the last two of each plane).
        static let pool: [ClosedRange<UInt32>] = [
            0xE000...0xF8FF, 0xF0000...0xFFFFD, 0x100000...0x10FFFD,
            0x100...0xD7FF, 0xF900...0xFDCF, 0xFDF0...0xFFFD,
        ] + (1...14).map { UInt32($0) << 16...UInt32($0) << 16 | 0xFFFD }
        /// No candidate is below this, so outside text below it never collides.
        static let lowest: UInt32 = 0x100

        func contains(_ u: Unicode.Scalar) -> Bool { u == open || u == close || u == brk || u == dollar }

        /// A mark must be a character of its own beside anything the
        /// inline pass puts next to it (letters, digits, another mark), and
        /// no whitespace: so no combining or joining scalar, no prepend,
        /// no regional indicator or Hangul jamo. And, like a private-use
        /// one, no letter, digit, punctuation or symbol, so a tag, a bare
        /// URL, math or emphasis next to a mark reads it as it would a
        /// private-use one (outside private use: unassigned scalars, mostly).
        static func usable(_ v: UInt32) -> Bool {
            guard let u = Unicode.Scalar(v), !u.properties.isWhitespace, !u.properties.isNoncharacterCodePoint else { return false }
            if v >= 0xE000, v <= 0xF8FF || v >= 0xF0000, u.properties.generalCategory == .privateUse { return true }
            let c = Character(u)
            guard !c.isLetter, !c.isNumber, !c.isPunctuation, !c.isSymbol else { return false }
            var t = String.UnicodeScalarView()
            t.append("a"); t.append(u); t.append("0"); t.append(u); t.append(u); t.append("a")
            return String(t).count == 6
        }

        /// The first four usable characters of `pool` neither in `text` nor
        /// `excluded`. `exhausted`: there were not four, so some come from
        /// `excluded` (and outside text holding them is scrubbed) or, past
        /// that, from `text` itself (scrubbed as well).
        static func choose(for text: String, excluding excluded: ScalarSet, pool: [ClosedRange<UInt32>] = Marks.pool) -> (marks: Marks, exhausted: Bool) {
            // Fast path, one scan: none of the standard marks in the text.
            if excluded.isEmpty, pool == Marks.pool, !text.unicodeScalars.contains(where: { $0.value &- 0xE000 < 4 }) {
                return (.standard, false)
            }
            var used = ScalarSet()
            for u in text.unicodeScalars where u.value >= lowest { used.insert(u.value) }
            var picked: [UInt32] = []
            func pick(_ ok: (UInt32) -> Bool) {
                for r in pool {
                    for v in r where ok(v) && !picked.contains(v) && usable(v) {
                        picked.append(v)
                        if picked.count == 4 { return }
                    }
                }
            }
            pick { !used.contains($0) && !excluded.contains($0) }
            let exhausted = picked.count < 4
            if exhausted { pick { !used.contains($0) } }
            if picked.count < 4 { pick { _ in true } }
            precondition(picked.count == 4, "a pool of at least four characters")
            let u = picked.map { Unicode.Scalar($0)! }
            return (Marks(open: u[0], close: u[1], brk: u[2], dollar: u[3]), exhausted)
        }
    }

    /// A set of Unicode scalar values: a bitmap of all of them (136 KB),
    /// allocated on the first insert.
    struct ScalarSet: ExpressibleByArrayLiteral {
        private var words: [UInt64] = []
        init() {}
        init(arrayLiteral values: UInt32...) { for v in values { insert(v) } }
        var isEmpty: Bool { words.isEmpty }
        func contains(_ v: UInt32) -> Bool {
            !words.isEmpty && v < 0x110000 && words[Int(v >> 6)] & (1 << UInt64(v & 63)) != 0
        }
        /// True if `v` was not in the set.
        @discardableResult mutating func insert(_ v: UInt32) -> Bool {
            guard v < 0x110000 else { return false }
            if words.isEmpty { words = Array(repeating: 0, count: 0x110000 / 64) }
            let bit: UInt64 = 1 << UInt64(v & 63), k = Int(v >> 6)
            defer { words[k] |= bit }
            return words[k] & bit == 0
        }
    }

    /// What a render and its embedded notes share: whether outside text
    /// collided with the marks, and all the outside text read (the render
    /// starts again without its characters), or, with `scrub`, no restart:
    /// such characters become U+FFFD instead.
    final class MarkState {
        let scrub: Bool
        var collided = false
        var seen: [String] = []
        init(scrub: Bool) { self.scrub = scrub }
    }

    /// Text that did not come from this render's source (an embedded note,
    /// a vault path or file name) on its way into held HTML or the output:
    /// if it has a mark, the render is redone (see `render`), or, as a last
    /// resort, the mark becomes U+FFFD. Otherwise it is returned unchanged.
    /// Scans only `s`, never the document.
    func external(_ s: String) -> String {
        guard let state, !state.scrub else {
            guard s.unicodeScalars.contains(where: marks.contains) else { return s }
            var out = String.UnicodeScalarView()
            for u in s.unicodeScalars { out.append(marks.contains(u) ? "\u{FFFD}" : u) }
            return String(out)
        }
        // Kept (not copied) so that a restart excludes every character of
        // all of it, not just of the text that collided.
        state.seen.append(s)
        if s.unicodeScalars.contains(where: marks.contains) { state.collided = true }
        return s
    }

    /// Inline Markdown → HTML. 1: code spans, autolinks, raw inline tags,
    /// bare URLs and escapes are lifted out into placeholders, so nothing
    /// inside them is reinterpreted. 2: links and images (inline,
    /// reference and footnote) become placeholders too, their labels
    /// rendered on their own. 3: emphasis, strong and strikethrough by
    /// CommonMark's delimiter-run rules, text HTML-escaped. 4: the
    /// placeholders are put back.
    func inline(_ text: String) -> String {
        var held: [String] = []
        let s = liftCode(Array(text), &held)
        let linked = links(s, &held, allowLinks: true)
        let marked = options.obsidian ? highlights(linked, &held) : linked
        return restore(emphasis(marked), held, below: held.count)
    }

    private func hold(_ html: String, _ held: inout [String]) -> [Character] {
        held.append(html)
        return [openMark] + Array(String(held.count - 1)) + [closeMark]
    }

    /// Puts the held HTML back (break marks as <br>). Only a well-formed
    /// placeholder of a hold before `below` is read, so the recursion ends
    /// whatever the text (the marks are not in it, but this does not rely on that).
    private func restore(_ s: String, _ held: [String], below: Int) -> String {
        let u = s.unicodeScalars
        let open = marks.open, close = marks.close, brk = marks.brk
        guard u.contains(where: { $0 == open || $0 == brk }) else { return s }
        var out = String.UnicodeScalarView()
        var i = u.startIndex
        while i < u.endIndex {
            let ch = u[i]
            i = u.index(after: i)
            if ch == brk { out.append(contentsOf: "<br>".unicodeScalars); continue }
            guard ch == open else { out.append(ch); continue }
            var j = i
            var k = 0, digits = 0
            while j < u.endIndex, digits < 10, u[j].value >= 48, u[j].value <= 57 {
                k = k * 10 + Int(u[j].value - 48)
                digits += 1
                j = u.index(after: j)
            }
            guard digits > 0, j < u.endIndex, u[j] == close, k < below else { out.append(ch); continue }
            i = u.index(after: j)
            out.append(contentsOf: restore(held[k], held, below: k).unicodeScalars)
        }
        return String(out)
    }

    private static let escapable: Set<Character> = Set("\\`*_{}[]()#+-.!|~<>\"'")

    /// Phase 1.
    private func liftCode(_ chars: [Character], _ held: inout [String]) -> [Character] {
        var s: [Character] = []
        s.reserveCapacity(chars.count)
        var i = 0
        let n = chars.count
        let hasLT = chars.contains("<")
        let nextGT = hasLT ? Self.nextIndex(of: ">", in: chars) : []
        let nextLT = hasLT ? Self.nextIndex(of: "<", in: chars) : []
        let dollars = options.math && chars.contains("$") ? MathDelimiters(chars) : nil
        while i < n {
            let c = chars[i]
            if let dollars {
                if c == "\\", i + 1 < n, chars[i + 1] == "$" {
                    // Kept as two characters, the dollar marked: emphasis
                    // around it reads as it would without Options.math.
                    s += ["\\", dollarMark]
                    escapedDollar = true
                    i += 2
                    continue
                }
                if c == "$" {
                    if let (close, width) = dollars.closing(from: i) {
                        let tex = String(chars[(i + width)..<close]).trimmingCharacters(in: .whitespacesAndNewlines)
                        let kind = width == 2 ? "math-display" : "math-inline"
                        s += hold("<span class=\"math \(kind)\">\(escape(tex))</span>", &held)
                        mathSeen = true
                        i = close + width
                    } else {
                        // A `$$` that doesn't close is two dollars, not an opener and a closer.
                        let run = i + 1 < n && chars[i + 1] == "$" ? 2 : 1
                        s += Array(repeating: "$", count: run)
                        i += run
                    }
                    continue
                }
            }
            if c == "\\", i + 1 < n, Self.escapable.contains(chars[i + 1]) {
                s += hold(escape(String(chars[i + 1])), &held)
                i += 2
                continue
            }
            if c == "`" {
                var run = 0
                while i + run < n, chars[i + run] == "`" { run += 1 }
                var j = i + run
                var found: Int?
                while j < n {
                    if chars[j] == "`" {
                        var r = 0
                        while j + r < n, chars[j + r] == "`" { r += 1 }
                        if r == run { found = j; break }
                        j += r
                    } else {
                        j += 1
                    }
                }
                if let close = found {
                    var code = String(chars[(i + run)..<close]).replacingOccurrences(of: "\n", with: " ")
                    if code.hasPrefix(" "), code.hasSuffix(" "), code.count > 2 { code = String(code.dropFirst().dropLast()) }
                    s += hold("<code>\(escape(code))</code>", &held)
                    i = close + run
                } else {
                    s += Array(repeating: "`", count: run)
                    i += run
                }
                continue
            }
            // A tag or autolink never holds another `<`: the next `>` counts
            // only before the next `<`, so a run of `<` is linear.
            if c == "<", let close = nextGT[i + 1], (nextLT[i + 1] ?? Int.max) > close {
                let inner = String(chars[(i + 1)..<close])
                // Not an autolink when it is a link's or image's <…>
                // destination (`[Manual](<https://…>)`): that stays text for
                // linkDestination (astra-34).
                if inner.hasPrefix("http://") || inner.hasPrefix("https://") || inner.hasPrefix("mailto:"), !inner.contains(" "),
                   !Self.opensLinkDestination(chars, before: i) {
                    let href = escape(safeURL(inner))
                    s += hold("<a href=\"\(href)\">\(escape(inner))</a>", &held)
                    i = close + 1
                    continue
                }
                // Nor is a file name with a space there a tag (`![B](<my images/b.png>)`).
                if !(Self.opensLinkDestination(chars, before: i) && Self.endsLinkDestination(chars, after: close)),
                   inner.range(of: #"^/?[A-Za-z][A-Za-z0-9-]*(\s[^<>]*)?/?$"#, options: .regularExpression) != nil
                    || inner.hasPrefix("!--") {
                    s += hold("<\(inner)>", &held)
                    i = close + 1
                    continue
                }
            }
            // An Obsidian #tag: after a space or the start, letters, digits,
            // `_`, `-`, `/`, not all digits (`#1` is no tag).
            if c == "#", options.obsidian, i == 0 || chars[i - 1].isWhitespace {
                var j = i + 1
                while j < n, chars[j].isLetter || chars[j].isNumber || chars[j] == "_" || chars[j] == "-" || chars[j] == "/" { j += 1 }
                let tag = String(chars[(i + 1)..<j])
                if !tag.isEmpty, !tag.allSatisfy(\.isNumber) {
                    s += hold("<span class=\"tag\">#\(escape(tag))</span>", &held)
                    i = j
                    continue
                }
            }
            if c == "h", i + 8 < n, chars[i + 1] == "t", chars[i + 2] == "t", chars[i + 3] == "p",
               i == 0 || !(chars[i - 1].isLetter || chars[i - 1].isNumber || "\"'=/>([".contains(chars[i - 1])),
               // …nor the URL inside a destination written as brackets, like a link to <https://…> in parentheses (astra-34).
               !(i >= 2 && chars[i - 1] == "<" && Self.opensLinkDestination(chars, before: i - 1)),
               let end = bareURLEnd(chars, from: i) {
                let u = String(chars[i..<end])
                s += hold("<a href=\"\(escape(u))\">\(escape(u))</a>", &held)
                i = end
                continue
            }
            s.append(c)
            i += 1
        }
        return s
    }

    /// The end of a bare http(s) URL at `i`, as GitHub autolinks it.
    private func bareURLEnd(_ c: [Character], from i: Int) -> Int? {
        let head = String(c[i..<min(c.count, i + 8)])
        let skip = head.hasPrefix("https://") ? 8 : head.hasPrefix("http://") ? 7 : 0
        guard skip > 0 else { return nil }
        var j = i + skip
        while j < c.count, !c[j].isWhitespace, c[j] != "<", c[j] != openMark { j += 1 }
        // Not trailing punctuation, nor a closing paren without its opener.
        // Counted once, then kept up to date as the end moves back (a URL
        // followed by thousands of `)` was quadratic).
        let opens = c[i..<j].filter { $0 == "(" }.count
        var closes = c[i..<j].filter { $0 == ")" }.count
        while j > i + skip {
            let last = c[j - 1]
            if ".,:;\"'!?*_~".contains(last) { j -= 1; continue }
            if last == ")", closes > opens { closes -= 1; j -= 1; continue }
            break
        }
        return j > i + skip ? j : nil
    }

    /// Phase 2: `[text](url "title")`, `[text][ref]`, `[ref]`, `![alt](src)`
    /// and `[^note]`.
    private func links(_ s: [Character], _ held: inout [String], allowLinks: Bool) -> [Character] {
        guard s.contains("[") else { return s }
        var out: [Character] = []
        out.reserveCapacity(s.count)
        var i = 0
        let n = s.count
        // Linear on crafted input (security review 0.2.1): every `[`'s
        // matching `]` and the next `]` after each place are worked out in
        // one pass, not rescanned per `[`; link destinations share a scan
        // budget a real document never reaches (each scans only its own URL).
        let pairs = Self.bracketPairs(s)
        let nextClose = Self.nextIndex(of: "]", in: s)
        var budget = 4 * n + 65_536
        while i < n {
            let c = s[i]
            let isImage = c == "!" && i + 1 < n && s[i + 1] == "["
            guard c == "[" || isImage else { out.append(c); i += 1; continue }
            let open = isImage ? i + 1 : i
            // An Obsidian [[wikilink]] or ![[embed]]: `[[` whose inner
            // brackets close right before the outer ones, nothing nested.
            if options.obsidian, open + 1 < n, s[open + 1] == "[", let inner = pairs[open + 1], inner + 1 < n, s[inner + 1] == "]",
               pairs[open] == inner + 1, inner - open - 2 <= 999, inner > open + 2, !s[(open + 2)..<inner].contains("\n") {
                let body = String(s[(open + 2)..<inner])
                if let html = wikiLink(body, embed: isImage, &held) {
                    out += hold(html, &held)
                    i = inner + 2
                    continue
                }
                // An embed that isn't found (or can't be shown) stays as typed.
                if isImage {
                    out += Array("![[") + Array(body) + Array("]]")
                    i = inner + 2
                    continue
                }
            }
            // A footnote reference.
            if !isImage, open + 2 < n, s[open + 1] == "^", let close = nextClose[open + 2],
               !s[(open + 2)..<close].contains("["), let def = footnoteRef(String(s[(open + 2)..<close])) {
                out += hold(def, &held)
                i = close + 1
                continue
            }
            guard let close = pairs[open] else { out.append(c); i += 1; continue }
            // A reference label is at most 999 characters (CommonMark), so a
            // long bracketed span is never copied just to be looked up.
            let labelFits = close - open - 1 <= 999
            func labelText() -> String { String(s[(open + 1)..<close]) }
            var target: (url: String, title: String?)?
            var end = close + 1
            if close + 1 < n, s[close + 1] == "(", budget > 0,
               let d = linkDestination(s, from: close + 2, needsClose: true, budget: &budget) {
                target = (d.url, d.title)
                end = d.end
            } else if close + 1 < n, s[close + 1] == "[", close + 2 < n, let rclose = nextClose[close + 2] {
                if rclose - close - 2 <= 999, rclose == close + 2 ? labelFits : true {
                    let ref = String(s[(close + 2)..<rclose])
                    if let r = refs[Markdown.normalizeLabel(ref.isEmpty ? labelText() : ref)] { target = r; end = rclose + 1 }
                }
            } else if labelFits, !refs.isEmpty, let r = refs[Markdown.normalizeLabel(labelText())] {
                target = r
            }
            guard let target, isImage || allowLinks else { out.append(c); i += 1; continue }
            let label = Array(s[(open + 1)..<close])
            let title = target.title.map { " title=\"\(escape($0))\"" } ?? ""
            let url = escape(safeURL(target.url))
            // Labels hold images (a badge) in images in…: past
            // `maxNesting` levels the rest stays text, so crafted nesting
            // can't overflow the render thread's stack.
            linkDepth += 1
            let labelChars = linkDepth > Self.maxNesting ? label : links(label, &held, allowLinks: false)
            linkDepth -= 1
            if isImage {
                let alt = Self.stripTags(restore(emphasis(labelChars), held, below: held.count))
                out += hold("<img src=\"\(url)\" alt=\"\(alt)\"\(title)>", &held)
            } else {
                // The label may hold images (a badge), not other links.
                let inner = emphasis(labelChars)
                out += hold("<a href=\"\(url)\"\(title)>\(inner)</a>", &held)
            }
            i = end
        }
        return out
    }

    /// A wikilink's HTML (nil: leave the text as typed). `[[note]]`,
    /// `[[note|alias]]`, `[[note#Heading]]`, `[[note#^block]]`; with
    /// `embed`, `![[image.png]]`, `![[image.png|300]]` (width) and
    /// `![[note]]` / `![[note#Heading]]` quoted in place, one level deep.
    private func wikiLink(_ body: String, embed: Bool, _ held: inout [String]) -> String? {
        guard !body.contains("\n"), !body.contains(openMark) || !embed else { return nil }
        let bar = body.firstIndex(of: "|")
        let target = bar.map { String(body[..<$0]) } ?? body
        let alias = bar.map { String(body[body.index(after: $0)...]).trimmingCharacters(in: .whitespaces) }
        let (name, fragment) = WikiVault.split(target)
        let vault = options.vault
        let file = name.isEmpty ? nil : (embed ? (vault?.resolveImage(name) ?? vault?.resolve(name)) : vault?.resolve(name))
        let exporting = options.exportLinks
        func href(_ file: URL, heading: String? = nil) -> String? {
            // A folder or file name is outside text: it may hold a mark.
            guard exporting else { return WikiVault.href(file, heading: heading).map(external) }
            return vault.map { external(WikiVault.relativeHref(file, from: $0.documentFolder)) }
        }
        if embed {
            guard let vault, let file else { return nil }
            let ext = file.pathExtension.lowercased()
            if WikiVault.imageExtensions.contains(ext) {
                guard let src = href(file) else { return nil }
                var size = ""
                if let alias, let m = alias.wholeMatch(of: #/(\d{1,5})(?:x(\d{1,5}))?/#) {
                    size = " width=\"\(m.1)\""
                    if let h = m.2 { size += " height=\"\(h)\"" }
                }
                let alt = alias.flatMap { $0.wholeMatch(of: #/\d{1,5}(x\d{1,5})?/#) == nil ? $0 : nil } ?? external(file.lastPathComponent)
                return "<img class=\"embed\" src=\"\(escape(src))\" alt=\"\(escape(alt))\"\(size)>"
            }
            guard ext == "md" || ext == "markdown" else { return nil }
            let link = href(file, heading: fragment).map { " href=\"\(escape($0))\"" } ?? ""
            let label = escape(name + (fragment.flatMap { $0.hasPrefix("^") ? nil : " › " + $0 } ?? ""))
            // Inside an embedded note, or too big: a link, not a second copy.
            guard options.embedDepth == 0, let text = vault.embedText(file, fragment: fragment) else {
                return "<a class=\"wikilink\"\(link)>\(label)</a>"
            }
            var sub = options
            sub.embedDepth += 1
            // With this render's marks and state: a note holding one of the
            // marks restarts the render (`external`); one that does not comes
            // back with no mark in its HTML, so nothing here misreads it.
            let body = MarkdownRenderer(options: sub, marks: marks, state: state ?? MarkState(scrub: true), pool: pool).render(text)
            return "<blockquote class=\"embed\"><p class=\"embed-title\"><a class=\"wikilink\"\(link)>\(label)</a></p>\n\(body)</blockquote>"
        }
        let shown = alias.flatMap { $0.isEmpty ? nil : $0 } ?? (fragment.map { name.isEmpty ? $0 : name + " › " + $0 } ?? name)
        guard !shown.isEmpty else { return nil }
        let text = emphasis(Array(shown))
        if let file, let href = href(file, heading: fragment) {
            return "<a class=\"wikilink\" href=\"\(escape(href))\">\(text)</a>"
        }
        // Exported: no link to nowhere, just the words.
        if exporting { return text }
        return "<a class=\"wikilink is-unresolved\" title=\"\(escape(name)) (not found)\">\(text)</a>"
    }

    /// Obsidian `==highlight==` as `<mark>`: `==` not followed by a space,
    /// closed by the next `==` not after one.
    private func highlights(_ s: [Character], _ held: inout [String]) -> [Character] {
        guard s.count >= 5, s.contains("=") else { return s }
        var out: [Character] = []
        out.reserveCapacity(s.count)
        var i = 0
        let n = s.count
        while i < n {
            if s[i] == "=", i + 2 < n, s[i + 1] == "=", s[i + 2] != "=", !s[i + 2].isWhitespace {
                var j = i + 2
                var close: Int?
                while j + 1 < n {
                    if s[j] == "=", s[j + 1] == "=" {
                        if !s[j - 1].isWhitespace, j > i + 2 { close = j }
                        break
                    }
                    j += 1
                }
                if let close {
                    out += hold("<mark>" + emphasis(Array(s[(i + 2)..<close])) + "</mark>", &held)
                    i = close + 2
                    continue
                }
                // No closer from here on: the rest is plain.
                out += s[i...]
                return out
            }
            out.append(s[i])
            i += 1
        }
        return out
    }

    /// For each `[`, the `]` closing it (brackets nest), in one pass: the
    /// same answer as scanning on from each `[` and counting depth.
    static func bracketPairs(_ s: [Character]) -> [Int?] {
        var pairs = [Int?](repeating: nil, count: s.count)
        var stack: [Int] = []
        for (j, c) in s.enumerated() {
            if c == "[" { stack.append(j) } else if c == "]", let o = stack.popLast() { pairs[o] = j }
        }
        return pairs
    }

    /// For each place, the first index at or after it holding `c`.
    /// Where inline math closes, found in one pass (a line of `$a $b $c`
    /// that never closes stays linear). `$…$`: the opener has no space
    /// after it, the closer no space (or backslash) before it and no digit
    /// after it. `$$…$$`: any non-blank TeX between. Neither runs across
    /// a backtick, so a code span later on the line stays code
    /// ("$5 and `$x$`"). A `$…$` holding another unescaped `$` that could
    /// open math (no space after it) doesn't open: the later one does, so
    /// in "Costs $5 and $x$." the price stays text and `$x$` is the formula.
    struct MathDelimiters {
        let chars: [Character]
        /// The next `$` that may close `$…$`, the next unescaped `$$`, the
        /// next backtick, and the next unescaped `$` with no space after
        /// it (one that could open math), from each index.
        private var single: [Int?], double: [Int?], tick: [Int?], opener: [Int?]

        init(_ chars: [Character]) {
            self.chars = chars
            let n = chars.count
            single = [Int?](repeating: nil, count: n + 1)
            double = [Int?](repeating: nil, count: n + 1)
            tick = [Int?](repeating: nil, count: n + 1)
            opener = [Int?](repeating: nil, count: n + 1)
            var j = n - 1
            while j >= 0 {
                let isDollar = chars[j] == "$"
                let before: Character? = j > 0 ? chars[j - 1] : nil
                let after: Character? = j + 1 < n ? chars[j + 1] : nil
                let escaped = before == "\\"
                let closesSingle = isDollar && !escaped && before.map { !$0.isWhitespace } == true && after.map { !$0.isNumber } != false
                    && after != "$" && before != "$"
                single[j] = closesSingle ? j : single[j + 1]
                double[j] = isDollar && after == "$" && !escaped ? j : double[j + 1]
                tick[j] = chars[j] == "`" ? j : tick[j + 1]
                opener[j] = isDollar && !escaped && after.map { !$0.isWhitespace } == true ? j : opener[j + 1]
                j -= 1
            }
        }

        /// The closing delimiter's index and the delimiter's width (1 or 2)
        /// for math opening at `i`, or nil (no math here).
        func closing(from i: Int) -> (Int, Int)? {
            let n = chars.count
            if i + 1 < n, chars[i + 1] == "$" {
                guard i + 2 < n, let c = double[i + 2], (tick[i + 2] ?? n) > c,
                      chars[(i + 2)..<c].contains(where: { !$0.isWhitespace }) else { return nil }
                return (c, 2)
            }
            guard i + 1 < n, !chars[i + 1].isWhitespace, let c = single[i + 1], (tick[i + 1] ?? n) > c,
                  (opener[i + 1] ?? n) >= c else { return nil }
            return (c, 1)
        }
    }

    static func nextIndex(of c: Character, in s: [Character]) -> [Int?] {
        var next = [Int?](repeating: nil, count: s.count + 1)
        var j = s.count - 1
        while j >= 0 {
            next[j] = s[j] == c ? j : next[j + 1]
            j -= 1
        }
        return next
    }

    /// Whether the `<` at `i` opens a link destination: the `(` after a
    /// `]` (spaces or tabs allowed between the `(` and the `<`).
    static func opensLinkDestination(_ chars: [Character], before i: Int) -> Bool {
        var k = i - 1
        while k >= 0, chars[k] == " " || chars[k] == "\t" { k -= 1 }
        return k >= 1 && chars[k] == "(" && chars[k - 1] == "]"
    }

    /// Whether a bracketed destination can end with the `>` at `i`: its `)`
    /// or a title comes next (`[a](<b>bold</b>)` holds a tag).
    static func endsLinkDestination(_ chars: [Character], after i: Int) -> Bool {
        var k = i + 1
        while k < chars.count, chars[k] == " " || chars[k] == "\t" { k += 1 }
        guard k < chars.count else { return false }
        return chars[k] == ")" || k > i + 1 && (chars[k] == "\"" || chars[k] == "'" || chars[k] == "(")
    }

    /// A link destination and optional title starting at `from` (after the
    /// `(`); with `needsClose`, up to and including the `)`.
    /// `budget`: characters it may still scan; it stops (nil) when spent.
    func linkDestination(_ s: [Character], from: Int, needsClose: Bool) -> (url: String, title: String?, end: Int)? {
        var unlimited = Int.max
        return linkDestination(s, from: from, needsClose: needsClose, budget: &unlimited)
    }

    func linkDestination(_ s: [Character], from: Int, needsClose: Bool, budget: inout Int) -> (url: String, title: String?, end: Int)? {
        // Every scan stops at `n`: what is left of the budget past `from`.
        let n = budget >= s.count - from ? s.count : from + max(0, budget)
        var far = from
        defer { budget -= max(0, far - from) + 1 }
        func first(_ c: Character, after k: Int) -> Int? {
            var x = k
            while x < n, s[x] != c { x += 1 }
            far = max(far, x)
            return x < n ? x : nil
        }
        var j = from
        while j < n, s[j] == " " || s[j] == "\t" { j += 1 }
        var url = ""
        if j < n, s[j] == "<" {
            guard let close = first(">", after: j + 1) else { return nil }
            url = String(s[(j + 1)..<close])
            j = close + 1
        } else {
            var depth = 0
            while j < n, s[j] != " ", s[j] != "\t", s[j] != "\n" {
                if s[j] == "(" { depth += 1 } else if s[j] == ")" { if depth == 0 { break }; depth -= 1 }
                url.append(s[j])
                j += 1
            }
        }
        far = max(far, j)
        while j < n, s[j] == " " || s[j] == "\t" { j += 1 }
        var title: String?
        if j < n, s[j] == "\"" || s[j] == "'" || s[j] == "(" {
            let closer: Character = s[j] == "(" ? ")" : s[j]
            guard let close = first(closer, after: j + 1) else { return nil }
            title = String(s[(j + 1)..<close])
            j = close + 1
            while j < n, s[j] == " " || s[j] == "\t" { j += 1 }
        }
        far = max(far, j)
        if needsClose {
            guard j < n, s[j] == ")" else { return nil }
            j += 1
        }
        return (url, title, j)
    }

    /// `[^label]`: a numbered superscript link, if the note is defined.
    private func footnoteRef(_ label: String) -> String? {
        let key = Markdown.normalizeLabel(label)
        guard footnoteDefs[key] != nil else { return nil }
        let id = Markdown.slug(key)
        if probing { return "" }
        let number: Int
        if let k = footnoteNumber[key] { number = k } else {
            footnoteOrder.append(key)
            number = footnoteOrder.count
            footnoteNumber[key] = number
        }
        let count = footnoteRefs[key, default: 0] + 1
        footnoteRefs[key] = count
        let refID = count == 1 ? " id=\"fnref-\(id)\"" : ""
        return "<sup class=\"footnote-ref\"><a href=\"#fn-\(id)\"\(refID)>\(number)</a></sup>"
    }

    /// Set while working out a heading's anchor (no footnote numbers taken).
    private var probing = false

    /// Phase 3: `*em*`, `**strong**`, `~~del~~` by CommonMark's
    /// delimiter runs (left/right flanking, the rule of three, `_` not
    /// inside words), so `**bold *mix***` nests properly. Text is escaped.
    private func emphasis(_ s: [Character]) -> String {
        struct Node { var text: String; var delim: Character?; var count = 0; var orig = 0
                      var canOpen = false; var canClose = false; var active = true; var opens: [String] = []; var closes: [String] = [] }
        guard s.contains(where: { $0 == "*" || $0 == "_" || $0 == "~" }) else { return escape(String(s)) }
        var nodes: [Node] = []
        var text = ""
        func isSpace(_ c: Character?) -> Bool { c == nil || c!.isWhitespace }
        func isPunct(_ c: Character?) -> Bool {
            guard let c, c != openMark, c != closeMark else { return false }
            return c.isPunctuation || c.isSymbol || c == dollarMark
        }
        var i = 0
        let n = s.count
        while i < n {
            let c = s[i]
            guard c == "*" || c == "_" || c == "~" else { text.append(c); i += 1; continue }
            var j = i
            while j < n, s[j] == c { j += 1 }
            let run = j - i
            if c == "~", run > 2 { text += String(repeating: "~", count: run); i = j; continue }
            let before: Character? = i > 0 ? s[i - 1] : nil, after: Character? = j < n ? s[j] : nil
            let left = !isSpace(after) && (!isPunct(after) || isSpace(before) || isPunct(before))
            let right = !isSpace(before) && (!isPunct(before) || isSpace(after) || isPunct(after))
            var canOpen = left, canClose = right
            if c == "_" {
                canOpen = left && (!right || isPunct(before))
                canClose = right && (!left || isPunct(after))
            }
            if !text.isEmpty { nodes.append(Node(text: text)); text = "" }
            nodes.append(Node(text: "", delim: c, count: run, orig: run, canOpen: canOpen, canClose: canClose))
            i = j
        }
        if !text.isEmpty { nodes.append(Node(text: text)) }
        // Delimiters in order, as a linked list (prev) so a matched pair
        // drops the ones between it in O(1); `floor` is CommonMark's
        // "openers bottom": where an earlier search for a closer of the
        // same kind found nothing, the next one stops. Linear on crafted
        // input such as 20 000 `**a` (security review 0.2.1).
        let delims = nodes.indices.filter { nodes[$0].delim != nil }
        var prev = Array((-1)..<(delims.count - 1))
        var floor: [String: Int] = [:]
        var ci = 0
        while ci < delims.count {
            let closer = delims[ci]
            guard nodes[closer].canClose, nodes[closer].active, nodes[closer].count > 0 else { ci += 1; continue }
            let cn = nodes[closer]
            let key = "\(cn.delim!)\(cn.delim == "~" ? cn.orig : cn.orig % 3)\(cn.canOpen)"
            let bottom = floor[key] ?? 0
            var oi = prev[ci]
            var opener: Int?
            while oi >= bottom {
                let on = nodes[delims[oi]]
                if on.active, on.canOpen, on.delim == cn.delim, on.count > 0 {
                    if cn.delim == "~" {
                        if on.count == cn.count { opener = oi; break }
                    } else if !((on.canClose || cn.canOpen) && (on.orig + cn.orig) % 3 == 0 && !(on.orig % 3 == 0 && cn.orig % 3 == 0)) {
                        opener = oi; break
                    }
                }
                oi = prev[oi]
            }
            guard let found = opener else {
                floor[key] = ci
                ci += 1
                continue
            }
            let o = delims[found]
            let ch = nodes[closer].delim!
            let use = ch == "~" ? nodes[closer].count : (nodes[o].count >= 2 && nodes[closer].count >= 2 ? 2 : 1)
            let tag = ch == "~" ? "del" : use == 2 ? "strong" : "em"
            nodes[o].count -= use
            nodes[closer].count -= use
            nodes[o].opens.insert("<\(tag)>", at: 0)
            nodes[closer].closes.append("</\(tag)>")
            // Delimiters between the pair are plain text now.
            var k = prev[ci]
            while k > found { nodes[delims[k]].active = false; k = prev[k] }
            prev[ci] = found
            if nodes[o].count == 0 { nodes[o].active = false; prev[ci] = prev[found] }
            if nodes[closer].count == 0 {
                if ci + 1 < delims.count { prev[ci + 1] = prev[ci] }
                ci += 1
            }
        }
        var out = ""
        for node in nodes {
            if let d = node.delim {
                out += node.closes.joined() + String(repeating: d, count: node.count) + node.opens.joined()
            } else {
                out += escape(node.text)
            }
        }
        return out
    }

    /// No `javascript:` (or other script-capable) links in the preview.
    private func safeURL(_ url: String) -> String {
        let lower = url.lowercased().trimmingCharacters(in: .whitespaces)
        if lower.hasPrefix("javascript:") || lower.hasPrefix("vbscript:") || lower.hasPrefix("data:text/html") { return "#" }
        return url
    }
}

/// Cleans rendered HTML that leaves Cedric (security audit L4, M3). The
/// preview never runs page script (CSP and WebKit settings), but an
/// exported page or copied HTML is opened elsewhere, so raw HTML blocks'
/// `<script>`, `<iframe>`, `<object>`, `<embed>`, `on…=` handlers and
/// `javascript:` URLs are removed. For rich text, remote resources go too
/// (an `<img src="https://tracker/…">` must not phone home on copy).
public enum HTMLScrub {
    static func regex(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: [.caseInsensitive, .dotMatchesLineSeparators]) }
    nonisolated(unsafe) static let pairs = regex(#"<(script|iframe|object|embed|noscript)\b[^>]*>.*?</\1\s*>"#)
    nonisolated(unsafe) static let singles = regex(#"<(script|iframe|object|embed|frame|frameset|base)\b[^>]*/?>"#)
    nonisolated(unsafe) static let refresh = regex(#"<meta\b[^>]*http-equiv\s*=\s*["']?refresh[^>]*>"#)
    /// An `on…=` handler inside a tag: after whitespace, a `/` (`<svg/onload=…>`)
    /// or a closing quote (`<a href="x"onclick=…>`), as browsers read them.
    nonisolated(unsafe) static let handlers = regex(#"(?<=[\s/"'])on[a-z0-9_-]*\s*=\s*("[^"]*"|'[^']*'|[^\s>]*)"#)
    /// A `ping` attribute (hyperlink auditing: a tap on the link POSTs to
    /// each URL listed, out of sight), the whole attribute, after the same
    /// separators as `handlers` (`<a/ping=…>`, `<a href="x"ping=…>`).
    nonisolated(unsafe) static let ping = regex(#"(?<=[\s/"'])ping(?=[\s/>=]|$)(?:\s*=\s*("[^"]*"|'[^']*'|[^\s>]*))?"#)
    /// A URL attribute inside a tag, after whitespace, a `/` (`<a/href=…>`)
    /// or a closing quote, as browsers read them. Group 1 is everything up
    /// to the value, group 2 the value with its quotes.
    nonisolated(unsafe) static let urlAttr = regex(#"((?<=[\s/"'])(?:href|src|action|formaction|xlink:href)\s*=\s*)("[^"]*"|'[^']*'|[^\s>]*)"#)
    /// A remote URL attribute, after the same separators as `urlAttr`:
    /// whitespace (taken with the match), a `/` (`<img/src=…>`) or a
    /// closing quote (`<img alt=""src=…>`).
    nonisolated(unsafe) static let remoteAttr = regex(#"(?:\s|(?<=[/"']))(?:src|href|srcset|background|poster|data|xlink:href)\s*=\s*("\s*(?:https?:|ftp:|//)[^"]*"|'\s*(?:https?:|ftp:|//)[^']*'|(?:https?:|ftp:|//)[^\s>]*)"#)
    nonisolated(unsafe) static let links = regex(#"<link\b[^>]*>"#)
    /// A `rel` attribute (group 1 the value with its quotes).
    nonisolated(unsafe) static let relAttr = regex(#"(?<=[\s/"'])rel(?=[\s/>=]|$)(?:\s*=\s*("[^"]*"|'[^']*'|[^\s>]*))?"#)
    /// `rel` keywords that fetch ahead of a tap (or resolve a host).
    static let fetchingRel: Set<String> = ["prefetch", "preload", "prerender", "modulepreload", "preconnect", "dns-prefetch"]
    nonisolated(unsafe) static let remoteCSS = regex(#"(@import\s+)?url\(\s*["']?\s*(?:https?:|ftp:|//)[^)]*\)|@import\s+["']\s*(?:https?:|ftp:|//)[^"']*["']"#)

    static func replace(_ r: NSRegularExpression, in s: String, with t: String) -> String {
        r.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: t)
    }

    // MARK: Linear replacement
    //
    // The patterns below that need a closing part (`</script>`, a `>`, a
    // `)`) were quadratic on text that never closes them: tried at every `<script`
    // in turn, each failed attempt read to the end of the text. `replaceLinear`
    // finds each possible start with a cheap pattern, asks `feasible` (answered
    // from the text's positions of the closing parts, so exactly: the full
    // pattern matches there if and only if it says yes), and only then runs the
    // full pattern anchored at that start. A match is consumed, an infeasible
    // start costs nothing, so the whole pass is linear. The output is the same
    // as `replace(full, in:, with:)`, which the tests compare.

    /// Where each UTF-16 code unit `unit` is in `s`, ascending.
    static func positions(of unit: UInt16, in u: [UInt16]) -> [Int] {
        var out: [Int] = []
        for (i, c) in u.enumerated() where c == unit { out.append(i) }
        return out
    }

    /// The first element of the ascending `list` that is at least `x`.
    static func first(atLeast x: Int, in list: [Int]) -> Int? {
        var lo = 0, hi = list.count
        while lo < hi { let m = (lo + hi) / 2; if list[m] < x { lo = m + 1 } else { hi = m } }
        return lo < list.count ? list[lo] : nil
    }

    static func matchStarts(_ r: NSRegularExpression, in ns: NSString) -> [Int] {
        r.matches(in: ns as String, range: NSRange(location: 0, length: ns.length)).map(\.range.location)
    }

    #if DEBUG
    /// Counts the times `replaceLinear` runs a full pattern at a start (debug builds only). A start that
    /// `feasible` rejects costs none, so on text that never closes its tags the count stays near zero;
    /// code that tried the full pattern at every start would count one per start (quadratic reading).
    /// The escaped-CSS pass bumps it once per url-like token or `@import` string it rewrites.
    /// Task-local, so parallel tests cannot disturb each other.
    final class AttemptCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        func bump() { lock.lock(); n += 1; lock.unlock() }
        var count: Int { lock.lock(); defer { lock.unlock() }; return n }
    }
    @TaskLocal static var fullAttempts: AttemptCounter?
    #endif

    static func replaceLinear(_ full: NSRegularExpression, starts: NSRegularExpression, in s: String, with t: String,
                              feasible: (NSTextCheckingResult) -> Bool) -> String {
        let ns = NSString(string: s)
        let text = ns as String
        let n = ns.length
        var out = "", last = 0, pos = 0
        while pos < n, let c = starts.firstMatch(in: text, range: NSRange(location: pos, length: n - pos)) {
            let at = c.range.location
            var found: NSTextCheckingResult?
            if feasible(c) {
                #if DEBUG
                HTMLScrub.fullAttempts?.bump()
                #endif
                found = full.firstMatch(in: text, options: [.anchored], range: NSRange(location: at, length: n - at))
            }
            if let m = found, m.range.length > 0 {
                out += ns.substring(with: NSRange(location: last, length: at - last)) + t
                last = NSMaxRange(m.range)
                pos = last
            } else {
                pos = at + 1
            }
        }
        guard last > 0 else { return s }
        return out + ns.substring(from: last)
    }

    nonisolated(unsafe) static let rawStarts = regex(#"<(script|iframe|object|embed|noscript)\b"#)
    nonisolated(unsafe) static let singleStarts = regex(#"<(script|iframe|object|embed|frame|frameset|base)\b"#)
    nonisolated(unsafe) static let unterminatedStarts = regex(#"<(script|noscript)\b"#)
    nonisolated(unsafe) static let metaTagStarts = regex(#"<meta\b"#)
    nonisolated(unsafe) static let refreshAttr = regex(#"http-equiv\s*=\s*["']?refresh"#)
    nonisolated(unsafe) static let linkStarts = regex(#"<link\b"#)
    nonisolated(unsafe) static let remoteCSSStarts = regex(#"((?:@import\s+)?url\(\s*["']?\s*(?:https?:|ftp:|//))|(@import\s+["']\s*(?:https?:|ftp:|//))"#)

    /// `replace(r, in: s, with: t)` for a pattern of the form "<tag name>`[^>]*>`":
    /// it matches at a start if and only if a `>` follows the name.
    static func replaceTags(_ r: NSRegularExpression, starts: NSRegularExpression, in s: String, with t: String) -> String {
        let lastGT = s.utf16.lastIndex(of: 0x3E).map { s.utf16.distance(from: s.utf16.startIndex, to: $0) } ?? -1
        return replaceLinear(r, starts: starts, in: s, with: t) { NSMaxRange($0.range) <= lastGT }
    }

    /// `pairs`: an element with its closing tag.
    static func removePairs(_ s: String) -> String {
        let ns = NSString(string: s)
        let u = Array(s.utf16)
        let gts = positions(of: 0x3E, in: u)
        var closes: [String: [Int]] = [:]
        return replaceLinear(pairs, starts: rawStarts, in: s, with: "") { c in
            guard let gt = first(atLeast: NSMaxRange(c.range), in: gts) else { return false }
            let name = asciiLowercased(ns.substring(with: c.range(at: 1)))
            guard ["script", "iframe", "object", "embed", "noscript"].contains(name) else { return true } // a case-folded spelling: let the pattern decide
            if closes[name] == nil { closes[name] = matchStarts(regex(#"</"# + name + #"\s*>"#), in: ns) }
            return first(atLeast: gt + 1, in: closes[name]!) != nil
        }
    }

    /// `refresh`: a `<meta>` whose `http-equiv` is a refresh.
    static func removeRefresh(_ s: String) -> String {
        let ns = NSString(string: s)
        let u = Array(s.utf16)
        let gts = positions(of: 0x3E, in: u)
        let attrs = matchStarts(refreshAttr, in: ns)
        return replaceLinear(refresh, starts: metaTagStarts, in: s, with: "") { c in
            let e = NSMaxRange(c.range)
            guard let gt = first(atLeast: e, in: gts), let h = first(atLeast: e, in: attrs) else { return false }
            return h < gt
        }
    }

    /// `remoteCSS`: a remote `url(…)` or `@import`.
    static func removeRemoteCSS(_ s: String, with t: String) -> String {
        let u = Array(s.utf16)
        let lastParen = u.lastIndex(of: 0x29) ?? -1
        let lastQuote = u.lastIndex { $0 == 0x22 || $0 == 0x27 } ?? -1
        return replaceLinear(remoteCSS, starts: remoteCSSStarts, in: s, with: t) { c in
            // `url(` form: a `)` after the scheme; `@import "` form: a closing quote after it.
            c.range(at: 1).location != NSNotFound ? NSMaxRange(c.range) <= lastParen : NSMaxRange(c.range) <= lastQuote
        }
    }

    // MARK: Escaped CSS url (Network off)
    //
    // `remoteCSS` matches a literal `url(` only. Each style context is read on
    // its own: a `style` attribute's value, any other attribute's value, or a
    // `<style>` body (the HTML parser's attribute rules, `scanAttributes`).
    // Nothing is read across a context end, so an unterminated `url(` or string
    // stops at the attribute's closing quote, or at the end of the body.
    //
    // Without a character reference: a context that contains `\` (U+005C) loses
    // every url-like token and every `@import` string, each replaced by `none`.
    // Escapes are not decoded: any one CSS escape stands in for a letter, so an
    // escape that is really some other character (`\41rl(` is `Arl`) is
    // neutralized too. A context with no `\` stays as `removeRemoteCSS` left it
    // (a local or `data:` `url(` is kept), except that `@import`, a CSS comment
    // and a string are one token: `@import/**/"x"` is replaced.
    //
    // With a character reference (`neutralizeStyleContext`, `style` attribute
    // and `<style>` body only): there is no offset arithmetic. The browser
    // decodes references in an attribute (and in SVG's `<style>`) before CSS
    // sees the text, so the rule is whole-context and fails closed.
    //   1. A `\` (literal, or a reference that decodes to one) plus any other
    //      character reference: the whole CSS goes. The `style` attribute is
    //      removed; the `<style>` body is emptied.
    //   2. Otherwise the decoded copy is scanned for a remote `url(` or
    //      `@import` string, escaped or not. A hit drops the whole CSS the same
    //      way. The copy is only read, never written back, so an unrelated
    //      `&#92;` in the same tag stays as written.
    //   3. No hit: the context comes back untouched (a harmless `&#92;` stays).
    // Last, for every style context: a function that loads a bare string
    // (`image-set("…")`), or a remote URL no pattern saw, drops the whole CSS
    // (`stillFetches`).
    // Other attributes are never rewritten from a decoded copy.
    //
    // No new regex. A string-aware argument plus an escape skip does not stay
    // one linear pattern. The scan tries a token only at `@`, `u`, `U`, or
    // `\`, so a longer ident that merely ends in `url` is still taken. A miss
    // at `u`, `U`, or `\` reads at most three pieces. A miss at `@` reads the
    // six `import` letters and, only when those match, the spaces and closed
    // comments after them; the scan resumes after those, so they are not read
    // again. One escape is a slash, up to six hex digits, and one whitespace
    // (CR LF counts as one). A hit is consumed, and the scan resumes after it.
    // `removeRemoteCSS` runs first, so a `\` that lived only inside a remote
    // token it already replaced does not by itself put the context into this pass.

    /// Hex digit, ASCII only.
    private static func isHexDigit(_ c: UInt16) -> Bool {
        (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x46) || (c >= 0x61 && c <= 0x66)
    }

    /// End index of one CSS escape starting at `i` (`\`), or nil when those
    /// units are not an escape. A hex escape is 1 to 6 hex digits and one
    /// optional whitespace; CR LF counts as that one whitespace, the way CSS
    /// preprocessing collapses it. Any other character that is not a newline
    /// is the backslash plus that one character. U+000A is a newline, and so
    /// are CR and FF, which preprocessing would already have turned into one.
    /// The decoded scalar is not read.
    private static func cssEscapeEnd(_ u: [UInt16], _ i: Int) -> Int? {
        let n = u.count
        guard i + 1 < n, u[i] == 0x5C else { return nil }
        let next = u[i + 1]
        if next == 0x0A || next == 0x0D || next == 0x0C { return nil }
        if isHexDigit(next) {
            var j = i + 2
            var digits = 1
            while digits < 6, j < n, isHexDigit(u[j]) { j += 1; digits += 1 }
            if j + 1 < n, u[j] == 0x0D, u[j + 1] == 0x0A { j += 2 }
            else if j < n, isHTMLSpace(u[j]) { j += 1 }
            return j
        }
        return i + 2
    }

    /// One ident piece for `lower` (ASCII): that letter in either case, or
    /// any one CSS escape. The escape is not checked against `lower`.
    private static func identPieceEnd(_ u: [UInt16], _ i: Int, _ lower: UInt16) -> Int? {
        if i < u.count {
            let c = u[i]
            if c == lower || c == lower - 0x20 { return i + 1 }
        }
        return cssEscapeEnd(u, i)
    }

    /// Index just after the `(` of a url-like token (`u` `r` `l`, each a
    /// letter or one escape), or nil. The `(` is the next unit: a space
    /// there ends the ident (CSS Syntax §4.3.3). Whitespace that ends a hex
    /// escape is part of that escape, not a gap before the `(`.
    private static func urlLikeEnd(_ u: [UInt16], _ i: Int) -> Int? {
        guard let a = identPieceEnd(u, i, 0x75),
              let b = identPieceEnd(u, a, 0x72),
              let c = identPieceEnd(u, b, 0x6C),
              c < u.count, u[c] == 0x28 else { return nil }
        return c + 1
    }

    /// Literal `import`, ASCII case only. Escapes do not count: `@\69mport url(`
    /// is not this prefix (the url-like token is found on its own).
    private static func literalImportEnd(_ u: [UInt16], _ i: Int) -> Int? {
        let letters: [UInt16] = [0x69, 0x6D, 0x70, 0x6F, 0x72, 0x74]
        var j = i
        for letter in letters {
            guard j < u.count else { return nil }
            let c = u[j]
            guard c == letter || c == letter - 0x20 else { return nil }
            j += 1
        }
        return j
    }

    /// `import` with each letter a literal or any CSS escape (not decoded).
    private static func escapedImportEnd(_ u: [UInt16], _ i: Int) -> Int? {
        let letters: [UInt16] = [0x69, 0x6D, 0x70, 0x6F, 0x72, 0x74]
        var j = i
        for letter in letters {
            guard let next = identPieceEnd(u, j, letter) else { return nil }
            j = next
        }
        return j
    }

    private static func skipHTMLSpaces(_ u: [UInt16], _ i: Int) -> Int {
        var j = i
        while j < u.count, isHTMLSpace(u[j]) { j += 1 }
        return j
    }

    /// Literal `@import`, one or more HTML spaces, then a url-like token.
    /// Returns the index just after that `(`. No space means the at-keyword
    /// is longer than `import` (`@importurl` is not `@import`).
    private static func importURLEnd(_ u: [UInt16], _ i: Int) -> Int? {
        guard i < u.count, u[i] == 0x40, let word = literalImportEnd(u, i + 1) else { return nil }
        guard word < u.count, isHTMLSpace(u[word]) else { return nil }
        return urlLikeEnd(u, skipHTMLSpaces(u, word))
    }

    /// `@import` (each letter a literal or any escape), then any run of HTML
    /// spaces and CSS comments, then `"` or `'`. Zero spaces is a real at-keyword
    /// plus a string (`@import"file"`), and so is `@import/**/"file"`.
    ///
    /// `quote` is the string's opening quote. `skipTo` is where the scan resumes
    /// when this is not an `@import` string: past the spaces and the closed
    /// comments (a closed comment holds no token). `sawComment` is whether a
    /// comment came before the string. `open` is a comment that never closes:
    /// a browser reads the rest of the context as comment; fail closed, the
    /// caller replaces `@import` through the end of the context.
    private static func importQuoteIndex(_ u: [UInt16], _ i: Int)
        -> (quote: Int?, skipTo: Int, sawComment: Bool, open: Bool)? {
        let n = u.count
        guard i < n, u[i] == 0x40, let word = escapedImportEnd(u, i + 1) else { return nil }
        var j = word
        var saw = false
        scan: while j < n {
            if isHTMLSpace(u[j]) { j += 1; continue }
            guard u[j] == 0x2F, j + 1 < n, u[j + 1] == 0x2A else { break }
            saw = true
            j += 2
            while j + 1 < n {
                if u[j] == 0x2A, u[j + 1] == 0x2F { j += 2; continue scan }
                j += 1
            }
            return (nil, n, true, true)
        }
        if j < n, u[j] == 0x22 || u[j] == 0x27 { return (j, j, saw, false) }
        return (nil, j, saw, false)
    }

    /// A `\` that is not an escape: move past it, and past one newline when
    /// that is what follows (CR LF as one). A trailing `\` moves one unit.
    private static func skipBrokenEscape(_ u: [UInt16], _ i: Int) -> Int {
        let j = i + 1
        let n = u.count
        if j + 1 < n, u[j] == 0x0D, u[j + 1] == 0x0A { return j + 2 }
        if j < n, u[j] == 0x0A || u[j] == 0x0D || u[j] == 0x0C { return j + 1 }
        return j
    }

    /// Index just after the quote that closes the string opened at `q`, or
    /// nil when it never closes. An escape is skipped, so `\"` is not the end.
    private static func cssStringEnd(_ u: [UInt16], _ q: Int) -> Int? {
        let n = u.count
        guard q < n else { return nil }
        let quote = u[q]
        var j = q + 1
        while j < n {
            if u[j] == quote { return j + 1 }
            if u[j] == 0x5C {
                let next = cssEscapeEnd(u, j).flatMap { $0 > j ? $0 : nil } ?? skipBrokenEscape(u, j)
                j = next > j ? next : j + 1
                continue
            }
            j += 1
        }
        return nil
    }

    /// Index just after the `)` that closes the url token whose argument
    /// starts at `i`, or `n` when it never closes. A browser reads an
    /// unterminated token through the end of the style context. A `)` inside
    /// a quoted argument does not close it, and neither does `\)`.
    private static func urlArgumentEnd(_ u: [UInt16], _ i: Int) -> Int {
        let n = u.count
        var j = i
        while j < n {
            let c = u[j]
            if c == 0x29 { return j + 1 }
            if c == 0x22 || c == 0x27 {
                guard let e = cssStringEnd(u, j) else { return n }
                j = e
                continue
            }
            if c == 0x5C {
                let next = cssEscapeEnd(u, j).flatMap { $0 > j ? $0 : nil } ?? skipBrokenEscape(u, j)
                j = next > j ? next : j + 1
                continue
            }
            j += 1
        }
        return n
    }

    /// What the scan does at `i`: replace through `end` (`replace`), or skip to
    /// `end` without replacing (a closed comment after a bare `@import`), or
    /// nothing (nil). A quoted `@import` is tried before `@import` plus a url,
    /// so `@import "url(…)"` is one string. An unterminated quote, `(` or
    /// comment runs to the end of `u`.
    ///
    /// `commentsOnly` is the mode for a context with no `\`: only `@import`,
    /// a comment and a string are taken (the string is the one the base
    /// pattern cannot see), and a url-like token is never replaced.
    private static func escapedCSSTokenEnd(_ u: [UInt16], _ i: Int, commentsOnly: Bool) -> (end: Int, replace: Bool)? {
        let n = u.count
        guard i < n else { return nil }
        let c = u[i]
        if c == 0x40 {
            if let q = importQuoteIndex(u, i) {
                if q.open { return (n, true) }
                if let quote = q.quote {
                    if commentsOnly, !q.sawComment { return nil }
                    return (cssStringEnd(u, quote) ?? n, true)
                }
                if !commentsOnly, let afterParen = importURLEnd(u, i) { return (urlArgumentEnd(u, afterParen), true) }
                if q.skipTo > i + 1 { return (q.skipTo, false) }
                return nil
            }
            if !commentsOnly, let afterParen = importURLEnd(u, i) { return (urlArgumentEnd(u, afterParen), true) }
            return nil
        }
        if !commentsOnly, c == 0x75 || c == 0x55 || c == 0x5C, let afterParen = urlLikeEnd(u, i) {
            return (urlArgumentEnd(u, afterParen), true)
        }
        return nil
    }

    /// Replace every url-like token and every `@import` string in one style
    /// context that contains `\` (or, with no `\`, an `@import` string that
    /// follows a comment). Nothing replaced: `context` itself comes back.
    private static func neutralizeEscapedCSSContext(_ context: String) -> String {
        let hasBackslash = context.contains("\\")
        guard hasBackslash || context.contains("/*") else { return context }
        let ns = context as NSString
        let u = Array(context.utf16)
        let n = u.count
        var out = ""
        var last = 0
        var i = 0
        var replaced = false
        while i < n {
            if let t = escapedCSSTokenEnd(u, i, commentsOnly: !hasBackslash), t.end > i {
                if t.replace {
                    #if DEBUG
                    HTMLScrub.fullAttempts?.bump()
                    #endif
                    out += ns.substring(with: NSRange(location: last, length: i - last))
                    out += "none"
                    last = t.end
                    replaced = true
                }
                i = t.end
            } else {
                i += 1
            }
        }
        guard replaced else { return context }
        return out + ns.substring(from: last)
    }

    /// One `style` attribute value or `<style>` body, with the rule in the
    /// section comment. Returns the text to keep, or nil: drop the whole CSS.
    private static func neutralizeStyleContext(_ css: String) -> String? {
        guard let kept = neutralizeStyleTokens(css), !stillFetches(kept) else { return nil }
        return kept
    }

    /// The CSS functions besides `url()` that load a bare string (or a string from a variable). Matched as the end
    /// of a name, so `-webkit-image-set(` counts.
    private static let fetchingFunctions = ["image-set(", "image(", "cross-fade(", "src(", "filter("]

    /// The last check on one style context, after every token rule: does its text, as written or with its character
    /// references decoded, and with its CSS escapes decoded, still name a function that loads a bare string, or a
    /// remote `url(` or `@import` the patterns can't see (a tab inside the scheme)? It fails closed: an
    /// `image-set()` of local pictures goes too, as its string may come from a variable set somewhere else.
    private static func stillFetches(_ css: String) -> Bool {
        guard css.contains("(") || css.contains("&") || css.contains("@") || css.contains("\\") else { return false }
        let decoded = decodeCharacterReferences(css)
        return namesFetch(css) || (decoded != css && namesFetch(decoded))
    }

    private static func namesFetch(_ css: String) -> Bool {
        let text = asciiLowercased(cssUnescaped(css))
        if fetchingFunctions.contains(where: { text.range(of: $0, options: .literal) != nil }) { return true }
        for opener in ["url(", "@import"] {
            var from = text.startIndex
            while let hit = text.range(of: opener, options: .literal, range: from..<text.endIndex) {
                from = hit.upperBound
                let argument = text.unicodeScalars[hit.upperBound...].drop { $0.value <= 0x20 }
                let quoted = argument.first == "\"" || argument.first == "'"
                if opener == "@import", !quoted { continue }
                if isRemoteURL(quoted ? argument.dropFirst() : argument) { return true }
            }
        }
        return false
    }

    /// `css` with every CSS escape decoded; an escaped `(` is part of a name and opens no function, so it becomes
    /// U+FFFD. A `\` before a newline (a line continued inside a string) goes with it.
    private static func cssUnescaped(_ css: String) -> String {
        guard css.contains("\\") else { return css }
        let u = Array(css.utf16)
        var out: [UInt16] = []
        out.reserveCapacity(u.count)
        var i = 0
        while i < u.count {
            guard u[i] == 0x5C else { out.append(u[i]); i += 1; continue }
            guard let end = cssEscapeEnd(u, i) else { i = skipBrokenEscape(u, i); continue }
            if isHexDigit(u[i + 1]) {
                let digits = String(decoding: u[(i + 1)..<end].prefix(while: isHexDigit), as: UTF16.self)
                let scalar = UInt32(digits, radix: 16).flatMap(Unicode.Scalar.init) ?? "\u{FFFD}"
                out += String(scalar == "(" ? "\u{FFFD}" : scalar).utf16
            } else {
                out.append(u[i + 1] == 0x28 ? 0xFFFD : u[i + 1])
            }
            i = end
        }
        return String(decoding: out, as: UTF16.self)
    }

    /// Markup inside a `<style>` body: a tag, an end tag, a comment, CDATA or a processing instruction.
    private nonisolated(unsafe) static let markup = regex("<[a-z/!?]")

    /// The body of a `<style>` after an `<svg` or `<math` with no markup in it, or nil: empty the body. An HTML style is raw text, but in an SVG one
    /// a comment, CDATA or an element can hide its `</style>`, and splits the text the browser joins again. The
    /// signs around a comment or CDATA are taken off, so their text is read as CSS and the first `</style>` ends
    /// the body for a browser as well (CSS ignores `<!--` and `-->`). Any other markup: nil.
    private static func withoutMarkup(_ body: String) -> String? {
        guard body.contains("<") else { return body }
        var s = body
        for sign in ["<!--", "-->", "<![CDATA[", "]]>"] { s = s.replacingOccurrences(of: sign, with: "", options: .literal) }
        return markup.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) == nil ? s : nil
    }

    /// The token rules of the section comment, for `neutralizeStyleContext`.
    private static func neutralizeStyleTokens(_ css: String) -> String? {
        let ns = css as NSString
        let refs = characterReference.matches(in: css, range: NSRange(location: 0, length: ns.length))
        guard !refs.isEmpty else { return neutralizeEscapedCSSContext(css) }
        var otherReference = false
        for m in refs where decodeCharacterReferences(ns.substring(with: m.range)) != "\\" {
            otherReference = true
            break
        }
        let decoded = decodeCharacterReferences(css)
        var drop = otherReference && decoded.contains("\\")
        if !drop { drop = removeRemoteCSS(decoded, with: "none") != decoded || neutralizeEscapedCSSContext(decoded) != decoded }
        guard drop else { return css }
        #if DEBUG
        HTMLScrub.fullAttempts?.bump()
        #endif
        return nil
    }

    /// SVG attributes whose value is CSS that can load a picture.
    private static let cssAttributes: Set<String> = ["cursor", "fill", "stroke", "filter", "mask", "mask-image", "clip-path",
                                                     "marker", "marker-start", "marker-mid", "marker-end"]

    private static func mayHoldCSS(_ s: String) -> Bool {
        s.contains("(") || s.contains("\\") || s.contains("&") || s.contains("/*") || s.contains("@")
    }

    /// One start tag (or a `<style>` tag plus its body) with each of its CSS
    /// contexts scrubbed: every attribute value is a context of its own (only
    /// `style` is read with its references), and so is the body. A dropped
    /// `style` attribute is cut from its name through its closing quote; a
    /// dropped body is emptied. Then the whole tag is scanned once more by the
    /// no-reference rule, for text outside every value.
    private static func neutralizeStyleChunk(_ chunk: String, name: String, foreign: Bool) -> String {
        guard name == "style" || mayHoldCSS(chunk) else { return chunk }
        let u = Array(chunk.utf16)
        func text(_ a: Int, _ b: Int) -> String { String(decoding: u[a..<b], as: UTF16.self) }
        var j = 2
        while j < u.count, !isHTMLSpace(u[j]), u[j] != 0x2F, u[j] != 0x3E { j += 1 }
        var edits: [(from: Int, to: Int, with: String)] = []
        let end = scanAttributes(u, from: j) { span in
            guard span.valueEnd > span.valueStart else { return }
            let value = text(span.valueStart, span.valueEnd)
            guard mayHoldCSS(value) else { return }
            let attribute = asciiLowercased(text(span.nameStart, span.nameEnd))
            let kept: String?
            if attribute == "style" {
                kept = neutralizeStyleContext(value)
            } else {
                let plain = neutralizeEscapedCSSContext(value)
                kept = cssAttributes.contains(attribute) && stillFetches(plain) ? nil : plain
            }
            if let kept {
                if kept != value { edits.append((span.valueStart, span.valueEnd, kept)) }
            } else {
                edits.append((span.nameStart, span.end, ""))
            }
        }
        if name == "style", end < u.count {
            let body = text(end, u.count)
            let kept = (foreign ? withoutMarkup(body) : body).flatMap(neutralizeStyleContext) ?? ""
            if kept != body { edits.append((end, u.count, kept)) }
        }
        var edited = chunk
        if !edits.isEmpty {
            var out = ""
            var last = 0
            for e in edits {
                out += text(last, e.from) + e.with
                last = e.to
            }
            edited = out + text(last, u.count)
        }
        // Defence in depth for what no context holds: a tag whose quotes the
        // HTML parser and this scan could read differently (`style="@import "x""`
        // ends the value at the second quote). Every token inside a context is
        // already gone, so what is left here lies outside the values, and a
        // token that crosses a quote ends at its own closing quote or `)`.
        return neutralizeEscapedCSSContext(edited)
    }

    /// Each start tag and `<style>` body from `startTags(_:includingStyleBodies:)`
    /// run through `neutralizeStyleChunk`. Text outside those ranges is not CSS
    /// here. Nothing replaced: `html` itself comes back. The cheap check is `mayHoldCSS`.
    private static func neutralizeEscapedCSSURLs(_ html: String) -> String {
        guard mayHoldCSS(html) else { return html }
        return mapStyleChunks(html, pre: { $0 })
    }

    /// `startTags` chunks with `pre` applied, then `neutralizeStyleChunk`.
    private static func mapStyleChunks(_ html: String, pre: (String) -> String) -> String {
        let ns = html as NSString
        // From here on a `<style>` may be an SVG (or MathML) one.
        let lowered = asciiLowercased(html) as NSString
        let foreignStart = min(lowered.range(of: "<svg", options: .literal).location, lowered.range(of: "<math", options: .literal).location)
        var out = ""
        var last = 0
        var changed = false
        for (range, name) in startTags(in: html, includingStyleBodies: true) {
            if range.location > last {
                out += ns.substring(with: NSRange(location: last, length: range.location - last))
            }
            let chunk = ns.substring(with: range)
            let cleaned = neutralizeStyleChunk(pre(chunk), name: name, foreign: range.location > foreignStart)
            if cleaned != chunk { changed = true }
            out += cleaned
            last = NSMaxRange(range)
        }
        guard changed else { return html }
        return out + ns.substring(from: last)
    }

    /// No script, frames, handlers, `ping` or script URLs.
    /// A raw-text element (`script`, `noscript`) whose closing tag never
    /// comes: a browser reads to the end of the document as its body.
    /// Run after `pairs`, so only an unterminated one is left to match.
    nonisolated(unsafe) static let unterminated = regex(#"<(script|noscript)\b[^>]*>.*\z"#)

    public static func noScript(_ html: String) -> String {
        var s = removePairs(html)
        s = replaceTags(unterminated, starts: unterminatedStarts, in: s, with: "")
        s = replaceTags(singles, starts: singleStarts, in: s, with: "")
        s = removeRefresh(s)
        s = noHTTPEquivMeta(s)
        s = noHandlers(s)
        return s
    }

    nonisolated(unsafe) static let metaStart = regex(#"<meta(?=[\s/>]|$)"#)

    /// Every `<meta>` with an `http-equiv` other than a Content Security
    /// Policy removed (a refresh above all, however it is written:
    /// `http-equiv="&#114;efresh"` is a refresh to a browser). The tag is
    /// read the way a browser tokenizes it (a quote opens a value only
    /// after `=`), and the value decoded and trimmed as WebKit does. A CSP
    /// stays: it only restricts, and the rich-text copy scrubs a whole page
    /// that starts with the app's own.
    ///
    /// Every `<meta` is looked at, even one the tag scan would take for
    /// part of another tag's value (a comment or raw text can hide that
    /// tag's start from a browser).
    static func noHTTPEquivMeta(_ html: String) -> String {
        guard asciiContains(html, "http-equiv") else { return html }
        let ns = html as NSString
        let u = Array(html.utf16)
        var out = "", last = 0
        // A `<meta` after the last "http-equiv" cannot have that attribute: nothing left to read.
        let lastEquiv = (asciiLowercased(html) as NSString).range(of: "http-equiv", options: .backwards).location
        for m in metaStart.matches(in: html, range: NSRange(location: 0, length: ns.length)) where m.range.location >= last {
            if m.range.location > lastEquiv { break }
            let (end, equiv) = startTag(u, attributesFrom: NSMaxRange(m.range), named: "http-equiv")
            guard let equiv else { continue }
            // Trimmed of ASCII whitespace only, and ASCII-lowercased: anything
            // else is not read as a CSP here, and the tag goes (fail safe).
            let kind = asciiLowercased(decodeCharacterReferences(equiv).trimmingCharacters(in: asciiWhitespace))
            guard kind != "content-security-policy" else { continue }
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            last = end
        }
        out += ns.substring(from: last)
        return out
    }

    static let asciiWhitespace = CharacterSet(charactersIn: " \t\n\u{0C}\r")

    /// `s` with only `A`–`Z` lowercased, as the HTML tokenizer folds tag
    /// and attribute names (not the locale's or Unicode's case mapping:
    /// `İ` and the Kelvin sign `K` stay as they are).
    static func asciiLowercased(_ s: String) -> String {
        String(decoding: s.utf8.map { (0x41...0x5A).contains($0) ? $0 | 0x20 : $0 }, as: UTF8.self)
    }

    /// Whether `s`, ASCII-lowercased, contains `needle` (already lowercase
    /// ASCII), compared code unit by code unit.
    static func asciiContains(_ s: String, _ needle: String) -> Bool {
        asciiLowercased(s).range(of: needle, options: .literal) != nil
    }

    static func isHTMLSpace(_ c: UInt16) -> Bool { c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0C || c == 0x0D }

    /// Every start tag, found as the HTML tokenizer finds them: `<` and an
    /// ASCII letter opens one, its name runs to whitespace, `/` or `>`
    /// (ASCII-lowercased here), and it ends after its `>`, read by
    /// `startTag` (a quote opens a value only right after `=`), or at the
    /// end of the text. Text between tags (`<` not followed by a letter,
    /// end tags, comments) is skipped; a `<` inside a tag's value is part
    /// of that tag. For the preview CSS pass, include each style element's
    /// raw text so tag-like CSS strings cannot hide the next real tag.
    static func startTags(in html: String, includingStyleBodies: Bool = false) -> [(range: NSRange, name: String)] {
        let u = Array(html.utf16)
        var out: [(range: NSRange, name: String)] = []
        var i = 0
        while i + 1 < u.count {
            let c = u[i + 1] | 0x20
            guard u[i] == 0x3C, c >= 0x61, c <= 0x7A else { i += 1; continue }
            var j = i + 2
            while j < u.count, case let c = u[j], !isHTMLSpace(c), c != 0x2F, c != 0x3E { j += 1 }
            let name = asciiLowercased(String(decoding: u[(i + 1)..<j], as: UTF16.self))
            var end = startTag(u, attributesFrom: j, named: nil).end
            if includingStyleBodies, name == "style" {
                let rest = NSRange(location: end, length: u.count - end)
                end = styleEnd.firstMatch(in: html, range: rest)?.range.location ?? u.count
            }
            out.append((NSRange(location: i, length: end - i), name))
            i = end
        }
        return out
    }

    /// One attribute as `scanAttributes` found it, in UTF-16 offsets: the name,
    /// the value (inside the quotes, when quoted; empty when it has none), and
    /// `end`, just past the closing quote (or the value, or the name).
    struct AttributeSpan {
        var nameStart: Int, nameEnd: Int, valueStart: Int, valueEnd: Int, end: Int
    }

    /// Reads a start tag's attributes from `start` (just after the tag name,
    /// in UTF-16 code units) as the HTML tokenizer does, calls `visit` for
    /// each, and returns where the tag ends (after its `>`, or the end of the
    /// text).
    static func scanAttributes(_ u: [UInt16], from start: Int, _ visit: (AttributeSpan) -> Void) -> Int {
        let n = u.count
        let gt: UInt16 = 0x3E, slash: UInt16 = 0x2F, eq: UInt16 = 0x3D, dq: UInt16 = 0x22, sq: UInt16 = 0x27
        var i = start
        while i < n {
            while i < n, isHTMLSpace(u[i]) || u[i] == slash { i += 1 }
            guard i < n else { break }
            if u[i] == gt { return i + 1 }
            // The name: a leading `=` belongs to it.
            let nameStart = i
            i += 1
            while i < n, case let c = u[i], !isHTMLSpace(c), c != slash, c != gt, c != eq { i += 1 }
            let nameEnd = i
            var j = i
            while j < n, isHTMLSpace(u[j]) { j += 1 }
            var valueStart = nameEnd, valueEnd = nameEnd
            if j < n, u[j] == eq {
                i = j + 1
                while i < n, isHTMLSpace(u[i]) { i += 1 }
                if i < n, case let q = u[i], q == dq || q == sq {
                    let from = i + 1
                    i = from
                    while i < n, u[i] != q { i += 1 }
                    valueStart = from
                    valueEnd = i
                    if i < n { i += 1 }
                } else {
                    let from = i
                    while i < n, case let c = u[i], !isHTMLSpace(c), c != gt { i += 1 }
                    valueStart = from
                    valueEnd = i
                }
            }
            visit(AttributeSpan(nameStart: nameStart, nameEnd: nameEnd, valueStart: valueStart, valueEnd: valueEnd, end: i))
        }
        return n
    }

    /// Reads a start tag's attributes from `start` (just after the tag
    /// name, in UTF-16 code units) as the HTML tokenizer does: where the
    /// tag ends (after its `>`, or the end of the text) and the raw value
    /// of the first attribute called `name` (ASCII-lowercased; empty when
    /// it has no value, nil when absent).
    static func startTag(_ u: [UInt16], attributesFrom start: Int, named name: String?) -> (end: Int, value: String?) {
        var found: String?
        let end = scanAttributes(u, from: start) { span in
            guard let name, found == nil,
                  asciiLowercased(String(decoding: u[span.nameStart..<span.nameEnd], as: UTF16.self)) == name else { return }
            found = String(decoding: u[span.valueStart..<span.valueEnd], as: UTF16.self)
        }
        return (end, found)
    }

    /// Every start tag without its event-handler and `ping` attributes, and
    /// with any script URL replaced by `"#"` (text between tags is left alone).
    /// The tags are those `startTags` finds; inside one, the attribute
    /// regexes look at every name after a separator, values included
    /// (removing too much there is safe, too little is not).
    static func noHandlers(_ html: String) -> String {
        let ns = html as NSString
        var out = ""
        var last = 0
        for (range, _) in startTags(in: html) {
            out += ns.substring(with: NSRange(location: last, length: range.location - last))
            out += noScriptURLs(replace(ping, in: replace(handlers, in: ns.substring(with: range), with: ""), with: ""))
            last = NSMaxRange(range)
        }
        out += ns.substring(from: last)
        return out
    }

    /// One tag with each `javascript:` / `vbscript:` URL attribute value
    /// replaced by `"#"`. The value is read the way a browser reads it
    /// before the scheme check: character references decoded, then every
    /// whitespace and control character dropped (`java&#9;script:`,
    /// `&#x6a;avascript:`, `javascript&colon;` are all caught).
    static func noScriptURLs(_ tag: String) -> String {
        let ns = tag as NSString
        var out = ""
        var last = 0
        for m in urlAttr.matches(in: tag, range: NSRange(location: 0, length: ns.length)) {
            let valueRange = m.range(at: 2)
            var value = ns.substring(with: valueRange)
            if let q = value.first, q == "\"" || q == "'" { value = String(value.dropFirst().dropLast()) }
            guard isScriptURL(value) else { continue }
            out += ns.substring(with: NSRange(location: last, length: valueRange.location - last)) + "\"#\""
            last = valueRange.location + valueRange.length
        }
        out += ns.substring(from: last)
        return out
    }

    /// Whether an attribute value (still entity-encoded) is a script URL.
    static func isScriptURL(_ value: String) -> Bool {
        let drop = CharacterSet.whitespacesAndNewlines.union(.controlCharacters)
        let scalars = decodeCharacterReferences(value).unicodeScalars.filter { !drop.contains($0) }
        let plain = String(String.UnicodeScalarView(scalars)).lowercased()
        return plain.hasPrefix("javascript:") || plain.hasPrefix("vbscript:")
    }

    /// Named references a browser would turn into a character that matters
    /// for a URL scheme (letters have no named references in ASCII).
    static let namedReferences: [String: String] = [
        "Tab": "\t", "NewLine": "\n", "nbsp": "\u{A0}", "colon": ":", "sol": "/", "bsol": "\\",
        "lpar": "(", "rpar": ")", "period": ".", "comma": ",", "semi": ";", "excl": "!",
        "quot": "\"", "QUOT": "\"", "apos": "'", "amp": "&", "AMP": "&", "lt": "<", "LT": "<", "gt": ">", "GT": ">",
        "num": "#", "equals": "=", "plus": "+", "lowbar": "_", "UnderBar": "_", "percnt": "%",
    ]
    nonisolated(unsafe) static let characterReference = try! NSRegularExpression(pattern: #"&(?:#[xX]([0-9a-fA-F]+);?|#([0-9]+);?|([A-Za-z][A-Za-z0-9]*);)"#)

    /// `&#106;`, `&#x6A;` (the `;` optional, as browsers allow in
    /// attributes) and the named references above, decoded once.
    static func decodeCharacterReferences(_ s: String) -> String {
        guard s.contains("&") else { return s }
        let ns = s as NSString
        var out = ""
        var last = 0
        for m in characterReference.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            var decoded: String?
            // Leading zeros are allowed (`&#0000106;`); a number too big is U+FFFD.
            func scalar(_ digits: String, _ radix: Int) -> String? {
                let d = digits.drop { $0 == "0" }
                guard d.count <= 8 else { return nil }
                return UInt32(d.isEmpty ? "0" : String(d), radix: radix).flatMap(Unicode.Scalar.init).map { String($0) }
            }
            if m.range(at: 1).location != NSNotFound {
                decoded = scalar(ns.substring(with: m.range(at: 1)), 16)
            } else if m.range(at: 2).location != NSNotFound {
                decoded = scalar(ns.substring(with: m.range(at: 2)), 10)
            } else {
                decoded = namedReferences[ns.substring(with: m.range(at: 3))]
            }
            // Out of range or unknown: U+FFFD for numbers (as browsers do), else kept as written.
            out += decoded ?? (m.range(at: 3).location == NSNotFound ? "\u{FFFD}" : ns.substring(with: m.range))
            last = m.range.location + m.range.length
        }
        out += ns.substring(from: last)
        return out
    }

    /// `noScript`, and nothing that loads from the network. A style context
    /// that contains `\` also loses every CSS `url(` and `@import` string,
    /// escaped or not (CSS escapes are not decoded). A `style` attribute or
    /// `<style>` body that has a character reference is dropped whole when it
    /// holds a `\` and another reference, or when its decoded text holds a
    /// remote token (see "Escaped CSS url" above).
    public static func noScriptNoRemote(_ html: String) -> String {
        var s = noScript(html)
        s = replaceTags(links, starts: linkStarts, in: s, with: "")
        s = replace(remoteAttr, in: s, with: "")
        s = noRemoteReferences(s, keepingLinks: false)
        s = removeRemoteCSS(s, with: "none")
        return neutralizeEscapedCSSURLs(s)
    }

    /// `noScriptNoRemote`, except that a link's own `href` (`<a>`,
    /// `<area>`) to the web stays. A link loads nothing by itself: a tap
    /// is decided by the page's owner (the iOS preview opens it in its
    /// isolated browser, or asks first). Images, frames, `xlink:href`,
    /// `srcset`, stylesheets and CSS `url()` still go, and so do `rel`
    /// keywords that fetch ahead (`prefetch`, `preconnect`, …).
    ///
    /// The link tags are read as the tokenizer reads them (`startTags`).
    /// A link's span can still hold another element's start where a
    /// browser would not see that link at all (inside a comment or raw
    /// text), so an href is kept only when no `<` lies between the link's
    /// start and the attribute (a real `<a title="<b>" href=…>` just loses
    /// its href: safe).
    public static func noScriptNoRemoteKeepingLinks(_ html: String) -> String {
        var s = noScript(html)
        s = replaceTags(links, starts: linkStarts, in: s, with: "")
        let ns = s as NSString
        let linkTags = startTags(in: s).filter { $0.name == "a" || $0.name == "area" }.map(\.range)
        var out = "", last = 0
        for m in remoteAttr.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            let name = asciiLowercased(String(ns.substring(with: m.range).drop(while: \.isWhitespace).prefix { $0 != "=" && !$0.isWhitespace }))
            let inLink = linkTags.contains { tag in
                NSLocationInRange(m.range.location, tag) && NSMaxRange(m.range) <= NSMaxRange(tag)
                    && !ns.substring(with: NSRange(location: tag.location + 1, length: m.range.location - tag.location - 1)).contains("<")
            }
            if name == "href", inLink { continue }
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            last = NSMaxRange(m.range)
        }
        out += ns.substring(from: last)
        return scrubPreviewCSS(noFetchingRel(noRemoteReferences(out, keepingLinks: true)))
    }

    private static let loadingAttributes: Set<String> = ["src", "href", "srcset", "background", "poster", "data", "xlink:href"]

    /// What `remoteAttr` can't see in the text as written: a remote URL with
    /// character references or a tab or newline in it, or as a later
    /// candidate of a `srcset`. The whole attribute goes. `keepingLinks`: an
    /// `<a>`'s or `<area>`'s own `href` stays, by the rule above.
    static func noRemoteReferences(_ html: String, keepingLinks: Bool) -> String {
        let u = Array(html.utf16)
        var out: [UInt16] = [], last = 0
        for (range, tag) in startTags(in: html) {
            var opened: Int? // the first `<` inside the tag
            var looked = range.location + 1
            _ = scanAttributes(u, from: range.location + 1 + tag.utf16.count) { span in
                guard span.valueEnd > span.valueStart else { return }
                let name = asciiLowercased(String(decoding: u[span.nameStart..<span.nameEnd], as: UTF16.self))
                guard loadingAttributes.contains(name) else { return }
                let value = decodeCharacterReferences(String(decoding: u[span.valueStart..<span.valueEnd], as: UTF16.self))
                guard name == "srcset" ? srcsetURLs(value).contains(where: isRemoteURL) : isRemoteURL(value) else { return }
                if keepingLinks, name == "href", tag == "a" || tag == "area" {
                    if opened == nil { opened = u[looked..<span.nameStart].firstIndex(of: 0x3C); looked = span.nameStart }
                    if opened == nil { return }
                }
                out += u[last..<span.nameStart]
                last = span.end
            }
        }
        guard last > 0 else { return html }
        out += u[last...]
        return String(decoding: out, as: UTF16.self)
    }

    /// Whether a (decoded) attribute value is a URL on the network, read as
    /// the URL parser does: spaces and controls before it, and every tab and
    /// newline in it, don't count, and a `\` is a `/`.
    static func isRemoteURL(_ value: String) -> Bool { isRemoteURL(value.unicodeScalars) }

    static func isRemoteURL(_ value: some Sequence<Unicode.Scalar>) -> Bool {
        var start = ""
        for c in value {
            if c == "\t" || c == "\n" || c == "\r" || (start.isEmpty && c.value <= 0x20) { continue }
            start.unicodeScalars.append(c == "\\" ? "/" : c)
            if start.utf8.count >= 6 { break }
        }
        start = asciiLowercased(start)
        return ["//", "http:", "https:", "ftp:"].contains { start.hasPrefix($0) }
    }

    /// The URLs of a (decoded) `srcset`, split as the HTML standard does.
    static func srcsetURLs(_ value: String) -> [String] {
        let u = Array(value.utf16)
        var out: [String] = [], i = 0
        while true {
            while i < u.count, isHTMLSpace(u[i]) || u[i] == 0x2C { i += 1 }
            guard i < u.count else { return out }
            let from = i
            while i < u.count, !isHTMLSpace(u[i]) { i += 1 }
            out.append(String(decoding: u[from..<i], as: UTF16.self))
            // A comma right after the URL ends the candidate; else its descriptors run to the next one.
            if u[i - 1] == 0x2C { continue }
            var inParens = false
            while i < u.count, inParens || u[i] != 0x2C {
                if u[i] == 0x28 { inParens = true } else if u[i] == 0x29 { inParens = false }
                i += 1
            }
        }
    }

    private nonisolated(unsafe) static let styleEnd = regex(#"(?i)</style(?=[\t\n\f\r />])[^>]*>"#)

    /// Scrub tag attributes (including SVG) and style bodies, leaving
    /// visible text such as code samples alone. Text with no `(`, `@`,
    /// `\`, `&` or comment holds no CSS that loads (`mayHoldCSS`);
    /// `neutralizeStyleContext` decides about the rest.
    private static func scrubPreviewCSS(_ html: String) -> String {
        guard mayHoldCSS(html) else { return html }
        return mapStyleChunks(html, pre: { removeRemoteCSS($0, with: "none") })
    }

    /// Every start tag with the `fetchingRel` keywords taken out of its
    /// `rel` (the attribute goes when nothing else is left). The value is
    /// read decoded, as a browser reads it (`pre&#102;etch`).
    static func noFetchingRel(_ html: String) -> String {
        let ns = html as NSString
        var out = "", last = 0
        for (range, _) in startTags(in: html) {
            let tag = ns.substring(with: range)
            guard asciiContains(tag, "rel") else { continue }
            let tns = tag as NSString
            var clean = "", tlast = 0
            for r in relAttr.matches(in: tag, range: NSRange(location: 0, length: tns.length)) {
                var value = r.range(at: 1).location == NSNotFound ? "" : tns.substring(with: r.range(at: 1))
                if let q = value.first, q == "\"" || q == "'" { value = String(value.dropFirst().dropLast()) }
                let words = decodeCharacterReferences(value).split(whereSeparator: \.isWhitespace).map(String.init)
                let keep = words.filter { !fetchingRel.contains(asciiLowercased($0)) }
                guard keep.count < words.count else { continue }
                clean += tns.substring(with: NSRange(location: tlast, length: r.range.location - tlast))
                if !keep.isEmpty { clean += "rel=\"" + Markdown.escape(keep.joined(separator: " ")) + "\"" }
                tlast = NSMaxRange(r.range)
            }
            guard tlast > 0 else { continue }
            clean += tns.substring(from: tlast)
            out += ns.substring(with: NSRange(location: last, length: range.location - last)) + clean
            last = NSMaxRange(range)
        }
        out += ns.substring(from: last)
        return out
    }
}
