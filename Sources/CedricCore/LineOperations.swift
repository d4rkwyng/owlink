import Foundation

/// One edit to apply: replace `range` with `replacement`, then select
/// `selection` (in the edited text).
public struct TextEdit: Equatable, Sendable {
    public var range: NSRange
    public var replacement: String
    public var selection: NSRange

    public init(range: NSRange, replacement: String, selection: NSRange) {
        self.range = range
        self.replacement = replacement
        self.selection = selection
    }

    /// The edit applied to `text` (for tests and previews).
    public func applied(to text: String) -> String {
        (text as NSString).replacingCharacters(in: range, with: replacement)
    }
}

/// How a language writes a comment, for Toggle Comment.
public struct CommentSyntax: Equatable, Sendable {
    /// "//" or "#": put in front of each line.
    public var line: String?
    /// "/*", "*/" or "<!--", "-->": around the lines.
    public var block: (start: String, end: String)?

    public init(line: String? = nil, block: (start: String, end: String)? = nil) {
        self.line = line
        self.block = block
    }

    public static func == (a: CommentSyntax, b: CommentSyntax) -> Bool {
        a.line == b.line && a.block?.start == b.block?.start && a.block?.end == b.block?.end
    }
}

extension Language {
    /// How this language comments, or nil (plain text, JSON).
    public var commentSyntax: CommentSyntax? {
        switch self {
        case .swift, .javascript, .typescript, .c: return CommentSyntax(line: "//")
        case .python, .yaml, .shell, .ruby, .powershell: return CommentSyntax(line: "#")
        case .batch: return CommentSyntax(line: "REM")
        case .registry: return CommentSyntax(line: ";")
        case .css: return CommentSyntax(block: ("/*", "*/"))
        case .html, .markdown, .xml: return CommentSyntax(block: ("<!--", "-->"))
        case .sql: return CommentSyntax(line: "--")
        case .ini: return CommentSyntax(line: "#")
        case .plain, .json, .diff, .csv, .calendar, .contact, .email: return nil
        }
    }
}

/// Duplicate, move, delete and comment whole lines: pure functions from
/// the text and the selection to one `TextEdit`. They touch only the lines
/// of the selection (and one neighbour for a move), so they cost the same
/// in a big document.
public enum LineOperations {
    /// The whole lines the selection touches, newline of the last one
    /// included. A selection ending at the very start of a line doesn't
    /// take that line (as when whole lines are selected by dragging).
    public static func lineBlock(_ sel: NSRange, in text: NSString) -> NSRange {
        var end = NSMaxRange(sel)
        if sel.length > 0, end > sel.location, end <= text.length, isLineBreak(text, before: end) { end -= 1 }
        let first = text.lineRange(for: NSRange(location: min(sel.location, text.length), length: 0))
        let last = text.lineRange(for: NSRange(location: min(max(end, sel.location), text.length), length: 0))
        return NSRange(location: first.location, length: NSMaxRange(last) - first.location)
    }

    private static func endsWithNewline(_ r: NSRange, _ text: NSString) -> Bool {
        r.length > 0 && isLineBreak(text, before: NSMaxRange(r))
    }

    /// LF, CR, NEL, U+2028 or U+2029, the breaks `NSString.lineRange` uses.
    /// A CR followed by LF is not a break on its own: CRLF is one break, and
    /// a selection that stops between them is still on that line.
    private static func isLineBreak(_ text: NSString, before end: Int) -> Bool {
        let unit = text.character(at: end - 1)
        if unit == 13, end < text.length, text.character(at: end) == 10 { return false }
        return unit == 10 || unit == 13 || unit == 0x85 || unit == 0x2028 || unit == 0x2029
    }

    /// Copies the selected lines below themselves; the selection moves to
    /// the copy.
    public static func duplicate(_ sel: NSRange, in text: NSString) -> TextEdit {
        let block = lineBlock(sel, in: text)
        let body = text.substring(with: block)
        let insertion: String, at: Int, shift: Int
        if endsWithNewline(block, text) {
            insertion = body
            at = NSMaxRange(block)
            shift = block.length
        } else {
            // The last line has no newline: add one between the copies.
            insertion = "\n" + body
            at = NSMaxRange(block)
            shift = block.length + 1
        }
        return TextEdit(range: NSRange(location: at, length: 0), replacement: insertion,
                        selection: NSRange(location: sel.location + shift, length: sel.length))
    }

