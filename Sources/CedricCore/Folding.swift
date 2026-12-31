import Foundation

/// How a language's text folds (Text › Folding).
public enum FoldKind: Sendable, Equatable {
    /// No folding: plain text, CSV, diff, batch, .reg, HTML/XML (tags are
    /// for a later version).
    case none
    /// `{ }`, `[ ]`, `( )` outside strings and comments, plus multi-line
    /// block comments.
    case brackets
    /// A line followed by deeper-indented lines.
    case indentation
    /// INI / TOML `[section]` headers, each to the next.
    case sections
    /// Markdown ATX headings, each to the next heading of the same or a
    /// higher level (ATX, or a Setext heading's text line), outside fenced code.
    case headings
}

extension Language {
    public var foldKind: FoldKind {
        switch self {
        case .swift, .javascript, .typescript, .c, .css, .json, .powershell: return .brackets
        case .python, .yaml, .shell, .ruby, .sql: return .indentation
        case .ini: return .sections
        case .markdown: return .headings
        case .plain, .csv, .diff, .batch, .registry, .html, .xml, .calendar, .contact, .email: return .none
        }
    }
}

/// A foldable region: the header line stays visible, lines
/// `header + 1 … last` hide.
public struct FoldRegion: Equatable, Sendable {
    public var header: Int
    public var last: Int
    /// 1 for an outermost region (set by `allRegions`; 0 otherwise).
    public var depth: Int

    public init(header: Int, last: Int, depth: Int = 0) {
        self.header = header
        self.last = last
        self.depth = depth
    }
}

/// Finds fold regions on demand. "Does line L start a region?" reads line L
/// (and, for indentation, the next non-blank line); the region's end is found
/// only when it is folded, by a forward scan bounded to `scanLimit` lines.
/// `allRegions` (Fold All, Fold to Level) is one linear pass. Markdown is the
/// exception: the first heading scan records, once, which line starts each
/// Setext heading, and later scans read that.
///
/// Brackets and block comments come from the highlighter's tokens, so a
/// brace in a string or a comment never counts; the app passes its tab's
/// `HighlightEngine`, whose start-of-line states are already cached for
/// the visible lines. Not thread-safe (main thread, like the engine).
public final class FoldScanner {
    public static let scanLimit = 50_000
    /// The highlighter colours (and so tokenizes) only the first 20,000
    /// characters of a line; brackets past that aren't counted either.
    static let lineLimit = 20_000

    public let language: Language
    public let kind: FoldKind
    let text: NSString
    let index: LineIndex
    let engine: HighlightEngine
    let inFence: ((Int) -> Bool)?
    let tabWidth: Int
    private var tokens: [Token] = []
    private var units: [UInt16] = []
    /// Lines walked by the Setext pre-pass and the heading scans. Tests read it; it starts at 0.
    var scanSteps = 0
    /// Setext level (1 for `=`, 2 for `-`) of each line that starts such a heading, else nil.
    /// Nil until the first `boundaryLevel`; then one slot per line, for this snapshot.
    private var setextStart: [Int?]?

    public init(language: Language, text: NSString, index: LineIndex, engine: HighlightEngine? = nil,
                inFence: ((Int) -> Bool)? = nil, tabWidth: Int = 4) {
        self.language = language
        kind = language.foldKind
        self.text = text
        self.index = index
        self.engine = engine.flatMap { $0.language == language ? $0 : nil } ?? HighlightEngine(language: language)
        self.inFence = inFence
        self.tabWidth = max(1, tabWidth)
    }

    // MARK: Questions per line

    /// Whether line `line` starts a region (cheap: this line, and for
    /// indentation the next non-blank one). The region may still turn out
    /// empty (a bracket closed on the next line); `region(at:)` says.
    public func startsRegion(_ line: Int) -> Bool {
        guard line >= 0, line < index.lineCount else { return false }
        switch kind {
        case .none: return false
        case .brackets:
            let s = scanBrackets(line)
            return s.open > 0 || (s.endsInComment && !endsInComment(line - 1))
        case .indentation: return !startsInString(line) && indentStart(line) != nil
        case .sections: return isSection(line)
        case .headings: return headingLevel(line) != nil
        }
    }

    /// The region line `line` starts, its end found by a forward scan;
    /// nil when it starts none, it would hide nothing, or the end is more
    /// than `scanLimit` lines away.
    public func region(at line: Int) -> FoldRegion? {
        guard line >= 0, line < index.lineCount else { return nil }
        let r: FoldRegion?
        switch kind {
        case .none: r = nil
        case .brackets: r = bracketRegion(line)
        case .indentation: r = startsInString(line) ? nil : indentRegion(line, indents: nil, continuation: nil)
        case .sections: r = sectionRegion(line, sections: nil)
        case .headings: r = headingRegion(line)
        }
        guard let r, r.last > r.header else { return nil }
        return r
    }

