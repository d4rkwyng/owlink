import Foundation

/// Text › Text Tools › Reflow Paragraph: rewrites paragraphs so no line is
/// wider than a column, by changing the line breaks themselves (unlike
/// View › Readable Width, which only changes how the text is drawn).
///
/// What it keeps, and what it never does:
/// - Blank lines (and whitespace-only lines) stay exactly as they are, so
///   paragraph breaks and their count don't change; so does a final newline.
/// - A paragraph's leading indentation: the first line keeps its own, the
///   others take the second line's (the first's when there is one line).
/// - List items ("- ", "* ", "+ ", "1. ", "1) ", with a task box "[ ] " or
///   "[x] ") keep their marker on the first line; the lines after it are
///   indented to where the text starts. A new marker starts a new item.
/// - Quotes: every line of a quoted paragraph keeps its "> " (or ">> ",
///   "> > ") prefix; a bare ">" line is a paragraph break.
/// - Never split inside a URL (anything with "://", "www.", a Markdown
///   link's "(...)" part) or an inline code span (`like this`, ``or `this`` ),
///   even one that holds spaces: a line breaks only at a space, or between
///   two CJK characters, and an unbreakable token longer than the column
///   gets a line of its own and overflows.
/// - Left alone, line for line: fenced code blocks (``` or ~~~), headings,
///   table rows, link reference definitions, HTML lines, a callout's first
///   line (`> [!NOTE]`), thematic breaks
///   and setext underlines, YAML front matter at the very start.
/// - A Markdown hard break (two or more spaces, or a backslash, at the end
///   of a line) ends that line there, as it did.
///
/// Widths are display cells: ASCII and most scripts 1; CJK ideographs,
/// kana, Hangul, fullwidth forms and emoji (including flags, keycaps and
/// ZWJ sequences, each as one) 2; combining marks and zero-width
/// characters 0; a tab 4. Between two CJK characters a line may break and
/// joining two lines inserts no space; a line never starts with closing CJK
/// punctuation or ends with opening punctuation. A continuation line also
/// never starts with a Markdown block marker (a quote, bullet, heading,
/// ordered marker, fence, rule, or setext word); that word stays on the
/// line before it, even past the column. Runs of spaces between
/// words become one. Indented code blocks aren't recognized (plain text
/// indents paragraphs); this is for prose.
public enum HardWrap {
    public static let tabWidth = 4
    /// The narrowest column honored.
    public static let minimumColumns = 10

    // MARK: Paragraph range

    /// The whole lines to reflow for `selection`: with a caret, its paragraph
    /// (the run of non-blank lines around it); with a selection, every
    /// paragraph it touches, whole. Nil when that holds only blank lines
    /// (a caret on one).
    public static func paragraphRange(for selection: NSRange, in text: NSString) -> NSRange? {
        let length = text.length
        guard length > 0, selection.location != NSNotFound, selection.location <= length else { return nil }
        // A fenced code block (``` or ~~~) or an HTML `<pre>` is opaque: its blank lines are not
        // paragraph breaks, so the range always holds the whole block with
        // its opening fence and reflow leaves it alone.
        let fenced = fencedRanges(in: text)
        func isBlank(_ line: NSRange) -> Bool {
            if fenced.contains(where: { NSLocationInRange(line.location, $0) }) { return false }
            var i = line.location
            while i < NSMaxRange(line) {
                let c = text.character(at: i)
                if c != 0x20, c != 0x09, c != 0x0A, c != 0x0D { return false }
                i += 1
            }
            return true
        }
        // A caret at the very end, after a final newline, is on an empty last line.
        let startAt = min(selection.location, length - 1)
        let endAt = selection.length > 0 ? max(selection.location, NSMaxRange(selection) - 1) : selection.location
        var first = text.lineRange(for: NSRange(location: startAt, length: 0))
        var last = text.lineRange(for: NSRange(location: min(endAt, length - 1), length: 0))
        if selection.length == 0 {
            if selection.location == length, text.character(at: length - 1) == 0x0A { return nil }
            if isBlank(first) { return nil }
        }
        // Widen to whole paragraphs, unless that edge is a blank line.
        while first.location > 0, !isBlank(first) {
            let prev = text.lineRange(for: NSRange(location: first.location - 1, length: 0))
            if isBlank(prev) { break }
            first = prev
        }
        while NSMaxRange(last) < length, !isBlank(last) {
            let next = text.lineRange(for: NSRange(location: NSMaxRange(last), length: 0))
            if isBlank(next) { break }
            last = next
        }
        let range = NSRange(location: first.location, length: NSMaxRange(last) - first.location)
        // Only blank lines: nothing to do.
        var i = range.location, anyText = false
        while i < NSMaxRange(range) {
            let line = text.lineRange(for: NSRange(location: i, length: 0))
            if !isBlank(line) { anyText = true; break }
            i = NSMaxRange(line)
        }
        return anyText ? range : nil
    }

