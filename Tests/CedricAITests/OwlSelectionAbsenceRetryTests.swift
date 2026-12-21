import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// astra-442: a typed question in a selection Ask whose answer says "not mentioned" must not trigger the absence
/// retry, whose search reads the whole document and puts the matching lines (outside the selection) into a second prompt.
@Suite struct OwlSelectionAbsenceRetryTests {
    /// A selection of line 2 ("Bed 1…"); "Copper tape helped." (a line outside it) matches the question.
    static func request(_ q: String) -> OwlChatRequest {
        let doc = OwlAbsenceRetryTests.doc
        let ns = doc as NSString
        let sel = ns.lineRange(for: NSRange(location: ns.range(of: "Bed 1 is").location, length: 0))
        let s = OwlDocumentSnapshot(text: doc, generation: 1, selection: NSRange(location: sel.location, length: sel.length - 1),
                                    fileName: "garden.md", language: "markdown")
        let ctx = OwlChatContext.build(s, scope: .selection, budget: 5_000)!
        return OwlChatRequest(question: q, context: ctx, snapshot: s, useTools: true, prose: true)
    }

    @Test(arguments: ["Do these notes mention copper tape anywhere?",
                      "What helped against the slugs, and which tape or lettuce?"])
    func aSelectionAskNeverRetriesWithLinesFromOutsideTheSelection(question: String) async throws {
        let engine = OwlAbsenceRetryTests.Scripted(first: "The text doesn't mention copper tape. There is no mention of slugs or lettuce.")
        let out = try await OwlChatRunner.run(Self.request(question), engine: engine) { _ in }
        #expect(!out.absenceRetried)
        #expect(engine.turns.count == 1, "one turn only: no retry prompt")
        let wire = engine.turns.flatMap { $0 }.map { m -> String in
            switch m {
            case .system(let t), .user(let t), .assistant(let t): return t
            case .toolResult(_, _, let c): return c
            case .toolCalls: return ""
            }
        }.joined(separator: "\n")
        #expect(!wire.contains("Copper tape helped") && !wire.contains("Slugs ate"), "a line from outside the selection was sent")
    }

    /// astra-857: a visible-text Ask also never triggers an absence retry reading outside the visible range.
    @Test func aVisibleAskNeverRetriesWithLinesFromOutsideTheVisibleRange() async throws {
        let doc = OwlAbsenceRetryTests.doc
        let ns = doc as NSString
        var end = 0
        for _ in 0..<10 { end = NSMaxRange(ns.lineRange(for: NSRange(location: end, length: 0))) }
        let s = OwlDocumentSnapshot(text: doc, generation: 1, visible: NSRange(location: 0, length: end),
                                    fileName: "garden.md", language: "markdown")
        let ctx = OwlChatContext.build(s, scope: .visible, budget: 5_000)!
        let req = OwlChatRequest(question: "Do these notes mention copper tape anywhere?", context: ctx, snapshot: s, useTools: true, prose: true)
        let engine = OwlAbsenceRetryTests.Scripted(first: "The document doesn't mention copper tape.")
        let out = try await OwlChatRunner.run(req, engine: engine) { _ in }
        #expect(!out.absenceRetried)
        #expect(engine.turns.count == 1, "one turn only: no retry prompt")
        let wire = engine.turns.flatMap { $0 }.map { "\($0)" }.joined(separator: "\n")
        #expect(!wire.contains("Copper tape helped") && !wire.contains("Slugs ate"), "a line outside the visible range was sent")
    }

    /// Control: the same question and answer with a trimmed whole-document scope still retries.
    @Test func theWholeDocumentScopeStillRetries() async throws {
        let engine = OwlAbsenceRetryTests.Scripted(first: "The document doesn't mention copper tape.")
        let out = try await OwlChatRunner.run(OwlAbsenceRetryTests.request("Do these notes mention copper tape anywhere?"), engine: engine) { _ in }
        #expect(out.absenceRetried)
    }
}