    /// The innermost region that holds line `line` in its hidden part, or
    /// starts on it, looking up at most `scanLimit` lines.
    public func enclosingRegion(of line: Int, excluding skip: (FoldRegion) -> Bool = { _ in false }) -> FoldRegion? {
        if startsRegion(line), let r = region(at: line), !skip(r) { return r }
        var l = line - 1
        let stop = max(0, line - Self.scanLimit)
        while l >= stop {
            if startsRegion(l), let r = region(at: l), r.last >= line, !skip(r) { return r }
            l -= 1
        }
        return nil
    }

    // MARK: Every region (Fold All, Fold to Level)

    /// Every region, sorted by header, with its nesting depth (1 = outermost).
    public func allRegions() -> [FoldRegion] {
        var out: [FoldRegion] = []
        switch kind {
        case .none: return []
        case .brackets: out = allBracketRegions()
        case .indentation:
            let n = index.lineCount
            var indents = [Int?](repeating: nil, count: n)
            for l in 0..<n { indents[l] = indent(l) }
            let cont = language == .python ? pythonContinuations() : nil
            for l in 0..<n where cont?[l] != true && indentStart(l, indents: indents) != nil {
                if let r = indentRegion(l, indents: indents, continuation: cont), r.last > l { out.append(r) }
            }
        case .sections:
            let n = index.lineCount
            let sections = (0..<n).filter(isSection)
            for i in sections.indices {
                let line = sections[i]
                if let r = sectionRegion(line, sections: sections[(i + 1)...]), r.last > line { out.append(r) }
            }
        case .headings: out = allHeadingRegions()
        }
        out.sort { $0.header < $1.header }
        // Depth: how many regions hold each one (regions nest or are disjoint).
        var stack: [Int] = []
        for i in out.indices {
            while let top = stack.last, top < out[i].header { stack.removeLast() }
            out[i].depth = stack.count + 1
            stack.append(out[i].last)
        }
        return out
    }

    // MARK: Lines

    private func loadUnits(_ line: Int) -> Int {
        let r = index.contentRange(ofLine: line)
        let len = min(r.length, Self.lineLimit)
        if units.count < len { units = [UInt16](repeating: 0, count: max(len, 256)) }
        if len > 0 { units.withUnsafeMutableBufferPointer { text.getCharacters($0.baseAddress!, range: NSRange(location: r.location, length: len)) } }
        return len
    }

    /// Leading whitespace width (tabs to `tabWidth` stops); nil for a blank line.
    func indent(_ line: Int) -> Int? {
        let r = index.contentRange(ofLine: line)
        var w = 0
        var i = r.location
        let end = NSMaxRange(r)
        while i < end {
            let c = text.character(at: i)
            if c == 32 { w += 1 } else if c == 9 { w = (w / tabWidth + 1) * tabWidth } else if c == 13 { } else { return w }
            i += 1
        }
        return nil
    }

    private func firstNonSpace(_ line: Int) -> (UInt16, Int)? {
        let r = index.contentRange(ofLine: line)
        var i = r.location
        while i < NSMaxRange(r) {
            let c = text.character(at: i)
            if c != 32 && c != 9 { return (c, i - r.location) }
            i += 1
        }
        return nil
    }

    // MARK: Brackets and block comments

    private static let skipKinds: Set<TokenKind> = [.string, .comment, .key]

    /// The line's brackets outside strings and comments: how many of its
    /// openers are still open at its end, and whether it ends inside a
    /// block comment.
    private func scanBrackets(_ line: Int, visit: ((Int) -> Void)? = nil) -> (open: Int, endsInComment: Bool) {
        let states = engine.lineTokens(line, in: text, index: index, into: &tokens)
        let len = loadUnits(line)
        var depth = 0
        var t = 0
        var i = 0
        while i < len {
            while t < tokens.count, tokens[t].end <= i { t += 1 }
            if t < tokens.count, tokens[t].start <= i, Self.skipKinds.contains(tokens[t].kind) {
                i = tokens[t].end
                continue
            }
            let c = units[i]
            if c == C.lbrace || c == C.lbracket || c == C.lparen {
                depth += 1
                visit?(1)
            } else if c == C.rbrace || c == C.rbracket || c == C.rparen {
                if depth > 0 { depth -= 1 }
                visit?(-1)
            }
            i += 1
        }
        return (depth, lineEndsInComment(len: len, states: states))
    }

    /// Ends inside a block comment: the line's last token is a comment that
    /// runs to its end and the tokenizer carries a state to the next line.
    /// A blank line keeps the line above's answer (a short look up).
    private func lineEndsInComment(len: Int, states: (start: UInt32, end: UInt32)) -> Bool {
        guard states.end != 0 else { return false }
        if let last = tokens.last { return last.kind == .comment && last.end >= len }
        return false
    }

