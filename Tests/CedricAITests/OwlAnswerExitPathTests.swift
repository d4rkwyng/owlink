import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// Where an answer's text leaves the model layer: what goes into the user's file never holds the
/// unread-line marker, though the stored answer keeps it.
@Suite struct OwlAnswerExitPathTests {
    struct Answering: OwlChatEngine {
        let answer: String
        var title: String { "fixed" }
        var scoreKey: String { "fixed" }
        var contextBudget: Int { 6000 }
        func turn(_ messages: [OwlChatMessage], tools: [OwlToolSpec], toolbox: OwlToolbox?, maxTokens: Int,
                  onText: @escaping @Sendable (String) -> Void) async throws -> OwlTurn {
            onText(answer)
            return .answer(answer)
        }
    }

    static let doc = "func total(_ xs: [Int]) -> Int {\n    var sum = 0\n    for x in xs {\n        if x > 0 {\n            sum += x\n        }\n    }\n    // done\n    return sum\n}\n"

    /// A Rewrite whose code block cites an unread line (so the stored answer carries the marker) and echoes the
    /// marker's words: the edit that Apply puts into the file is clean.
    @Test func insertingARewriteWithAFlaggedAnswerPutsNoMarkerInTheFile() async throws {
        let s = OwlDocumentSnapshot(text: Self.doc, generation: 3, fileName: "a.swift", language: "swift")
        let ctx = try #require(OwlChatContext.build(s, scope: .wholeDocument, budget: 6000))
        let req = OwlChatRequest(question: "Rewrite", action: .rewrite, context: ctx, snapshot: s, useTools: false, prose: false)
        let answer = "Shorter, as on line 99:\n```swift\nfunc total(_ xs: [Int]) -> Int { xs.filter { $0 > 0 }.reduce(0, +) } // see line 99 (not among the lines read)\n```"
        let o = try await OwlChatRunner.run(req, engine: Answering(answer: answer)) { _ in }
        // The stored answer is flagged for the checks; the file never is.
        #expect(o.answer.contains(OwlCitations.flag))
        let p = try #require(o.proposal)
        #expect(p.replacement.contains("reduce"))
        #expect(!p.replacement.contains(OwlCitations.flag) && !p.replacement.contains("not among the lines read"))
        let after = (Self.doc as NSString).replacingCharacters(in: p.range, with: p.replacement)
        #expect(!after.contains("not among the lines read") && after.contains("reduce"))
    }
}
