import Foundation
import Testing
@testable import CedricCore

/// Small fixes to the owl's tools (the lows-ai-tools-1 batch). One snapshot builder, one call builder.
@Suite struct OwlToolsLowsTests {
    func snap(_ text: String, selection: NSRange = NSRange(location: 0, length: 0)) -> OwlDocumentSnapshot {
        OwlDocumentSnapshot(text: text, generation: 3, selection: selection, fileName: "notes.md", language: "markdown")
    }
    func call(_ name: String, _ args: [String: OwlJSON] = [:]) -> OwlToolCall { OwlToolCall(name: name, arguments: .object(args)) }
    func lines(_ n: Int, _ body: (Int) -> String) -> String { (1...n).map(body).joined(separator: "\n") }

    // MARK: astra-65

    /// The search stops counting at 1,000 matching lines, so past it the count is a floor, never "exactly".
    @Test func aSearchThatHitTheCountCapSaysAtLeast() {
        let many = snap(lines(1_500) { "hit \($0)" })
        let r = OwlTools.run(call("search_document", ["query": .string("hit")]), on: many)
        #expect(r.ok && r.text.hasSuffix("(at least 980 more lines match)"), "\(r.text)")
    }

    /// Long hits fill the 1,500-byte output: the count line must still arrive, and the whole result stays within it.
    @Test func theCountNoteSurvivesLongHits() {
        let long = snap(lines(1_500) { "hit \($0) " + String(repeating: "x", count: 150) })
        let r = OwlTools.run(call("search_document", ["query": .string("hit")]), on: long)
        #expect(r.ok && r.text.hasSuffix("more lines match)") && r.text.contains("at least "), "\(r.text.suffix(80))")
        #expect(r.text.utf8.count <= OwlTools.maxOutputBytes, "\(r.text.utf8.count) bytes")
    }

    @Test func aSearchBelowTheCapStillCountsExactly() {
        let some = snap(lines(50) { "hit \($0)" })
        let r = OwlTools.run(call("search_document", ["query": .string("hit")]), on: some)
        #expect(r.ok && r.text.hasSuffix("\n(30 more lines match)"), "\(r.text)")
    }

    // MARK: opus-17

    /// A line longer than the output cap comes back cut; it was not read in full, so it is neither "read" nor citable.
    @Test func aLineCutByTheOutputCapIsNotCountedAsRead() {
        let doc = snap("short\n" + String(repeating: "w", count: 2_000) + "\nlast")
        let r = OwlTools.run(call("get_lines", ["start": .number(2), "end": .number(2)]), on: doc)
        #expect(r.ok && r.text.hasSuffix("[… cut]") && r.text.hasPrefix("2| w"))
        #expect(r.lines == nil, "a cut line counted as read: \(String(describing: r.lines))")
        #expect(r.rows.isEmpty, "a cut row stayed citable: \(r.rows)")
    }

    @Test func linesThatFitStayReadAndCitable() {
        let doc = snap("short\nsecond\nlast")
        let r = OwlTools.run(call("get_lines", ["start": .number(1), "end": .number(2)]), on: doc)
        #expect(r.lines == 1...2 && r.rows == IndexSet(integersIn: 1...2))
    }

    // MARK: fable-16 and sonnet-03 (one fix: propose_edit reads line endings as LF, and a bare line break is a change)

    private func anchored(_ text: String, find: String, replace: String) -> Result<OwlEditProposal, OwlEditProposal.Refusal> {
        OwlEditProposal.anchored(find: find, replace: replace, in: snap(text))
    }

    @Test func aFindCopiedWithCRLFIsFound() throws {
        let p = try anchored("one\ntwo\nthree\n", find: "one\r\ntwo", replace: "one\r\nTWO").get()
        #expect(p.original == "one\ntwo" && p.replacement == "one\nTWO")
        #expect(p.range == NSRange(location: 0, length: 7))
    }

    @Test func aReplacementNeverCarriesACROrCRLFIntoTheDocument() throws {
        let crlf = try anchored("one\ntwo\n", find: "two", replace: "x\r\ny\r\nz").get()
        #expect(crlf.replacement == "x\ny\nz")
        let cr = try anchored("one\ntwo\n", find: "two", replace: "x\ry").get()
        #expect(cr.replacement == "x\ny")
        // The text a CR-bearing document really holds is still found as written.
        let literal = try anchored("a\rb\n", find: "a\rb", replace: "a\rB").get()
        #expect(literal.original == "a\rb" && literal.replacement == "a\rB")
    }

    @Test func aNewlineAddedToAnUnchangedFindIsALineBreakAfterIt() throws {
        let p = try anchored("# Notes\nSeeds\n", find: "# Notes", replace: "# Notes\n").get()
        #expect(p.original == "# Notes" && p.replacement == "# Notes\n")
        // A changed replacement still loses a trailing newline the model added, and a true no-op is still refused.
        let changed = try anchored("# Notes\nSeeds\n", find: "# Notes", replace: "# Garden\n").get()
        #expect(changed.replacement == "# Garden")
        if case .failure(let why) = anchored("# Notes\nSeeds\n", find: "# Notes", replace: "# Notes") { #expect(why == .noChange) }
        else { Issue.record("an identical replacement was accepted") }
    }
}