    func endsInComment(_ line: Int) -> Bool {
        var l = line
        var steps = 0
        while l >= 0, steps < 1000 {
            let states = engine.lineTokens(l, in: text, index: index, into: &tokens)
            guard states.end != 0 else { return false }
            if !tokens.isEmpty {
                let len = min(index.contentRange(ofLine: l).length, Self.lineLimit)
                return lineEndsInComment(len: len, states: states)
            }
            // Blank (or token-less) line with a state open: as the line above.
            if states.start != states.end { return false }
            l -= 1
            steps += 1
        }
        return false
    }

    private func bracketRegion(_ line: Int) -> FoldRegion? {
        let s = scanBrackets(line)
        if s.open > 0 {
            var depth = s.open
            let stop = min(index.lineCount, line + 1 + Self.scanLimit)
            var m = line + 1
            while m < stop {
                var closedAt = false
                _ = scanBrackets(m) { d in
                    guard !closedAt else { return }
                    depth += d
                    if depth == 0 { closedAt = true }
                }
                if closedAt { return FoldRegion(header: line, last: m - 1) }
                m += 1
            }
            return nil
        }
        if s.endsInComment, !endsInComment(line - 1) { return commentRegion(line) }
        return nil
    }

    /// A block comment from `line`: through its closing line when nothing
    /// but whitespace follows the close, else up to the line before.
    private func commentRegion(_ line: Int) -> FoldRegion? {
        let stop = min(index.lineCount, line + 1 + Self.scanLimit)
        var m = line + 1
        while m < stop {
            if !endsInComment(m) {
                _ = engine.lineTokens(m, in: text, index: index, into: &tokens)
                let len = loadUnits(m)
                var closeEnd = 0
                if let c = tokens.first(where: { $0.kind == .comment }) { closeEnd = c.end }
                var restBlank = true
                var i = closeEnd
                while i < len { if units[i] != 32 && units[i] != 9 && units[i] != 13 { restBlank = false; break }; i += 1 }
                return FoldRegion(header: line, last: restBlank ? m : m - 1)
            }
            m += 1
        }
        return nil
    }

    private func allBracketRegions() -> [FoldRegion] {
        var out: [FoldRegion] = []
        // Open brackets: the line each opened on, and whether it is the
        // region opener of that line (the outermost still open at its end).
        var stack: [(line: Int, region: Bool)] = []
        var commentStart: Int?
        var prevInComment = false
        let n = index.lineCount
        for l in 0..<n {
            let s = scanBrackets(l) { d in
                if d > 0 {
                    stack.append((l, false))
                } else if let top = stack.popLast(), top.region, l - 1 > top.line {
                    out.append(FoldRegion(header: top.line, last: l - 1))
                }
            }
            // The lowest bracket this line left open (they sit on top of the stack).
            var k = stack.count
            while k > 0, stack[k - 1].line == l { k -= 1 }
            if k < stack.count { stack[k].region = true }
            // Block comments: a run of lines ending inside one.
            var inComment = s.endsInComment
            if !inComment, tokens.isEmpty, prevInComment {
                // A blank line inside a comment carries the state on.
                let st = engine.lineTokens(l, in: text, index: index, into: &tokens)
                inComment = st.end != 0 && st.start == st.end
            }
            if inComment, !prevInComment, s.open == 0 { commentStart = l }
            if !inComment, prevInComment, let c = commentStart {
                commentStart = nil
                if let r = commentRegion(c), r.last > c { out.append(r) }
            }
            if !inComment { commentStart = nil }
            prevInComment = inComment
        }
        return out
    }

    // MARK: Indentation

    /// The line's indent when the next non-blank line is deeper (YAML: or
    /// a "- " item under a "key:" at the same indent).
    private func indentStart(_ line: Int, indents: [Int?]? = nil) -> Int? {
        func ind(_ l: Int) -> Int? { indents.map { $0[l] } ?? indent(l) }
        guard let i = ind(line) else { return nil }
        let stop = min(index.lineCount, line + 1 + 1000)
        var m = line + 1
        while m < stop {
            if let j = ind(m) {
                if j > i { return i }
                if j == i, yamlListUnderKey(line, m) { return i }
                return nil
            }
            m += 1
        }
        return nil
    }

    private func yamlListUnderKey(_ key: Int, _ item: Int) -> Bool {
        guard language == .yaml else { return false }
        let k = index.contentRange(ofLine: key)
        let trimmed = text.substring(with: k).trimmingCharacters(in: .whitespaces)
        guard trimmed.hasSuffix(":"), !trimmed.hasPrefix("-") else { return false }
        guard let (c, at) = firstNonSpace(item), c == C.minus else { return false }
        let r = index.contentRange(ofLine: item)
        return r.length == at + 1 || (at + 1 < r.length && (text.character(at: r.location + at + 1) == 32 || text.character(at: r.location + at + 1) == 9))
    }

    private func isYAMLItem(_ line: Int, indent i: Int) -> Bool {
        guard let (c, at) = firstNonSpace(line), c == C.minus, at == i else { return false }
        let r = index.contentRange(ofLine: line)
        return r.length == at + 1 || text.character(at: r.location + at + 1) == 32
    }

