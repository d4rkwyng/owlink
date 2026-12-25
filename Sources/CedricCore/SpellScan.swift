import Foundation

/// How the Mac app asks the spell checker about part of a document. The checker reads on from where it starts until it
/// finds a word, so it is given only the text it is asked about: over a clean 1 MB document each question about a few
/// lines took about 0.7 s when it was given all of it.
public enum SpellScan {
    /// Characters a scope is widened by on each side, at most, to hold the words at its edges whole.
    static let edge = 256

    /// `scope` widened to whole words, so a word it cuts is not taken for a misspelled piece.
    public static func window(_ scope: NSRange, in text: NSString) -> NSRange {
        let ws = CharacterSet.whitespacesAndNewlines
        func inWord(_ i: Int) -> Bool { UnicodeScalar(text.character(at: i)).map { !ws.contains($0) } ?? true }
        var s = min(max(0, scope.location), text.length), e = min(max(s, NSMaxRange(scope)), text.length)
        let start = s, end = e
        while s > 0, start - s < edge, inWord(s - 1) { s -= 1 }
        while e < text.length, e - end < edge, inWord(e) { e += 1 }
        return NSRange(location: s, length: e - s)
    }

    /// The misspellings inside `scope`. `next(text, at)`: the checker's first one in `text` from `at` on.
    public static func misspellings(in text: NSString, scope: NSRange, next: (String, Int) -> NSRange) -> [NSRange] {
        let window = window(scope, in: text)
        guard window.length > 0 else { return [] }
        let part = text.substring(with: window)
        let first = scope.location - window.location, end = min(NSMaxRange(scope) - window.location, window.length)
        var out: [NSRange] = []
        var at = 0
        while at < end {
            let m = next(part, at)
            guard m.location != NSNotFound, m.length > 0, m.location < end else { break }
            if m.location >= first, NSMaxRange(m) <= end {
                out.append(NSRange(location: m.location + window.location, length: m.length))
            }
            at = max(NSMaxRange(m), at + 1)
        }
        return out
    }

    /// The first misspelling at or after `offset`, else the document's first one. `find` gives those in a range; it is
    /// asked piece by piece, and no further than needed.
    public static func next(in text: NSString, after offset: Int, find: (NSRange) -> [NSRange]) -> NSRange? {
        let offset = min(max(0, offset), text.length)
        for c in SpellStepper.chunks(text, from: offset, to: text.length, chunkLength: 16_384) {
            if let r = find(c).min(by: { $0.location < $1.location }) { return r }
        }
        let rest = NSMaxRange(window(NSRange(location: offset, length: 0), in: text))
        for c in SpellStepper.chunks(text, from: 0, to: rest, chunkLength: 16_384) {
            if let r = find(c).min(by: { $0.location < $1.location }) { return r }
        }
        return nil
    }
}
