import Foundation
import Testing
@testable import CedricCore

@Suite(.offPool) struct Hunt31CalloutReflowTests {
    @Test func aCalloutKeepsItsFirstLine() {
        let t = "> [!NOTE]\n> one two three\n> four five six\n"
        #expect(HardWrap.reflow(t, columns: 20) == "> [!NOTE]\n> one two three four\n> five six\n")
        #expect(Markdown.render(HardWrap.reflow(t, columns: 80)).contains("markdown-alert-note"))
    }

    @Test func aCalloutsTitleDoesNotTakeItsText() {
        #expect(HardWrap.reflow("> [!tip]- My title\n> one\n> two\n", columns: 40) == "> [!tip]- My title\n> one two\n")
        #expect(HardWrap.reflow("> > [!warning] Deep\n> > one\n> > two\n", columns: 40) == "> > [!warning] Deep\n> > one two\n")
    }

    @Test func aBracketThatIsNoCalloutIsProse_GUARD() {
        #expect(HardWrap.reflow("> [! no] one\n> two\n", columns: 40) == "> [! no] one two\n")
        #expect(HardWrap.reflow("[!NOTE] one\ntwo\n", columns: 40) == "[!NOTE] one two\n")
        #expect(HardWrap.reflow("> [link](x) one\n> two\n", columns: 40) == "> [link](x) one two\n")
    }
}

@Suite(.offPool) struct Hunt31WholeLinesTests {
    /// What a line tool does to a selection, on both platforms.
    func apply(_ tool: TextTool, _ text: String, from: String, to: String) throws -> String {
        let ns = text as NSString
        let a = ns.range(of: from).location, b = NSMaxRange(ns.range(of: to))
        let r = TextTools.wholeLines(NSRange(location: a, length: b - a), in: ns)
        return ns.replacingCharacters(in: r, with: try TextTools.apply(tool, to: ns.substring(with: r)))
    }

    @Test(arguments: ["\u{2028}", "\u{2029}", "\u{85}"]) func aSoftBreakIsInsideItsLine(_ soft: String) throws {
        let t = "b\na\(soft)tail\nend\n"
        #expect(try apply(.sortAscending, t, from: "b", to: "a") == "a\(soft)tail\nb\nend\n")
        #expect(try apply(.reverseLines, t, from: "b", to: "a") == "a\(soft)tail\nb\nend\n")
        #expect(try apply(.reverseLines, "head\(soft)b\na\n", from: "b", to: "a") == "a\nhead\(soft)b\n")
    }

    @Test func ordinaryLinesAreAsBefore_GUARD() {
        let ns = "one\ntwo\n\nthree" as NSString
        for loc in 0...ns.length {
            for len in 1...max(1, ns.length - loc) where loc + len <= ns.length {
                let r = NSRange(location: loc, length: len)
                #expect(TextTools.wholeLines(r, in: ns) == ns.lineRange(for: r), "\(r)")
            }
        }
    }
}