    /// Python: lines that start inside a triple-quoted string belong to
    /// the block above whatever their indent.
    private func pythonContinuations() -> [Bool] {
        let n = index.lineCount
        var out = [Bool](repeating: false, count: n)
        for l in 0..<n { out[l] = engine.lineTokens(l, in: text, index: index, into: &tokens).start != 0 }
        return out
    }

    /// Python: the line starts inside a triple-quoted string.
    private func startsInString(_ line: Int) -> Bool {
        language == .python && engine.lineTokens(line, in: text, index: index, into: &tokens).start != 0
    }

    private func indentRegion(_ line: Int, indents: [Int?]?, continuation: [Bool]?) -> FoldRegion? {
        func ind(_ l: Int) -> Int? { indents.map { $0[l] } ?? indent(l) }
        guard let i = indentStart(line, indents: indents) else { return nil }
        let listUnderKey = language == .yaml && {
            var m = line + 1
            while m < index.lineCount, ind(m) == nil { m += 1 }
            return m < index.lineCount && ind(m) == i && yamlListUnderKey(line, m)
        }()
        var last = line
        let stop = min(index.lineCount, line + 1 + Self.scanLimit)
        var m = line + 1
        while m < stop {
            let inString = language == .python && (continuation.map { $0[m] } ?? (engine.lineTokens(m, in: text, index: index, into: &tokens).start != 0))
            if inString { last = m; m += 1; continue }
            guard let j = ind(m) else { m += 1; continue }
            if j > i || (listUnderKey && j == i && isYAMLItem(m, indent: i)) { last = m; m += 1; continue }
            return FoldRegion(header: line, last: last)
        }
        return m >= index.lineCount ? FoldRegion(header: line, last: last) : nil
    }

    // MARK: INI / TOML sections

    func isSection(_ line: Int) -> Bool {
        guard let (c, _) = firstNonSpace(line), c == C.lbracket else { return false }
        return text.substring(with: index.contentRange(ofLine: line)).trimmingCharacters(in: .whitespaces).hasSuffix("]")
    }

    private func lastNonBlank(from end: Int, above header: Int) -> Int {
        var l = end
        while l > header, indent(l) == nil { l -= 1 }
        return l
    }

    // Restore must reach the boundary before trimming blank lines. Only EOF
    // can be reached exactly at the exclusive scan stop.
    private func boundedRegion(header: Int, before next: Int) -> FoldRegion? {
        let stop = min(index.lineCount, header + 1 + Self.scanLimit)
        if next >= stop, stop < index.lineCount { return nil }
        return FoldRegion(header: header, last: lastNonBlank(from: next - 1, above: header))
    }

    private func sectionRegion(_ line: Int, sections following: ArraySlice<Int>?) -> FoldRegion? {
        guard isSection(line) else { return nil }
        if let following {
            return boundedRegion(header: line, before: following.first ?? index.lineCount)
        }
        let stop = min(index.lineCount, line + 1 + Self.scanLimit)
        var m = line + 1
        while m < stop, !isSection(m) { m += 1 }
        return boundedRegion(header: line, before: m)
    }

    // MARK: Markdown headings

    /// The ATX heading level (1–6) of a line outside fenced code, else nil.
    func headingLevel(_ line: Int) -> Int? {
        let r = index.contentRange(ofLine: line)
        guard r.length > 0 else { return nil }
        var i = r.location
        let end = NSMaxRange(r)
        var spaces = 0
        while i < end, text.character(at: i) == 32, spaces < 4 { i += 1; spaces += 1 }
        guard spaces <= 3, i < end, text.character(at: i) == C.hash else { return nil }
        var level = 0
        while i < end, text.character(at: i) == C.hash { level += 1; i += 1 }
        guard level <= 6, i == end || text.character(at: i) == 32 || text.character(at: i) == 9 else { return nil }
        if let inFence, inFence(line) { return nil }
        return level
    }

    private func headingRegion(_ line: Int) -> FoldRegion? {
        guard let h = headingLevel(line) else { return nil }
        let stop = min(index.lineCount, line + 1 + Self.scanLimit)
        var m = line + 1
        while m < stop {
            scanSteps += 1
            if let k = boundaryLevel(m), k <= h { break }
            m += 1
        }
        if m == stop, stop < index.lineCount { return nil }
        return FoldRegion(header: line, last: lastNonBlank(from: m - 1, above: line))
    }

    private func allHeadingRegions() -> [FoldRegion] {
        var out: [FoldRegion] = []
        var stack: [(line: Int, level: Int)] = []
        func close(before next: Int) {
            let top = stack.removeLast()
            if let r = boundedRegion(header: top.line, before: next), r.last > top.line { out.append(r) }
        }
        for l in 0..<index.lineCount {
            scanSteps += 1
            guard let h = boundaryLevel(l) else { continue }
            while let top = stack.last, top.level >= h { close(before: l) }
            // A Setext heading ends the regions above it but is not itself foldable.
            if headingLevel(l) != nil { stack.append((l, h)) }
        }
        while !stack.isEmpty { close(before: index.lineCount) }
        return out
    }

