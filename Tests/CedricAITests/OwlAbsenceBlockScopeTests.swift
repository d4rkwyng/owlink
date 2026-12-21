import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// cedric-use-07: the block lookup (a short key in the question names a block) runs for a whole-document Ask only.
/// A visible-text Ask sends nothing from outside the visible range through it (HK-47 rule g74).
extension OwlAbsenceRetryTests {
    /// The compose doc with 40 filler lines between the `api:` block (lines 5-14) and the `db:` block (line 55, image on 56).
    static let bigComposeDoc: String = {
        let d = composeDoc
        let at = d.range(of: "  db:\n")!.lowerBound
        let filler = (1...40).map { "# ----- filler \($0) -----\n" }.joined()
        return String(d[..<at]) + filler + String(d[at...])
    }()

    /// A whole-document Ask whose context (budget 400 characters) holds the top of the file only.
    static func wholeRequest(_ q: String, doc: String = bigComposeDoc) -> OwlChatRequest {
        let s = OwlDocumentSnapshot(text: doc, generation: 1, fileName: "compose.yml", language: "yaml")
        let ctx = OwlChatContext.build(s, scope: .wholeDocument, budget: 400)!
        return OwlChatRequest(question: q, context: ctx, snapshot: s, useTools: true, prose: true)
    }

    /// The generic words ("service", "image") never sit on one line, but the question names the `db` block.
    @Test func theDbServiceImageIsFoundWhenTheAndSearchEmpties() async throws {
        let engine = Scripted(first: "The document does not mention the db service or its image.",
                              second: "The db service uses postgres:16 (line 56).")
        let req = Self.wholeRequest("Which image does the db service use?")
        #expect(req.context.scope == .wholeDocument && req.context.lastLine < 55)
        let out = try await OwlChatRunner.run(req, engine: engine) { _ in }
        #expect(engine.turns.count == 2)
        #expect(out.absenceRetried)
        guard case .user(let prompt)? = engine.turns.dropFirst().first?.last else { Issue.record("no retry prompt"); return }
        #expect(prompt.contains("55|   db:"))
        #expect(prompt.contains("56|     image: postgres:16"))
        #expect(out.modelAnswer.contains("postgres:16"))
        #expect(out.toolCalls == 0)
    }

    /// Guard: a fact about a service that is not in the document still gives "not in the document".
    @Test func anAbsentServiceStillGivesNotInTheDocument() async throws {
        let said = "The document does not mention the cache service or its image."
        let engine = Scripted(first: said)
        let out = try await OwlChatRunner.run(Self.wholeRequest("Which image does the cache service use?"), engine: engine) { _ in }
        #expect(engine.turns.count == 1)
        #expect(!out.absenceRetried)
        #expect(out.modelAnswer == said)
        // A short word the document never has as a whole word is no anchor either.
        let e2 = Scripted(first: "The document does not mention the xq service.")
        let o2 = try await OwlChatRunner.run(Self.wholeRequest("Which image does the xq service use?"), engine: e2) { _ in }
        #expect(e2.turns.count == 1 && !o2.absenceRetried)
    }

    /// Guard (HK-47 g74): a visible-text Ask whose answer claims absence never runs the block lookup; the `db:` block
    /// lies outside the visible lines, and no message the engine receives holds a line of it.
    @Test func aVisibleAskNeverSendsTheBlockLookupLines() async throws {
        let said = "The document does not mention the db service or its image."
        let engine = Scripted(first: said, second: "The db service uses postgres:16 (line 56).")
        let ns = Self.bigComposeDoc as NSString
        var end = 0
        for _ in 0..<14 { end = NSMaxRange(ns.lineRange(for: NSRange(location: end, length: 0))) }
        let snap = OwlDocumentSnapshot(text: Self.bigComposeDoc, generation: 1, visible: NSRange(location: 0, length: end),
                                       fileName: "compose.yml", language: "yaml")
        let ctx = OwlChatContext.build(snap, scope: .visible, budget: 5_000)!
        let req = OwlChatRequest(question: "Which image does the db service use?", context: ctx, snapshot: snap, useTools: true, prose: true)
        #expect(req.context.scope == .visible && req.context.lastLine == 14)
        let out = try await OwlChatRunner.run(req, engine: engine) { _ in }
        let all = engine.turns.flatMap { $0 }.map { "\($0)" }.joined(separator: "\n")
        #expect(all.contains("example/api:4.2"))
        #expect(!all.contains("postgres:16") && !all.contains("POSTGRES_USER") && !all.contains("  db:"), "block lines were sent")
        #expect(engine.turns.count == 1)
        #expect(!out.absenceRetried)
        #expect(out.modelAnswer == said)
    }
}