    /// The fenced code blocks of `text`, opening to closing fence line,
    /// both included (an unclosed fence runs to the end), by the same
    /// fence rules `reflow` uses (CommonMark: the closing fence is at least
    /// as long as the opening one and of the same character). So are the
    /// HTML blocks whose text is kept as written (`rawHTMLOpen`).
    static func fencedRanges(in text: NSString) -> [NSRange] {
        var result: [NSRange] = []
        var open: (char: Character, length: Int, start: Int)?
        var html: Int?
        var loc = 0
        while loc < text.length {
            let lineRange = text.lineRange(for: NSRange(location: loc, length: 0))
            var content = text.substring(with: lineRange)
            while content.last == "\n" || content.last == "\r" { content.removeLast() }
            if let start = html {
                if rawHTMLCloses(content) {
                    result.append(NSRange(location: start, length: NSMaxRange(lineRange) - start))
                    html = nil
                }
            } else if let o = open {
                if isFenceClose(content, o.char, o.length) {
                    result.append(NSRange(location: o.start, length: NSMaxRange(lineRange) - o.start))
                    open = nil
                }
            } else if let f = fenceOpen(content) {
                open = (f.char, f.length, lineRange.location)
            } else if rawHTMLOpen(content), !rawHTMLCloses(content) {
                html = lineRange.location
            }
            loc = NSMaxRange(lineRange)
        }
        if let start = html ?? open?.start { result.append(NSRange(location: start, length: text.length - start)) }
        return result
    }

    // MARK: Reflow

    /// `text` (LF line breaks) with every paragraph filled to `columns`.
    public static func reflow(_ text: String, columns: Int) -> String {
        let limitColumns = max(columns, minimumColumns)
        var lines = text.components(separatedBy: "\n")
        let trailingNewline = lines.count > 1 && lines.last == ""
        if trailingNewline { lines.removeLast() }

        var out: [String] = []
        var item: Item?
        var fence: (char: Character, length: Int)?
        var inHTML = false
        func flush() {
            if let it = item { out += it.render(columns: limitColumns); item = nil }
        }

        var start = 0
        // YAML front matter at the very start stays as written.
        if lines.first == "---", let end = lines.dropFirst().firstIndex(where: { $0 == "---" || $0 == "..." }) {
            out += lines[0...end]
            start = end + 1
        }
        /// In a table: its quote depth. Every line up to the next blank one or block is a row.
        var table: Int?
        for (n, raw) in lines.enumerated().dropFirst(start) {
            if inHTML {
                out.append(raw)
                if rawHTMLCloses(raw) { inHTML = false }
                continue
            }
            if let f = fence {
                out.append(raw)
                if isFenceClose(raw, f.char, f.length) { fence = nil }
                continue
            }
            if let f = fenceOpen(raw) {
                flush()
                fence = f
                out.append(raw)
                continue
            }
            if rawHTMLOpen(raw) {
                flush()
                inHTML = !rawHTMLCloses(raw)
                out.append(raw)
                continue
            }
            let parsed = parse(raw)
            if let depth = table {
                if !parsed.isVerbatim, parsed.marker == nil, parsed.quoteDepth == depth {
                    out.append(raw)
                    continue
                }
                table = nil
            }
            // A table's header needs no pipe at its start: the delimiter row below says what it is (astra-161).
            if !parsed.isVerbatim, parsed.content.contains("|"), n + 1 < lines.count {
                let next = parse(lines[n + 1])
                if next.marker == nil, next.quoteDepth == parsed.quoteDepth, MarkdownTable.isRow(parsed.content),
                   MarkdownTable.isDelimiter(next.content) {
                    flush()
                    table = parsed.quoteDepth
                    out.append(raw)
                    continue
                }
            }
            if parsed.isVerbatim {
                flush()
                out.append(raw)
                continue
            }
            if var cur = item, parsed.marker == nil, parsed.quoteDepth == cur.first.quoteDepth {
                cur.addContinuation(parsed)
                item = cur
            } else {
                flush()
                item = Item(first: parsed)
            }
        }
        flush()
        return out.joined(separator: "\n") + (trailingNewline ? "\n" : "")
    }