    /// The level that ends a heading region at `line`: an ATX heading, or
    /// the first line of a Setext heading (`=` is 1, `-` is 2).
    private func boundaryLevel(_ line: Int) -> Int? {
        if let level = headingLevel(line) { return level }
        let starts = setextStarts()
        guard line >= 0, line < starts.count else { return nil }
        return starts[line]
    }

    /// One pass over every line. `runStart` is the first line of the open
    /// paragraph, or nil. `inListOrQuote` stays set after a list item or a
    /// block quote, so a lazy continuation is not Setext text. `blankSeen`
    /// is true from a blank line until the next non-blank line.
    /// Precedence on each line: a fence, then a blank, then an HTML block,
    /// then an ATX heading, then the rest.
    /// A fence line closes the run and opens nothing. It does not clear
    /// `inListOrQuote`, an HTML block, or `inLinkRef`. When `inListOrQuote`
    /// is already set, `fenceInContainer` sticks on and no later line records
    /// a Setext start: the fence's close is not knowable from `inFence`.
    /// A blank line closes the run, ends `htmlUntilBlank` (a `<` line that is
    /// not types 1-5), and ends `inLinkRef`. It does not end `htmlMarker`.
    /// An HTML block is decided before list or quote handling, including
    /// while `inListOrQuote` is set. A line of 0-3 spaces then `<` opens one.
    /// While it is open, every line records nothing and opens no run. Types
    /// 1-5 stay open across blank lines and end on the closer line, which
    /// records nothing: `<script` / `<pre` / `<style` / `<textarea`
    /// (case-insensitive; the next character is `>`, a space, a tab, or the
    /// end of the line) at the matching `</script>` / `</pre>` / `</style>` /
    /// `</textarea>`; `<!--` at `-->`; `<?` at `?>`; `<!` and an ASCII letter
    /// at `>`; `<![CDATA[` at `]]>`. The opening line counts. Any other `<`
    /// line ends only at a blank line. An ATX heading or a fence does not
    /// end an HTML block.
    /// An ATX heading closes the run, opens nothing, and clears
    /// `inListOrQuote`. It does not end `inLinkRef`.
    /// An underline under an open run closes the run and, unless
    /// `fenceInContainer` is set, marks that first line as the Setext heading.
    /// The underline wins when the line is also a thematic break. Any other
    /// thematic break closes the run and opens nothing. One at column 0
    /// (no leading spaces) clears `inListOrQuote`.
    /// A list item or a block quote closes the run, opens nothing, and sets
    /// `inListOrQuote`. A thematic break is not a list item (`* * *`, `- - -`).
    /// While `inListOrQuote` or `inLinkRef` is set, no line opens or extends
    /// a run and no start is recorded. `inListOrQuote` stays set across a lazy
    /// line, a further item or quote, a fence, and a blank line followed by a
    /// line indented at least one column. After a blank line, a line at column
    /// 0 that is not an item or a quote clears it, and that line is then
    /// ordinary: it may open a run.
    /// A link reference definition (`^ {0,3}\[[^\]]+\]:`) while a run is open
    /// is ordinary continuation. With no run open it sets `inLinkRef` and
    /// opens nothing until the next blank line.
    /// A line indented 4 or more columns continues an open run and is
    /// indented code when none is open. Any other line continues the run or
    /// opens one here.
    /// Setext heading level per line that starts one, else nil. Read by the golden test only.
    var setextStartLevels: [Int?] { setextStarts() }