    /// Swaps the selected lines with the line above; nil on the first line.
    public static func moveUp(_ sel: NSRange, in text: NSString) -> TextEdit? {
        let block = lineBlock(sel, in: text)
        guard block.location > 0 else { return nil }
        let above = text.lineRange(for: NSRange(location: block.location - 1, length: 0))
        var b = text.substring(with: block)
        var a = text.substring(with: above)
        if !endsWithNewline(block, text) {
            // Moving the last line up: it takes the line above's break (hunt30-30: that may be U+2028).
            b.append(a.removeLast())
        }
        let span = NSRange(location: above.location, length: NSMaxRange(block) - above.location)
        return TextEdit(range: span, replacement: b + a,
                        selection: NSRange(location: sel.location - above.length, length: sel.length))
    }

    /// Swaps the selected lines with the line below; nil on the last line.
    public static func moveDown(_ sel: NSRange, in text: NSString) -> TextEdit? {
        let block = lineBlock(sel, in: text)
        guard NSMaxRange(block) < text.length, endsWithNewline(block, text) else { return nil }
        let below = text.lineRange(for: NSRange(location: NSMaxRange(block), length: 0))
        var b = text.substring(with: block)
        var a = text.substring(with: below)
        if !endsWithNewline(below, text) {
            // The line below is the last one, without a break: it takes the moved lines' last one.
            a.append(b.removeLast())
        }
        let span = NSRange(location: block.location, length: NSMaxRange(below) - block.location)
        let start = sel.location + (a as NSString).length
        // The moved lines may have given their last break away.
        return TextEdit(range: span, replacement: a + b,
                        selection: NSRange(location: start, length: min(sel.length, NSMaxRange(span) - start)))
    }

    /// The range Delete Line and Cut Line remove: the selected lines with
    /// their newline (the last line takes the newline before it instead).
    public static func deletionRange(_ sel: NSRange, in text: NSString) -> NSRange {
        let block = lineBlock(sel, in: text)
        if !endsWithNewline(block, text), block.location > 0 {
            return NSRange(location: block.location - 1, length: block.length + 1)
        }
        return block
    }

    /// Deletes the selected lines; the caret goes to the start of the line
    /// that takes their place.
    public static func deleteLines(_ sel: NSRange, in text: NSString) -> TextEdit {
        let r = deletionRange(sel, in: text)
        let block = lineBlock(sel, in: text)
        // Deleting the last line: the caret goes to the start of the line before.
        let caret = r.location < block.location ? text.lineRange(for: NSRange(location: r.location, length: 0)).location : r.location
        return TextEdit(range: r, replacement: "", selection: NSRange(location: caret, length: 0))
    }

    // MARK: Comments

    private static func isBlank(_ s: Substring) -> Bool {
        let body = s.last == "\r" ? s.dropLast() : s
        return body.allSatisfy { $0 == " " || $0 == "\t" }
    }

    private static func indentWidth(_ s: Substring) -> Int { s.prefix { $0 == " " || $0 == "\t" }.utf16.count }

    /// A line comment after the indent. A prefix that ends in a letter (REM)
    /// is a word: the next character must be the end of the line, a space, a
    /// tab, or ".". Symbol prefixes ("//", "#", "--", ";") match any following text.
    private static func isLineComment(_ line: Substring, prefix: String) -> Bool {
        let rest = line.drop { $0 == " " || $0 == "\t" }
        guard rest.hasPrefix(prefix) else { return false }
        guard prefix.last?.isLetter == true else { return true }
        guard let next = rest.dropFirst(prefix.count).first else { return true }
        return next == " " || next == "\t" || next == "." || next == "\r" || next == "\n"
    }