    /// The lines that differ between a paragraph (at `location` in the
    /// document) and its reflow, so an edit leaves the others alone: in a
    /// file that mixes line endings, a heading below the paragraph keeps
    /// its own. The last changed line's break is outside the edit too.
    public static func changedLines(at location: Int, from old: String, to new: String) -> (range: NSRange, replacement: String) {
        let a = old.utf16.split(separator: 10, omittingEmptySubsequences: false)
        let b = new.utf16.split(separator: 10, omittingEmptySubsequences: false)
        // At least one line of each stays in the edit.
        let most = min(a.count, b.count) - 1
        var head = 0, tail = 0
        while head < most, a[head].elementsEqual(b[head]) { head += 1 }
        while head + tail < most, a[a.count - 1 - tail].elementsEqual(b[b.count - 1 - tail]) { tail += 1 }
        let start = a[..<head].reduce(0) { $0 + $1.count + 1 }
        let changed = a[head..<(a.count - tail)]
        let length = changed.reduce(0) { $0 + $1.count + 1 } - 1
        let replacement = b[head..<(b.count - tail)].map { String($0) ?? "" }.joined(separator: "\n")
        return (NSRange(location: location + start, length: length), replacement)
    }

    // MARK: Lines

    struct Parsed {
        var quote = ""
        var quoteDepth = 0
        var indent = ""
        /// "- ", "1. ": the bullet or number and the space after it.
        var marker: String?
        /// "[ ] " / "[x] " after a marker.
        var box = ""
        var content = ""
        var isVerbatim = false
    }

    static func parse(_ raw: String) -> Parsed {
        var p = Parsed()
        let chars = Array(raw)
        var i = 0
        func skipSpaces(max: Int = Int.max) -> Int {
            var n = 0
            while i < chars.count, chars[i] == " ", n < max { i += 1; n += 1 }
            return n
        }
        // Quote prefix: up to 3 spaces, then ">" with an optional space, repeated.
        let save = i
        _ = skipSpaces(max: 3)
        if i < chars.count, chars[i] == ">" {
            while true {
                guard i < chars.count, chars[i] == ">" else { break }
                i += 1
                p.quoteDepth += 1
                if i < chars.count, chars[i] == " " { i += 1 }
                let mark = i
                _ = skipSpaces(max: 3)
                if i < chars.count, chars[i] == ">" { continue }
                i = mark
                break
            }
            p.quote = String(chars[0..<i])
        } else {
            i = save
        }
        // Indentation.
        let indentStart = i
        while i < chars.count, chars[i] == " " || chars[i] == "\t" { i += 1 }
        p.indent = String(chars[indentStart..<i])
        let body = String(chars[i...])
        if body.trimmingCharacters(in: .whitespaces).isEmpty { p.isVerbatim = true; p.content = ""; return p }
        if isVerbatimLine(raw: raw, body: body, indentWidth: width(of: p.indent), quoted: p.quoteDepth > 0) { p.isVerbatim = true }
        // List marker: a bullet or number, then a space, then something.
        var j = i
        if j < chars.count, "-*+".contains(chars[j]) {
            j += 1
        } else {
            var digits = 0
            while j < chars.count, chars[j].isASCII, chars[j].isNumber, digits < 9 { j += 1; digits += 1 }
            if digits > 0, j < chars.count, chars[j] == "." || chars[j] == ")" { j += 1 } else { j = i }
        }
        if j > i, j < chars.count, chars[j] == " " || chars[j] == "\t" {
            var k = j
            while k < chars.count, chars[k] == " " || chars[k] == "\t" { k += 1 }
            if k < chars.count {
                p.marker = String(chars[i..<k])
                i = k
                // Task box.
                if i + 3 < chars.count, chars[i] == "[", " xX".contains(chars[i + 1]), chars[i + 2] == "]", chars[i + 3] == " " {
                    p.box = String(chars[i..<(i + 4)])
                    i += 4
                }
            }
        }
        p.content = String(chars[i...])
        if p.marker != nil, p.content.trimmingCharacters(in: .whitespaces).isEmpty { p.isVerbatim = true }
        return p
    }