    private func setextStarts() -> [Int?] {
        if let setextStart { return setextStart }
        let n = index.lineCount
        var starts = [Int?](repeating: nil, count: n)
        var runStart: Int?
        var inListOrQuote = false
        var blankSeen = false
        var htmlUntilBlank = false
        var htmlMarker: String?
        var inLinkRef = false
        var fenceInContainer = false
        // Lines of a leading front-matter block (line 0 through its closing line, found by the shared
        // ProseMask.frontMatterEnd) are never Setext text or underline; the scan restarts after them.
        var firstLine = 0
        if let end = ProseMask.frontMatterEnd(text) {
            while firstLine < n, index.contentRange(ofLine: firstLine).location < end { firstLine += 1 }
        }
        for line in firstLine..<n {
            scanSteps += 1
            if let inFence, inFence(line) {
                // A fence delimiter (or a line `inFence` reports) inside a list or quote.
                if inListOrQuote { fenceInContainer = true }
                runStart = nil
                blankSeen = false
                continue
            }
            guard let width = indent(line) else {
                runStart = nil
                blankSeen = true
                htmlUntilBlank = false
                inLinkRef = false
                continue
            }
            if htmlUntilBlank || htmlMarker != nil {
                runStart = nil
                blankSeen = false
                if let marker = htmlMarker, lineContains(line, marker) { htmlMarker = nil }
                continue
            }
            if let run = htmlRun(line) {
                runStart = nil
                blankSeen = false
                switch run {
                case .untilBlank:
                    htmlUntilBlank = true
                case .until(let marker):
                    if !lineContains(line, marker) { htmlMarker = marker }
                }
                continue
            }
            if headingLevel(line) != nil {
                runStart = nil
                inListOrQuote = false
                blankSeen = false
                continue
            }
            if inLinkRef {
                runStart = nil
                blankSeen = false
                continue
            }
            let thematic = isThematicBreak(line)
            // A thematic break is not a list item, so "* * *" and "- - -" do not set the container.
            let marker = !thematic && isListItemOrBlockQuote(line)
            let leavesAfterBlank = blankSeen && width == 0 && !marker
            let columnZeroBreak = thematic && width == 0
            if inListOrQuote, leavesAfterBlank || columnZeroBreak {
                inListOrQuote = false
            }
            if inListOrQuote {
                runStart = nil
                blankSeen = false
                continue
            }
            if let start = runStart, let level = underlineLevel(line) {
                if !fenceInContainer { starts[start] = level }
                runStart = nil
                blankSeen = false
                continue
            }
            if thematic {
                runStart = nil
                blankSeen = false
                continue
            }
            if marker {
                runStart = nil
                inListOrQuote = true
                blankSeen = false
                continue
            }
            if runStart == nil, isLinkReferenceDefinition(line) {
                inLinkRef = true
                blankSeen = false
                continue
            }
            blankSeen = false
            if width >= 4 { continue }
            if runStart == nil { runStart = line }
        }
        setextStart = starts
        return starts
    }

    /// 1 for a line of `=`, 2 for a line of `-`, else nil. Up to 3 leading
    /// spaces, then a run of only that mark, then only trailing spaces or tabs.
    private func underlineLevel(_ line: Int) -> Int? {
        let r = index.contentRange(ofLine: line)
        guard r.length > 0 else { return nil }
        var i = r.location
        let end = NSMaxRange(r)
        var spaces = 0
        while i < end, text.character(at: i) == C.space, spaces < 4 { i += 1; spaces += 1 }
        guard spaces <= 3, i < end else { return nil }
        let mark = text.character(at: i)
        guard mark == C.eq || mark == C.minus else { return nil }
        while i < end, text.character(at: i) == mark { i += 1 }
        while i < end, C.isSpace(text.character(at: i)) { i += 1 }
        guard i == end else { return nil }
        return mark == C.eq ? 1 : 2
    }

    /// CommonMark 0.31.2 section 4.1: 0-3 leading spaces, then 3 or more of
    /// one of `-`, `*`, or `_`, with only spaces or tabs between and after them.
    private func isThematicBreak(_ line: Int) -> Bool {
        let r = index.contentRange(ofLine: line)
        guard r.length > 0 else { return false }
        var i = r.location
        let end = NSMaxRange(r)
        var spaces = 0
        while i < end, text.character(at: i) == C.space, spaces < 4 { i += 1; spaces += 1 }
        guard spaces <= 3, i < end else { return false }
        let mark = text.character(at: i)
        guard mark == C.minus || mark == C.star || mark == C.underscore else { return false }
        var count = 0
        while i < end {
            let c = text.character(at: i)
            if c == mark {
                count += 1
            } else if c != C.space && c != C.tab {
                return false
            }
            i += 1
        }
        return count >= 3
    }

    /// Up to 3 leading spaces, then `>`, or `-`/`+`/`*` or 1–9 digits
    /// then `.` or `)`, with a space, a tab, or the end of the line after the marker.
    private func isListItemOrBlockQuote(_ line: Int) -> Bool {
        let r = index.contentRange(ofLine: line)
        var i = r.location
        let end = NSMaxRange(r)
        var spaces = 0
        while i < end, text.character(at: i) == C.space, spaces < 4 { i += 1; spaces += 1 }
        guard spaces <= 3, i < end else { return false }
        let c = text.character(at: i)
        if c == C.gt { return true }
        if c == C.minus || c == C.plus || c == C.star {
            let n = i + 1
            if n == end { return true }
            let next = text.character(at: n)
            return next == C.space || next == C.tab
        }
        guard C.isDigit(c) else { return false }
        var j = i
        var digits = 0
        while j < end, digits < 9, C.isDigit(text.character(at: j)) { j += 1; digits += 1 }
        guard j < end, digits >= 1 else { return false }
        let delim = text.character(at: j)
        guard delim == C.dot || delim == C.rparen else { return false }
        let n = j + 1
        if n == end { return true }
        let next = text.character(at: n)
        return next == C.space || next == C.tab
    }

