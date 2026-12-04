import Foundation

/// Keep or delete the lines that match (plain text or a regular
/// expression), and copy or delete given lines (bookmarks): pure functions
/// from the text to one `TextEdit` covering only the span from the first
/// removed line to the last, plus which lines went.
public enum LineFilter {
    public enum FilterError: Error, Equatable { case emptyPattern, invalidPattern, timedOut }

    /// What a line must contain. `regex`: ICU syntax, matched anywhere in
    /// the line (use ^ and $ to anchor). `check` runs now and then while a
    /// regex matches (ICU reports progress inside one match, so a
    /// catastrophic pattern can be stopped on a single line); what it
    /// throws is thrown out of the matcher.
    public static func matcher(_ pattern: String, regex: Bool, caseSensitive: Bool,
                               check: (() throws -> Void)? = nil) throws -> (NSString, NSRange) throws -> Bool {
        guard !pattern.isEmpty else { throw FilterError.emptyPattern }
        if regex {
            let re: NSRegularExpression
            do {
                re = try NSRegularExpression(pattern: pattern, options: caseSensitive ? [.anchorsMatchLines] : [.anchorsMatchLines, .caseInsensitive])
            } catch { throw FilterError.invalidPattern }
            guard let check else {
                return { text, line in re.firstMatch(in: text as String, options: [], range: line) != nil }
            }
            return { text, line in
                var found = false
                var failure: Error?
                re.enumerateMatches(in: text as String, options: [.reportProgress], range: line) { match, flags, stop in
                    if flags.contains(.progress) {
                        do { try check() } catch { failure = error; stop.pointee = true }
                    } else if match != nil {
                        found = true
                        stop.pointee = true
                    }
                }
                if let failure { throw failure }
                return found
            }
        }
        let opts: NSString.CompareOptions = caseSensitive ? [.literal] : [.literal, .caseInsensitive]
        return { text, line in text.range(of: pattern, options: opts, range: line).location != NSNotFound }
    }

    /// The edit that removes every line for which `remove(lineNumber,
    /// contentRange)` is true, and the removed line numbers (0-based).
    /// Nil if none is removed. An empty last line after a final newline
    /// isn't a line. The caret goes to where the first removed line was.
    public static func removing(in text: NSString, where remove: (Int, NSRange) throws -> Bool) rethrows -> (edit: TextEdit, removed: [Int])? {
        let index = LineIndex(text)
        let count = index.lineCount > 1 && index.lineLength(index.lineCount - 1) == 0 ? index.lineCount - 1 : index.lineCount
        if text.length == 0 { return nil }
        var removed: [Int] = []
        for line in 0..<count {
            if try remove(line, index.contentRange(ofLine: line)) { removed.append(line) }
        }
        guard let first = removed.first, let last = removed.last else { return nil }
        let removedSet = Set(removed)
        let spanStart = index.starts[first]
        let spanEnd = index.starts[last] + index.lineLength(last)
        // The kept lines inside the span, each with its own newline.
        let kept = NSMutableString()
        for line in first...last where !removedSet.contains(line) {
            kept.append(text.substring(with: NSRange(location: index.starts[line], length: index.lineLength(line))))
        }
        var range = NSRange(location: spanStart, length: spanEnd - spanStart)
        // The last line went and had no newline: the one before it gives up its own.
        let lastHadNewline = spanEnd > 0 && text.character(at: spanEnd - 1) == 10
        if !lastHadNewline, spanEnd == text.length {
            if kept.length > 0, kept.character(at: kept.length - 1) == 10 {
                kept.deleteCharacters(in: NSRange(location: kept.length - 1, length: 1))
            } else if range.location > 0 {
                range = NSRange(location: range.location - 1, length: range.length + 1)
            }
        }
        let caret = min(range.location, text.length - range.length + kept.length)
        return (TextEdit(range: range, replacement: kept as String, selection: NSRange(location: caret, length: 0)), removed)
    }

    /// Keep (or delete) the lines matching. `timeout`: the most seconds the
    /// whole filter may take (checked inside a single regex match too);
    /// past it, `FilterError.timedOut` and nothing is returned. Cancelling
    /// the surrounding task throws `CancellationError`.
    public static func filter(_ text: NSString, pattern: String, regex: Bool, caseSensitive: Bool,
                              keepMatching: Bool, timeout: TimeInterval? = nil) throws -> (edit: TextEdit, removed: [Int])? {
        let deadline = timeout.map { ContinuousClock.now + .seconds($0) }
        func check() throws {
            try Task.checkCancellation()
            if let deadline, ContinuousClock.now >= deadline { throw FilterError.timedOut }
        }
        let matches = try matcher(pattern, regex: regex, caseSensitive: caseSensitive, check: check)
        // Long documents: stop early when the surrounding task is cancelled
        // or the time is up.
        let result = try removing(in: text) { line, r in
            if line & 0xFF == 0 { try check() }
            return try matches(text, r) != keepMatching
        }
        try check()
        return result
    }

    /// The given lines (0-based, in order), each ending in a newline.
    public static func copying(lines: [Int], in text: NSString) -> String {
        let index = LineIndex(text)
        var out = ""
        for line in lines.sorted() where line < index.lineCount {
            let r = index.contentRange(ofLine: line)
            if r.length == 0, line == index.lineCount - 1, line > 0 { continue } // the empty line after a final newline
            out += text.substring(with: r) + "\n"
        }
        return out
    }

    /// Line numbers after the `removed` lines are gone: nil for a removed
    /// line, else its new number (bookmarks follow their lines).
    public static func renumber(_ line: Int, removed: [Int]) -> Int? {
        // removed is sorted ascending.
        var lo = 0, hi = removed.count
        while lo < hi { let mid = (lo + hi) / 2; if removed[mid] < line { lo = mid + 1 } else { hi = mid } }
        if lo < removed.count, removed[lo] == line { return nil }
        return line - lo
    }
}
