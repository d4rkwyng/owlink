import Foundation
import Testing
@testable import CedricCore

/// Bookmarks after many edits at once (Replace All with a bookmark set).
@Suite struct BookmarksManyEditsTests {
    typealias Edit = (range: NSRange, replacement: String)

    func matches(_ word: String, in text: String, with replacement: String) -> [Edit] {
        let ns = text as NSString
        var out: [Edit] = [], from = 0
        while true {
            let r = ns.range(of: word, range: NSRange(location: from, length: ns.length - from))
            guard r.location != NSNotFound else { return out }
            out.append((r, replacement))
            from = NSMaxRange(r)
        }
    }

    /// One edit after another, last first.
    func oneByOne(_ marks: Bookmarks, _ edits: [Edit], _ text: String) -> Bookmarks {
        let working = NSMutableString(string: text)
        let index = LineIndex(text as NSString)
        var m = marks
        for e in edits.reversed() {
            m = m.replacing(e.range, with: e.replacement, in: working, firstLine: index.line(containing: e.range.location))
            working.replaceCharacters(in: e.range, with: e.replacement)
        }
        return m
    }

    @Test func sameAsOneEditAfterAnother() {
        let texts = ["a,b,c\nd,e\n\nf,g,h\ni", ",a\n,b,\nc\n,", "x\ny\nz\n"]
        let changes = [(",", ";"), (",", "\n"), (",", ""), ("\n", ","), ("\n", "\n\n"), (",", "p\nq"), ("b", "\nb\n")]
        for text in texts {
            for (word, replacement) in changes {
                let edits = matches(word, in: text, with: replacement)
                let index = LineIndex(text as NSString)
                for line in 0..<index.lineCount {
                    let marks = Bookmarks([line])
                    #expect(marks.replacing(edits, in: text as NSString, lines: index) == oneByOne(marks, edits, text),
                            "\(text.debugDescription) \(word.debugDescription) → \(replacement.debugDescription), line \(line)")
                }
            }
        }
    }

    /// astra-378: each match read its whole line again, so 20,000 matches in
    /// one line of 400,000 characters took minutes.
    @Test(.timeLimit(.minutes(1))) func aLongLineWithManyMatches() {
        let text = String(repeating: "some words in a row,", count: 20_000) + "\nlast\n"
        let index = LineIndex(text as NSString)
        let marks = Bookmarks([0, 1])
        let same = matches(",", in: text, with: ";"), split = matches(",", in: text, with: "\n")
        #expect(marks.replacing(same, in: text as NSString, lines: index).lines == [0, 1])
        #expect(marks.replacing(split, in: text as NSString, lines: index).lines == [0, 20_001])
    }
}