    /// `^ {0,3}\[[^\]]+\]:` — a link reference definition, not Setext text.
    /// Any text may follow the colon, including none.
    private func isLinkReferenceDefinition(_ line: Int) -> Bool {
        let r = index.contentRange(ofLine: line)
        guard r.length > 0 else { return false }
        var i = r.location
        let end = NSMaxRange(r)
        var spaces = 0
        while i < end, text.character(at: i) == C.space, spaces < 4 { i += 1; spaces += 1 }
        guard spaces <= 3, i < end, text.character(at: i) == C.lbracket else { return false }
        i += 1
        let label = i
        while i < end, text.character(at: i) != C.rbracket { i += 1 }
        guard i > label, i + 1 < end, text.character(at: i) == C.rbracket,
              text.character(at: i + 1) == C.colon else { return false }
        return true
    }

    /// How an HTML block that started on this line ends. Types 1-5 name the
    /// closer the block runs through; any other `^ {0,3}<` line runs until a
    /// blank line (types 6 and 7, and any other `<` line).
    private enum HtmlRun {
        case untilBlank
        case until(String)
    }

    /// `^ {0,3}<`, classified. Nil when the line is not an HTML block start.
    private func htmlRun(_ line: Int) -> HtmlRun? {
        let r = index.contentRange(ofLine: line)
        guard r.length > 0 else { return nil }
        var i = r.location
        let end = NSMaxRange(r)
        var spaces = 0
        while i < end, text.character(at: i) == C.space, spaces < 4 { i += 1; spaces += 1 }
        guard spaces <= 3, i < end, text.character(at: i) == C.lt else { return nil }
        if let close = type1Close(i, end, "textarea", "</textarea>") { return .until(close) }
        if let close = type1Close(i, end, "script", "</script>") { return .until(close) }
        if let close = type1Close(i, end, "style", "</style>") { return .until(close) }
        if let close = type1Close(i, end, "pre", "</pre>") { return .until(close) }
        if hasASCIIPrefix(i, end, "<!--", fold: false) { return .until("-->") }
        if hasASCIIPrefix(i, end, "<?", fold: false) { return .until("?>") }
        if hasASCIIPrefix(i, end, "<![CDATA[", fold: false) { return .until("]]>") }
        if i + 2 < end, text.character(at: i + 1) == C.bang, C.isAlpha(text.character(at: i + 2)) {
            return .until(">")
        }
        return .untilBlank
    }

    /// Type 1: `<` + `name` (case-insensitive), then `>`, space, tab, or end of line.
    private func type1Close(_ start: Int, _ end: Int, _ name: String, _ close: String) -> String? {
        var j = start
        guard j < end, text.character(at: j) == C.lt else { return nil }
        j += 1
        for u in name.utf16 {
            guard j < end, C.lower(text.character(at: j)) == u else { return nil }
            j += 1
        }
        if j >= end { return close }
        let c = text.character(at: j)
        if c == C.gt || c == C.space || c == C.tab { return close }
        return nil
    }

    private func hasASCIIPrefix(_ start: Int, _ end: Int, _ ascii: String, fold: Bool) -> Bool {
        var i = start
        for u in ascii.utf16 {
            if i >= end { return false }
            let c = text.character(at: i)
            if (fold ? C.lower(c) : c) != (fold ? C.lower(u) : u) { return false }
            i += 1
        }
        return true
    }

    /// Whether `line` contains `ascii`, ASCII case-insensitive.
    private func lineContains(_ line: Int, _ ascii: String) -> Bool {
        let r = index.contentRange(ofLine: line)
        let n = ascii.utf16.count
        guard n > 0, r.length >= n else { return false }
        let end = NSMaxRange(r)
        var i = r.location
        let last = end - n
        while i <= last {
            var k = 0
            var matched = true
            for u in ascii.utf16 {
                if C.lower(text.character(at: i + k)) != C.lower(u) {
                    matched = false
                    break
                }
                k += 1
            }
            if matched { return true }
            i += 1
        }
        return false
    }
}

/// The folded regions of a document, as character ranges: each from the
/// start of the line after its header to the end of its last hidden line
/// (newline included). Folds may nest (an inner fold stays folded inside
/// an outer one). `hidden` is their union, merged, for the per-paragraph
/// "is this hidden?" question during layout (a binary search).
public struct FoldState: Equatable, Sendable {
    public private(set) var folds: [NSRange] = []
    public private(set) var hidden: [NSRange] = []

    public init(_ folds: [NSRange] = []) {
        add(contentsOf: folds)
    }

    public var isEmpty: Bool { folds.isEmpty }

    public mutating func add(_ r: NSRange) {
        add(contentsOf: [r])
    }

    /// Returns the earliest newly folded offset, or nil if nothing changed.
    @discardableResult
    public mutating func add(contentsOf ranges: [NSRange]) -> Int? {
        guard !ranges.isEmpty else { return nil }
        var seen = Set(folds)
        var first: Int?
        for r in ranges where r.length > 0 && seen.insert(r).inserted {
            folds.append(r)
            first = min(first ?? r.location, r.location)
        }
        guard let first else { return nil }
        folds.sort { $0.location != $1.location ? $0.location < $1.location : $0.length > $1.length }
        rebuild()
        return first
    }