    static func fenceOpen(_ raw: String) -> (char: Character, length: Int)? {
        let t = raw.drop { $0 == " " }
        guard raw.count - t.count <= 3, let c = t.first, c == "`" || c == "~" else { return nil }
        let n = t.prefix { $0 == c }.count
        guard n >= 3 else { return nil }
        // A backtick fence's info string has no backtick (else it is inline code).
        if c == "`", t.dropFirst(n).contains("`") { return nil }
        return (c, n)
    }

    /// The HTML tags whose text Markdown keeps as written, blank lines too,
    /// up to a line with a closing tag (CommonMark's first kind of HTML
    /// block): every line break in a `<pre>` shows.
    private static let rawHTMLTags = ["pre", "script", "style", "textarea"]

    static func rawHTMLOpen(_ raw: String) -> Bool {
        let t = raw.drop { $0 == " " }
        guard t.first == "<", raw.count - t.count <= 3 else { return false }
        let start = t.dropFirst().prefix(9).lowercased()
        return rawHTMLTags.contains { tag in
            guard start.hasPrefix(tag) else { return false }
            guard let next = start.dropFirst(tag.count).first else { return true }
            return next == ">" || next == " " || next == "\t"
        }
    }

    static func rawHTMLCloses(_ raw: String) -> Bool {
        guard raw.contains("</") else { return false }
        let lower = raw.lowercased()
        return rawHTMLTags.contains { lower.contains("</\($0)>") }
    }

    static func isFenceClose(_ raw: String, _ c: Character, _ n: Int) -> Bool {
        let t = raw.drop { $0 == " " }
        let run = t.prefix { $0 == c }.count
        return run >= n && t.dropFirst(run).allSatisfy { $0 == " " || $0 == "\t" }
    }