    /// Comments the selected lines out, or back in if every non-blank one
    /// is already commented. Line comments go at the smallest indent of
    /// the block, followed by a space; block comments wrap the lines. Nil
    /// if the language has no comments.
    public static func toggleComment(_ sel: NSRange, in text: NSString, syntax: CommentSyntax?) -> TextEdit? {
        guard let syntax else { return nil }
        let block = lineBlock(sel, in: text)
        let hasNewline = endsWithNewline(block, text)
        let content = text.substring(with: NSRange(location: block.location, length: block.length - (hasNewline ? 1 : 0)))
        // CRLF is one Swift Character. Split at the LF scalar so each CR stays
        // on its line and joining with LF preserves mixed line endings.
        // The other line breaks `lineBlock` counts end a line too, and stay as they are (astra-24b).
        var lines: [Substring] = [], breaks: [String] = []
        let scalars = content.unicodeScalars
        var lineStart = scalars.startIndex, at = lineStart
        while at < scalars.endIndex {
            let next = scalars.index(after: at)
            let c = scalars[at]
            let ends = c == "\n" || c == "\u{2028}" || c == "\u{2029}" || c == "\u{85}"
                || (c == "\r" && next < scalars.endIndex && scalars[next] != "\n")
            if ends {
                lines.append(Substring(scalars[lineStart..<at]))
                breaks.append(String(c))
                lineStart = next
            }
            at = next
        }
        lines.append(Substring(scalars[lineStart...]))
        func joined(_ parts: [String]) -> String {
            var out = parts[0]
            for (part, b) in zip(parts.dropFirst(), breaks) { out += b; out += part }
            return out
        }
        let newContent: String
        // The caret's offset change, on its own line.
        var caretShift = 0
        if let prefix = syntax.line {
            let filled = lines.filter { !isBlank($0) }
            if filled.isEmpty {
                // A second caret toggle on a bare CRLF line restores REM without a space.
                guard sel.length == 0, prefix == "REM", content == "\r" else { return nil }
                newContent = prefix + content
                caretShift = prefix.utf16.count
            } else if filled.allSatisfy({ isLineComment($0, prefix: prefix) }) {
                newContent = joined(lines.map { line -> String in
                    guard isLineComment(line, prefix: prefix) else { return String(line) }
                    let indent = line.prefix { $0 == " " || $0 == "\t" }
                    var rest = line.dropFirst(indent.count).dropFirst(prefix.count)
                    if rest.first == " " { rest = rest.dropFirst() }
                    return String(indent) + rest
                })
                let first = lines[0]
                // Shift only when this line is actually stripped.
                if isLineComment(first, prefix: prefix) {
                    let after = first.drop { $0 == " " || $0 == "\t" }.dropFirst(prefix.count)
                    caretShift = -((prefix as NSString).length + (after.first == " " ? 1 : 0))
                }
            } else {
                let col = filled.map(indentWidth).min() ?? 0
                newContent = joined(lines.map { line -> String in
                    if isBlank(line) { return String(line) }
                    let u = Array(line.utf16)
                    let head = String(decoding: u[0..<col], as: UTF16.self)
                    let tail = String(decoding: u[col...], as: UTF16.self)
                    return head + prefix + " " + tail
                })
                if !isBlank(lines[0]) { caretShift = (prefix as NSString).length + 1 }
            }
        } else if let pair = syntax.block {
            let start = pair.start, end = pair.end
            // Space and tab only, matching isBlank. Unicode spaces are content.
            let trimmed = content.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
            guard !trimmed.isEmpty else { return nil }
            let indent = String(content.prefix { $0 == " " || $0 == "\t" })
            let trailing = String(content.reversed().prefix { $0 == " " || $0 == "\t" })
            if trimmed.hasPrefix(start), trimmed.hasSuffix(end), trimmed.count >= start.count + end.count {
                var inner = trimmed.dropFirst(start.count).dropLast(end.count)
                if inner.first == " " { inner = inner.dropFirst() }
                if inner.last == " " { inner = inner.dropLast() }
                newContent = indent + inner + trailing
                caretShift = -((start as NSString).length + (trimmed.dropFirst(start.count).first == " " ? 1 : 0))
            } else {
                newContent = indent + start + " " + trimmed + " " + end + trailing
                caretShift = (start as NSString).length + 1
            }
        } else {
            return nil
        }
        let replaced = NSRange(location: block.location, length: block.length - (hasNewline ? 1 : 0))
        let newLength = (newContent as NSString).length
        let selection: NSRange
        if sel.length == 0 {
            // The caret stays with its text (but not before the line start).
            let firstLineIndent = indentWidth(lines[0])
            let col = sel.location - block.location
            let loc = col < firstLineIndent ? sel.location : max(block.location + firstLineIndent, sel.location + caretShift)
            selection = NSRange(location: min(loc, block.location + newLength), length: 0)
        } else {
            selection = NSRange(location: block.location, length: newLength + (hasNewline ? 1 : 0))
        }
        return TextEdit(range: replaced, replacement: newContent, selection: selection)
    }
}