    public mutating func remove(_ r: NSRange) {
        folds.removeAll { $0 == r }
        rebuild()
    }

    public mutating func removeAll() {
        folds = []
        hidden = []
    }

    private mutating func rebuild() {
        var out: [NSRange] = []
        for f in folds {
            if let last = out.last, f.location <= NSMaxRange(last) {
                out[out.count - 1] = NSUnionRange(last, f)
            } else {
                out.append(f)
            }
        }
        hidden = out
    }

    /// The merged hidden range holding `offset`, if any.
    public func hiddenRange(containing offset: Int) -> NSRange? {
        var lo = 0, hi = hidden.count - 1
        while lo <= hi {
            let mid = (lo + hi) / 2
            let r = hidden[mid]
            if offset < r.location { hi = mid - 1 } else if offset >= NSMaxRange(r) { lo = mid + 1 } else { return r }
        }
        return nil
    }

    public func isHidden(_ offset: Int) -> Bool { hiddenRange(containing: offset) != nil }

    /// A caret at `p` would be in hidden text. `length`: the document's;
    /// `endsWithNewline`: whether it ends in "\n" (then the end is the
    /// empty last line, visible; else the end of the last line).
    public func caretIsHidden(_ p: Int, length: Int, endsWithNewline: Bool) -> NSRange? {
        if let h = hiddenRange(containing: p) { return h }
        if p == length, !endsWithNewline, let h = hidden.last, NSMaxRange(h) == length { return h }
        return nil
    }

    /// Where a caret moved by a key to `p` (from `old`) goes: past the
    /// hidden text in the direction it moved, to the line after it (or
    /// the end of the header line when nothing visible follows).
    public func navigationTarget(_ p: Int, from old: Int, length: Int, endsWithNewline: Bool) -> Int {
        guard let h = caretIsHidden(p, length: length, endsWithNewline: endsWithNewline) else { return p }
        let after = NSMaxRange(h)
        if p >= old, after < length || (after == length && endsWithNewline) { return after }
        return max(0, h.location - 1)
    }

    /// The folds a selection change to `range` should open: those holding
    /// one of its ends (a whole fold inside a selection stays folded).
    public func foldsToOpen(for range: NSRange, length: Int, endsWithNewline: Bool) -> [NSRange] {
        var out: [NSRange] = []
        func take(_ inside: (NSRange) -> Bool) {
            for f in folds where inside(f) && !out.contains(f) { out.append(f) }
        }
        let s = range.location, e = NSMaxRange(range)
        if range.length == 0 {
            guard caretIsHidden(s, length: length, endsWithNewline: endsWithNewline) != nil else { return [] }
            take { ($0.location <= s && s < NSMaxRange($0)) || (s == length && NSMaxRange($0) == length) }
            return out
        }
        // A selection's start in hidden text, or its end strictly inside a fold.
        if isHidden(s) { take { $0.location <= s && s < NSMaxRange($0) } }
        take { $0.location < e && e < NSMaxRange($0) }
        return out
    }

    /// The folds a delete key at the empty caret `p` would join to the
    /// caret's line by taking the line break between them: the one that ends
    /// before the caret (`backward`), or the one that starts on the next line.
    /// They open first, and nothing is deleted unseen (hunt30-15).
    public func foldsJoinedByDelete(at p: Int, backward: Bool) -> [NSRange] {
        let inside = backward ? p - 1 : p + 1
        guard let h = hiddenRange(containing: inside), backward ? NSMaxRange(h) == p : h.location == inside else { return [] }
        return folds.filter { NSLocationInRange(inside, $0) }
    }

    /// Follows an edit that replaced `oldRange` with `newLength`
    /// characters. Folds after it stay, folds before it shift, and a fold
    /// the edit touches opens: inside it, across its header line's
    /// newline, or a line break typed at the end of its header line.
    /// Text appended at the end of a document whose last fold runs to
    /// the end opens it too (it would join the hidden last line).
    /// Returns whether anything opened.
    @discardableResult
    public mutating func adjust(oldRange: NSRange, newLength: Int, insertsNewline: Bool, oldLength: Int) -> Bool {
        guard !folds.isEmpty else { return false }
        let delta = newLength - oldRange.length
        let a = oldRange.location, b = NSMaxRange(oldRange)
        var opened = false
        var out: [NSRange] = []
        for f in folds {
            let headerEnd = f.location - 1 // the header line's "\n"
            if b <= headerEnd && !(oldRange.length == 0 && a == headerEnd && insertsNewline) {
                out.append(NSRange(location: f.location + delta, length: f.length))
            } else if a >= NSMaxRange(f) && !(a == oldLength && NSMaxRange(f) == oldLength) {
                out.append(f)
            } else {
                opened = true
            }
        }
        folds = out
        rebuild()
        return opened
    }
}
