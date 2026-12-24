import Foundation

/// Highlight-all and Mark All: what to look for (the selection, or the
/// word under the caret) and where it occurs. The editor only ever asks
/// for the occurrences inside a bounded range (the visible text), so the
/// cost per keystroke or scroll doesn't grow with the document.
public enum Occurrences {
    /// What to highlight: a literal, case-sensitive string, matched as a
    /// whole word or anywhere.
    public struct Needle: Equatable, Sendable {
        public var text: String
        public var wholeWord: Bool
        public init(_ text: String, wholeWord: Bool) {
            self.text = text
            self.wholeWord = wholeWord
        }
    }

    /// The longest selection that is highlighted elsewhere (a longer one
    /// is rarely repeated and costs more to look for).
    public static let maxNeedleLength = 200
    /// At most this many UTF-16 units are searched per call.
    public static let maxScanLength = 200_000

    /// Letters, digits and "_" (and both halves of a surrogate pair, so a
    /// non-BMP letter doesn't split a word).
    public static func isWordUnit(_ c: unichar) -> Bool {
        if c < 128 {
            return (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95
        }
        if UTF16.isLeadSurrogate(c) || UTF16.isTrailSurrogate(c) { return true }
        guard let s = Unicode.Scalar(c) else { return false }
        return CharacterSet.alphanumerics.contains(s)
    }

    /// Word character at UTF-16 `index`, reading a surrogate pair as one
    /// scalar. An emoji is not a word character; a non-BMP letter is.
    /// A unit that is not half of a pair (including "_") uses `isWordUnit`,
    /// so walking a word still does not split on a non-BMP letter.
    private static func isWordCharacter(at index: Int, in text: NSString) -> Bool {
        let n = text.length
        guard index >= 0, index < n else { return false }
        let u = text.character(at: index)
        if UTF16.isTrailSurrogate(u), index > 0 {
            let lead = text.character(at: index - 1)
            if UTF16.isLeadSurrogate(lead),
               let s = Unicode.Scalar(0x10000 + ((UInt32(lead) - 0xD800) << 10) + (UInt32(u) - 0xDC00)) {
                return CharacterSet.alphanumerics.contains(s)
            }
        } else if UTF16.isLeadSurrogate(u), index + 1 < n {
            let trail = text.character(at: index + 1)
            if UTF16.isTrailSurrogate(trail),
               let s = Unicode.Scalar(0x10000 + ((UInt32(u) - 0xD800) << 10) + (UInt32(trail) - 0xDC00)) {
                return CharacterSet.alphanumerics.contains(s)
            }
        }
        // Half of a pair on its own is no character at all.
        if UTF16.isSurrogate(u) { return false }
        return isWordUnit(u)
    }

    /// The word touching `offset` (the caret may sit just after it), at
    /// most `maxLength` units long, or nil. Neighbours are whole scalars:
    /// an emoji ends the word, a non-BMP letter stays inside it.
    public static func word(at offset: Int, in text: NSString, maxLength: Int = 128) -> NSRange? {
        let n = text.length
        guard n > 0, offset >= 0, offset <= n else { return nil }
        let atWord = offset < n && isWordCharacter(at: offset, in: text)
        let beforeWord = offset > 0 && isWordCharacter(at: offset - 1, in: text)
        guard atWord || beforeWord else { return nil }
        var s = offset, e = offset
        while s > 0, offset - s <= maxLength, isWordCharacter(at: s - 1, in: text) { s -= 1 }
        while e < n, e - offset <= maxLength, isWordCharacter(at: e, in: text) { e += 1 }
        guard e - s <= maxLength else { return nil }
        return NSRange(location: s, length: e - s)
    }

    /// The needle for this selection: the selected text (one line, not
    /// just whitespace, up to `maxNeedleLength`), or with an empty
    /// selection the word under the caret (two units or more), whole word.
    public static func needle(selection: NSRange, in text: NSString) -> Needle? {
        if selection.length == 0 {
            guard let w = word(at: selection.location, in: text), w.length >= 2 else { return nil }
            return Needle(text.substring(with: w), wholeWord: true)
        }
        guard selection.length <= maxNeedleLength, NSMaxRange(selection) <= text.length else { return nil }
        let s = text.substring(with: selection)
        guard !s.contains("\n"), !s.allSatisfy({ $0 == " " || $0 == "\t" }) else { return nil }
        // A selected whole word matches whole words only (a double-click on
        // "id" shouldn't light up every "width").
        let whole = s.utf16.allSatisfy(isWordUnit)
            && (selection.location == 0 || !isWordCharacter(at: selection.location - 1, in: text))
            && (NSMaxRange(selection) == text.length || !isWordCharacter(at: NSMaxRange(selection), in: text))
        return Needle(s, wholeWord: whole)
    }

    /// Occurrences of `needle` within `range` (clamped to the text and to
    /// `maxScanLength`), at most `limit` of them.
    public static func find(_ needle: Needle, in text: NSString, range: NSRange, limit: Int = 2_000) -> [NSRange] {
        let n = text.length
        let start = max(0, min(range.location, n))
        let end = min(n, NSMaxRange(range), start + maxScanLength)
        return scan(needle, in: text, from: start, to: end, limit: limit)
    }

    /// How many times `needle` occurs in the whole text (Mark All's count),
    /// stopping at `limit`.
    public static func count(_ needle: Needle, in text: NSString, limit: Int = 100_000) -> Int {
        scan(needle, in: text, from: 0, to: text.length, limit: limit).count
    }

    /// Every occurrence in the whole text, up to `limit` (Bookmark All
    /// Matches: user-initiated, like Find's match count).
    /// A text longer than this is searched off the main thread (Bookmark All Matches, astra-749); up to it a search
    /// takes a few milliseconds.
    public static let backgroundLength = 1_000_000

    /// `findAll` for a long text off the main thread: stops within a chunk once cancelled.
    public static func findAll(_ needle: Needle, in text: NSString, limit: Int = 100_000, chunk: Int = 1 << 20,
                               isCancelled: () -> Bool) throws -> [NSRange] {
        var out: [NSRange] = [], pos = 0
        let overlap = max((needle.text as NSString).length - 1, 0)
        while pos < text.length, out.count < limit {
            if isCancelled() { throw FindEngine.FindError.cancelled }
            let end = min(text.length, pos + chunk + overlap)
            let found = scan(needle, in: text, from: pos, to: end, limit: limit - out.count)
            out += found
            // The next chunk starts where a match could still start, and not inside the last one.
            pos = max(end == text.length ? end : end - overlap, found.last.map { $0.location + max(1, needle.wholeWord ? 1 : $0.length) } ?? 0)
        }
        return out
    }

    public static func findAll(_ needle: Needle, in text: NSString, limit: Int = 100_000) -> [NSRange] {
        scan(needle, in: text, from: 0, to: text.length, limit: limit)
    }

    private static func scan(_ needle: Needle, in text: NSString, from start: Int, to end: Int, limit: Int) -> [NSRange] {
        let len = (needle.text as NSString).length
        guard len > 0, end - start >= len else { return [] }
        var out: [NSRange] = []
        var pos = start
        while pos < end, out.count < limit {
            let r = text.range(of: needle.text, options: [.literal], range: NSRange(location: pos, length: end - pos))
            if r.location == NSNotFound { break }
            if !needle.wholeWord || isWholeWord(r, in: text) { out.append(r) }
            pos = r.location + max(1, needle.wholeWord ? 1 : r.length)
        }
        return out
    }

    static func isWholeWord(_ r: NSRange, in text: NSString) -> Bool {
        (r.location == 0 || !isWordCharacter(at: r.location - 1, in: text))
            && (NSMaxRange(r) >= text.length || !isWordCharacter(at: NSMaxRange(r), in: text))
    }
}
