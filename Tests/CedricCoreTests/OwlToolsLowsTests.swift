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

    @Test func aFindCopiedWithCRLFIsFoundAsTheBuffersOwnText() throws {
        let p = try anchored("one\ntwo\nthree\n", find: "one\r\ntwo", replace: "one\r\nTWO").get()
        #expect(p.original == "one\ntwo", "original is the buffer's text, which textHits searches for again")
        #expect(p.range == NSRange(location: 0, length: 7))
        #expect(p.replacement == "one\r\nTWO", "the replacement stays as the model gave it")
    }

    @Test func whatGoesIntoTheBufferHasNoCR() throws {
        let crlf = try anchored("one\ntwo\n", find: "two", replace: "x\r\ny\r\nz").get()
        #expect(crlf.replacement == "x\r\ny\r\nz" && crlf.insertion == "x\ny\nz")
        let cr = try anchored("one\ntwo\n", find: "two", replace: "x\ry").get()
        #expect(cr.insertion == "x\ny")
        #expect(crlf.diffLines.map(\.text).contains("x") && !crlf.diffLines.contains { $0.text.contains("\r") })
    }

    /// Applies `p` as the panels do (the buffer text with `range` replaced by `insertion`), then saves as the tab does.
    private func applyAndSave(_ file: Data, find: String, replace: String) throws -> [UInt8] {
        let d = try #require(TextCodec.decode(file))
        let s = OwlDocumentSnapshot(text: d.text, generation: 1, fileName: "n.txt", language: "plain")
        let p = try OwlEditProposal.anchored(find: find, replace: replace, in: s).get()
        guard case .ready(let range) = p.state(text: d.text as NSString, generation: 1) else { Issue.record("not ready"); return [] }
        let after = (d.text as NSString).replacingCharacters(in: range, with: p.insertion)
        let out = try #require(TextCodec.encodeDocument(after, encoding: d.encoding, lineEnding: d.lineEnding, lineBreaks: d.lineBreaks))
        return [UInt8](out)
    }

    @Test func aCRLFDocumentEditedThroughProposeEditStaysCRLFThroughout() throws {
        let file = Data("one\r\ntwo\r\nthree\r\n".utf8)
        // The model copied the find with CRLF and wrote its replacement with CRLF (or with LF).
        for replace in ["TWO\r\nTWO2", "TWO\nTWO2"] {
            let out = try applyAndSave(file, find: "one\r\ntwo", replace: "one\r\n" + replace)
            #expect(out == Array("one\r\nTWO\r\nTWO2\r\nthree\r\n".utf8), "\(out)")
            #expect(!out.contains(13) || zip(out, out.dropFirst()).allSatisfy { $0.0 != 13 || $0.1 == 10 }, "a CR not followed by LF: \(out)")
            #expect(zip(out, [0] + out).allSatisfy { $0.0 != 10 || $0.1 == 13 }, "an LF without its CR: \(out)")
        }
    }

    @Test func anLFDocumentEditedWithACRLFReplacementStaysLF() throws {
        let out = try applyAndSave(Data("one\ntwo\nthree\n".utf8), find: "two", replace: "x\r\ny")
        #expect(out == Array("one\nx\ny\nthree\n".utf8), "\(out)")
        #expect(!out.contains(13))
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

    /// astra-477: a find that ends in a line break with a replacement that doesn't joined the next line on,
    /// and the card's diff showed no sign of it.
    @Test func aBreakTheReplacementLeftOutStays() throws {
        let text = "First draft\nKeep this line.\n"
        let p = try anchored(text, find: "First draft\n", replace: "Final draft").get()
        #expect((text as NSString).replacingCharacters(in: p.range, with: p.insertion) == "Final draft\nKeep this line.\n")
        // Deleting the whole line still takes its break.
        let gone = try anchored(text, find: "First draft\n", replace: "").get()
        #expect((text as NSString).replacingCharacters(in: gone.range, with: gone.insertion) == "Keep this line.\n")
        // Joining two lines, both in the find, still works.
        let joined = try anchored(text, find: "First draft\nKeep", replace: "First draft, keep").get()
        #expect(joined.insertion == "First draft, keep")
        // Only the break left out: nothing the card could show.
        if case .failure(let why) = anchored(text, find: "First draft\n", replace: "First draft") { #expect(why == .noChange) }
        else { Issue.record("a join the card can't show was accepted") }
        // A selection with its final break, answered without one.
        let s = snap(text)
        let whole = try #require(OwlEditProposal.replacing(NSRange(location: 0, length: 12), with: "Final draft", in: s))
        #expect((text as NSString).replacingCharacters(in: whole.range, with: whole.insertion) == "Final draft\nKeep this line.\n")
    }

    @Test func aCRLFTrailingBreakIsTreatedLikeAnLFOne() throws {
        // "\r\n" is one Character: it was never seen as a trailing newline, so it slipped through as a line break.
        let changed = try anchored("# Notes\nSeeds\n", find: "# Notes", replace: "# Garden\r\n").get()
        #expect(changed.insertion == "# Garden", "\(changed.replacement.debugDescription)")
        let lineBreak = try anchored("# Notes\nSeeds\n", find: "# Notes", replace: "# Notes\r\n").get()
        #expect(lineBreak.insertion == "# Notes\n", "an unchanged find plus a break is still the request for a line break")
        if case .failure(let why) = anchored("# Notes", find: "# Notes\r\n", replace: "# Notes\r\n") { #expect(why == .noChange) }
        else { Issue.record("an identical CRLF pair was accepted") }
    }

    /// Revalidation after the document changed checked the raw replacement: a lone CR hid the "repeats the following
    /// lines" check that the first validation (on the insertion) had found.
    @Test func revalidationChecksWhatApplyInserts() throws {
        let text = "alpha\nbeta\n"
        func md(_ t: String, generation: Int) -> OwlDocumentSnapshot {
            OwlDocumentSnapshot(text: t, generation: generation, fileName: "n.md", language: "markdown")
        }
        var p = try OwlEditProposal.anchored(find: "alpha", replace: "alpha\rbeta", in: md(text, generation: 1)).get()
        p.check = OwlEditValidation.validate(p, in: md(text, generation: 1), script: nil)
        #expect(p.check.hardIssue != nil, "the first validation should refuse a replacement that repeats the next line: \(p.check)")
        let later = md("alpha\nbeta\n\n", generation: 2)
        let again = p.revalidated(text: later.text as NSString, generation: 2, language: "markdown", fileName: "n.md", script: nil)
        #expect(again.check.hardIssue != nil, "revalidation lost the check: \(again.check)")
        #expect(again.check.hardIssue?.described == p.check.hardIssue?.described)
    }
}