    static func isVerbatimLine(raw: String, body: String, indentWidth: Int, quoted: Bool) -> Bool {
        let t = body.trimmingCharacters(in: .whitespaces)
        // Heading, table row.
        if indentWidth < 4, t.first == "#" {
            let hashes = t.prefix { $0 == "#" }.count
            if hashes <= 6, t.count == hashes || t.dropFirst(hashes).first == " " || t.dropFirst(hashes).first == "\t" { return true }
        }
        if t.first == "|" { return true }
        // Thematic break or setext underline: 2+ of one of - * _ = (spaces between allowed).
        let compact = t.filter { $0 != " " && $0 != "\t" }
        if compact.count >= 2, let c = compact.first, "-*_=".contains(c), compact.allSatisfy({ $0 == c }) { return true }
        // The first line of a callout, `> [!NOTE]` or `> [!tip] Title`: joined with its text it is no callout any more,
        // or the text becomes its title (hunt31-01).
        if quoted, t.hasPrefix("[!"), let close = t.firstIndex(of: "]") {
            let kind = t[t.index(t.startIndex, offsetBy: 2)..<close]
            if !kind.isEmpty, kind.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) { return true }
        }
        // Link reference or footnote definition.
        if t.first == "[", let close = t.firstIndex(of: "]"), t.index(after: close) < t.endIndex, t[t.index(after: close)] == ":" { return true }
        // An HTML line: a tag (or comment) that ends the line.
        if t.first == "<", t.last == ">", t.dropFirst().first.map({ $0.isLetter || $0 == "/" || $0 == "!" }) == true { return true }
        return false
    }

    // MARK: Items (one paragraph, list item or quoted paragraph)

    struct Item {
        var first: Parsed
        var rest: [Parsed] = []
        init(first: Parsed) { self.first = first }
        mutating func addContinuation(_ p: Parsed) { rest.append(p) }

        func render(columns: Int) -> [String] {
            let firstPrefix = first.quote + first.indent + (first.marker ?? "") + first.box
            let restPrefix: String
            if let marker = first.marker {
                restPrefix = first.quote + String(repeating: " ", count: HardWrap.width(of: first.indent + marker))
            } else {
                restPrefix = first.quote + (rest.first?.indent ?? first.indent)
            }
            var tokens = HardWrap.tokens(first.content, joiningPrevious: nil)
            for p in rest {
                tokens += HardWrap.tokens(p.content, joiningPrevious: tokens.last)
            }
            let limit = max(columns, max(HardWrap.width(of: firstPrefix), HardWrap.width(of: restPrefix)) + 8)
            return HardWrap.fill(tokens, firstPrefix: firstPrefix, restPrefix: restPrefix, limit: limit)
        }
    }

    // MARK: Tokens

    struct Token {
        var text: String
        var width: Int
        var spaceBefore: Bool
        var isCJK: Bool
        var noLineStart = false
        var noLineEnd = false
        /// "  " or "\": the line ends here, as written.
        var hardBreak: String?
    }

    static let closingPunctuation: Set<Character> = Set("，。、．！？；：）］｝〕〉》」』】〗〙〛’”…‥％,.;:!?)]}")
    static let openingPunctuation: Set<Character> = Set("（［｛〔〈《「『【〖〘〚‘“([{")

    /// The words of one line's text. `joiningPrevious`: the last token of the
    /// line before it, to decide whether a space joins them (none between
    /// two CJK characters).
    static func tokens(_ content: String, joiningPrevious previous: Token?) -> [Token] {
        var (text, hard) = splitHardBreak(content)
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))   // a no-break space is text
        var out: [Token] = []
        var word = ""
        var pendingSpace = previous != nil     // a line break is a space
        let chars = Array(text)
        var i = 0
        func flushWord() {
            guard !word.isEmpty else { return }
            out.append(Token(text: word, width: width(of: word), spaceBefore: pendingSpace, isCJK: false))
            pendingSpace = false
            word = ""
        }
        while i < chars.count {
            let c = chars[i]
            if c == " " || c == "\t" {
                flushWord()
                pendingSpace = true
                i += 1
                continue
            }
            if c == "`" {
                // An inline code span: the run of backticks to the next run of the same length.
                var n = 0
                while i + n < chars.count, chars[i + n] == "`" { n += 1 }
                var j = i + n, close: Int?
                while j < chars.count {
                    if chars[j] == "`" {
                        var m = 0
                        while j + m < chars.count, chars[j + m] == "`" { m += 1 }
                        if m == n { close = j + m; break }
                        j += m
                    } else { j += 1 }
                }
                if let close {
                    word += String(chars[i..<close])
                    i = close
                } else {
                    word += String(chars[i..<(i + n)])
                    i += n
                }
                continue
            }
            if isCJK(c), !(word.contains("://") || word.contains("](") || word.hasPrefix("www.")) {
                flushWord()
                var t = Token(text: String(c), width: width(of: c), spaceBefore: pendingSpace, isCJK: true)
                t.noLineStart = closingPunctuation.contains(c)
                t.noLineEnd = openingPunctuation.contains(c)
                out.append(t)
                pendingSpace = false
                i += 1
                continue
            }
            word.append(c)
            i += 1
        }
        flushWord()
        guard !out.isEmpty else { return out }
        if let previous, previous.isCJK, out[0].isCJK { out[0].spaceBefore = false }
        out[out.count - 1].hardBreak = hard
        return out
    }

    static func splitHardBreak(_ content: String) -> (String, String?) {
        // A backslash alone is the line's text (hunt30-10).
        if content.hasSuffix("\\"), content.dropLast().contains(where: { !" \t".contains($0) }) { return (String(content.dropLast()), "\\") }
        var spaces = 0
        for c in content.reversed() { if c == " " { spaces += 1 } else { break } }
        if spaces >= 2, content.count > spaces { return (String(content.dropLast(spaces)), "  ") }
        return (content, nil)
    }

    // MARK: Filling

    /// True when `word`, as the first word of a line, is a Markdown block
    /// marker: a quote, a bullet, an ATX heading, an ordered-list marker,
    /// a fence, or a thematic break / setext underline.
    static func startsBlockMarker(_ word: String) -> Bool {
        if word.hasPrefix(">") { return true }
        if word == "-" || word == "+" || word == "*" { return true }
        if (1...6).contains(word.count), word.allSatisfy({ $0 == "#" }) { return true }
        if let last = word.last, last == "." || last == ")" {
            let digits = word.dropLast()
            if (1...9).contains(digits.count), digits.allSatisfy({ $0.isASCII && $0.isNumber }) { return true }
        }
        if let first = word.first, first == "`" || first == "~" {
            let run = word.prefix(while: { $0 == first }).count
            if run >= 3 { return true }
        }
        if word.count >= 3, let first = word.first, "-*_=".contains(first), word.allSatisfy({ $0 == first }) {
            return true
        }
        return false
    }

    static func fill(_ tokens: [Token], firstPrefix: String, restPrefix: String, limit: Int) -> [String] {
        var lines: [String] = []
        var line: [Token] = []
        var lineWidth = width(of: firstPrefix)
        var prefix = firstPrefix
        var breakNext = false

        func render() -> String {
            var s = prefix
            for (i, t) in line.enumerated() {
                if i > 0, t.spaceBefore { s += " " }
                s += t.text
            }
            if let h = line.last?.hardBreak { s += h }
            return s
        }
        func newLine(carry: [Token] = []) {
            lines.append(render())
            prefix = restPrefix
            line = carry
            lineWidth = width(of: restPrefix)
            for (i, t) in carry.enumerated() { lineWidth += (i > 0 && t.spaceBefore ? 1 : 0) + t.width }
        }
        for tok in tokens {
            if breakNext { newLine(); breakNext = false }
            let space = (!line.isEmpty && tok.spaceBefore) ? 1 : 0
            // A block marker must not open a continuation line. Like noLineStart,
            // it stays on this line even when that runs past the column. The
            // paragraph's own first token is not checked: `line` is still empty.
            if !line.isEmpty, lineWidth + space + tok.width > limit, !tok.noLineStart, !startsBlockMarker(tok.text) {
                var carry: [Token] = []
                while line.count > 1, line.last?.noLineEnd == true { carry.insert(line.removeLast(), at: 0) }
                newLine(carry: carry)
            }
            lineWidth += (!line.isEmpty && tok.spaceBefore ? 1 : 0) + tok.width
            line.append(tok)
            if tok.hardBreak != nil { breakNext = true }
        }
        if !line.isEmpty { lines.append(render()) }
        return lines
    }

    // MARK: Width

    public static func width(of s: String) -> Int {
        var w = 0
        for ch in s { w += width(of: ch) }
        return w
    }

    /// Display cells of one character (a grapheme cluster).
    public static func width(of ch: Character) -> Int {
        if ch == "\t" { return tabWidth }
        let scalars = ch.unicodeScalars
        guard let first = scalars.first else { return 0 }
        if first.value < 0x20 || (0x7F...0x9F).contains(first.value) { return 0 }
        if scalars.allSatisfy({ isZeroWidth($0) }) { return 0 }
        if isEmoji(ch) { return 2 }
        if isWide(first) { return 2 }
        return 1
    }

    static func isZeroWidth(_ s: Unicode.Scalar) -> Bool {
        switch s.properties.generalCategory {
        case .nonspacingMark, .enclosingMark, .format: return true
        default: return s.value == 0x200B
        }
    }

    static func isEmoji(_ ch: Character) -> Bool {
        let scalars = ch.unicodeScalars
        guard let first = scalars.first else { return false }
        if first.properties.isEmojiPresentation { return true }
        if (0x1F1E6...0x1F1FF).contains(first.value) { return true }          // a flag
        if scalars.contains(where: { $0.value == 0x20E3 }) { return true }    // a keycap
        if first.properties.isEmoji, scalars.contains(where: { $0.value == 0xFE0F || $0.value == 0x200D }) { return true }
        return false
    }

    static func isWide(_ s: Unicode.Scalar) -> Bool {
        let v = s.value
        switch v {
        case 0x1100...0x115F, 0x2E80...0x303E, 0x3041...0x33FF, 0x3400...0x4DBF, 0x4E00...0x9FFF,
             0xA000...0xA4CF, 0xA960...0xA97F, 0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE10...0xFE19,
             0xFE30...0xFE6F, 0xFF00...0xFF60, 0xFFE0...0xFFE6, 0x1B000...0x1B2FF, 0x1F200...0x1F2FF,
             0x20000...0x2FFFD, 0x30000...0x3FFFD: return true
        default: return false
        }
    }

    /// Scripts written without spaces between words: a line may break
    /// between two of these. Hangul is spaced, so it isn't here.
    static func isCJK(_ c: Character) -> Bool {
        guard let s = c.unicodeScalars.first else { return false }
        switch s.value {
        case 0x2E80...0x303F, 0x3040...0x30FF, 0x3100...0x312F, 0x3190...0x33FF, 0x3400...0x4DBF, 0x4E00...0x9FFF,
             0xF900...0xFAFF, 0xFE30...0xFE4F, 0xFF00...0xFFEF, 0x20000...0x3FFFD: return !isEmoji(c)
        default: return false
        }
    }
}
