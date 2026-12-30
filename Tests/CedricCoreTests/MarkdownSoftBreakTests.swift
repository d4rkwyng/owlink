import Foundation
import Testing
@testable import CedricCore

/// hunt30-01: only "\n" ends a line. A soft break (U+2028, as Pages, Word and web pages paste one), U+2029 or U+0085
/// inside a list or a table is a character of its line, so an edit lands where the caret is.
@Suite struct MarkdownSoftBreakTests {
    static let separators = ["\u{2028}", "\u{2029}", "\u{85}"]
    static func end(_ t: String) -> NSRange { NSRange(location: (t as NSString).length, length: 0) }
    static func inside(_ e: TextEdit, _ t: String) -> Bool {
        NSMaxRange(e.range) <= (t as NSString).length && NSMaxRange(e.selection) <= (e.applied(to: t) as NSString).length
    }

    @Test(arguments: separators) func returnAtTheEndStaysInsideTheText(_ sep: String) throws {
        let t = "1. one\(sep)2. two"
        let e = try #require(MarkdownLists.newline(in: t as NSString, selection: Self.end(t), language: .markdown))
        #expect(Self.inside(e, t), "edit \(e.range) in \((t as NSString).length) units")
        if Self.inside(e, t) { #expect(e.applied(to: t) == t + "\n2. ") }
    }

    @Test(arguments: separators) func returnMovesNoOtherText(_ sep: String) throws {
        let t = "1. one\(sep)   more\n2. two\n3. three\n", at = NSRange(location: (t as NSString).range(of: "two").upperBound, length: 0)
        let e = try #require(MarkdownLists.newline(in: t as NSString, selection: at, language: .markdown))
        #expect(e.applied(to: t) == "1. one\(sep)   more\n2. two\n3. \n4. three\n")
    }

    /// Return above the soft break: what is below it renumbers in place.
    @Test(arguments: separators) func returnAboveIt(_ sep: String) throws {
        let t = "1. one\n2. two\(sep)   more\n3. three\n", at = NSRange(location: 6, length: 0)
        let e = try #require(MarkdownLists.newline(in: t as NSString, selection: at, language: .markdown))
        #expect(e.applied(to: t) == "1. one\n2. \n3. two\(sep)   more\n4. three\n")
    }

    @Test(arguments: separators) func tabAndShiftTab(_ sep: String) throws {
        let t = "- one\(sep)   more\n- two", inner = "- one\(sep)   more\n  - two"
        let e = try #require(MarkdownLists.shiftItem(in: t as NSString, selection: Self.end(t), right: true))
        #expect(e.applied(to: t) == inner)
        let back = try #require(MarkdownLists.shiftItem(in: inner as NSString, selection: Self.end(inner), right: false))
        #expect(back.applied(to: inner) == t)
    }

    @Test(arguments: separators) func yaml(_ sep: String) throws {
        let t = "a:\n  - one\(sep)    more\n  - two"
        let e = try #require(MarkdownLists.newline(in: t as NSString, selection: Self.end(t), language: .yaml))
        #expect(Self.inside(e, t))
        if Self.inside(e, t) { #expect(e.applied(to: t) == t + "\n  - ") }
    }

    /// In a table's cell; and a "table" whose rows are only soft breaks is one line, so no table.
    @Test(arguments: separators) func tables(_ sep: String) throws {
        let t = "| a | b |\n|---|---|\n| c\(sep)d | e |\n| f | g |"
        for at in [2, (t as NSString).range(of: "d |").location, (t as NSString).length - 3] {
            let sel = NSRange(location: at, length: 0)
            for e in [MarkdownTable.tab(in: t as NSString, selection: sel, forward: true), MarkdownTable.newline(in: t as NSString, selection: sel)] {
                let e = try #require(e)
                #expect(Self.inside(e, t))
                guard Self.inside(e, t) else { continue }
                let after = e.applied(to: t)
                #expect(after.contains("c\(sep)d"))
                #expect(after.filter { !" |-\n".contains($0) } == t.filter { !" |-\n".contains($0) })
            }
        }
        let one = "| a | b |\(sep)|---|---|\(sep)| c | d |"
        if let e = MarkdownTable.tab(in: one as NSString, selection: NSRange(location: 2, length: 0), forward: true) {
            #expect(Self.inside(e, one))
        }
    }

    /// The same lines as NSString's where only "\n" is there.
    @Test func linesAsBefore() {
        for t in ["", "\n", "a", "a\n", "\na\n\nbc\nd"] {
            let ns = t as NSString
            for at in 0...ns.length { #expect(MarkdownLists.lineRange(ns, at: at) == ns.lineRange(for: NSRange(location: at, length: 0))) }
        }
    }
}
