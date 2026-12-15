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
}
