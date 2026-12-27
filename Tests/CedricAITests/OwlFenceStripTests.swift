import Foundation
import Testing
@testable import CedricAI
import CedricCore

@Suite struct OwlFenceStripTests {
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

    private func rewrite(_ s: OwlDocumentSnapshot, scope: OwlChatScope = .wholeDocument,
                         answer: String) async throws -> OwlChatOutcome {
        let engine = Answering(answer: answer)
        let ctx = try #require(OwlChatContext.build(s, scope: scope, budget: engine.contextBudget))
        let req = OwlChatRequest(question: "Rewrite", action: .rewrite, context: ctx, snapshot: s, useTools: false, prose: false)
        return try await OwlChatRunner.run(req, engine: engine) { _ in }
    }

    @Test("FIX - astra-523 ignores a fenced draft inside a think block")
    func fix523IgnoresDraft() async throws {
        let s = OwlDocumentSnapshot(text: "let count = 1\n", generation: 1, fileName: "a.swift", language: "swift")
        let answer = "<think>Draft:\n```swift\nlet count = 2\n```\nhmm</think>\nFinal answer: no code."
        let o = try await rewrite(s, answer: answer)
        #expect(o.proposal == nil)
    }

    @Test("FIX - astra-524a preserves record IDs in a whole-document rewrite")
    func fix524aKeepsRecordIDs() async throws {
        let original = "1042| Awaiting pickup\n1043| Shipped\n1044| Delivered"
        let s = OwlDocumentSnapshot(text: original + "\n", generation: 1)
        let block = "1042| Awaiting pickup\n1043| Held\n1044| Delivered"
        let o = try await rewrite(s, answer: "```\n\(block)\n```")
        let p = try #require(o.proposal)
        #expect(p.original == original)
        #expect(p.replacement == block)
    }

    @Test("FIX - astra-524b preserves table numbers starting at 1 on line 5")
    func fix524bKeepsTableNumbers() async throws {
        let original = "1| a\n2| b"
        let doc = "Title\nNotes\n\nTable\n\(original)\nEnd\n"
        let s = OwlDocumentSnapshot(text: doc, generation: 1, selection: (doc as NSString).range(of: original))
        let o = try await rewrite(s, scope: .selection, answer: "```\n1| x\n2| y\n```")
        let p = try #require(o.proposal)
        #expect(p.firstLine == 5)
        #expect(p.original == original)
        #expect(p.replacement == "1| x\n2| y")
    }

    @Test("GUARD - whole-document numbering is stripped across blank lines")
    func guardWholeDocumentNumbers() async throws {
        let original = "One\nTwo\nThree\n\nFive"
        let s = OwlDocumentSnapshot(text: original, generation: 1)
        let o = try await rewrite(s, answer: "```\n1| First\n2| Two\n3| Three\n4| \n5| Five\n```")
        let p = try #require(o.proposal)
        #expect(p.original == original)
        #expect(p.replacement == "First\nTwo\nThree\n\nFive")
    }

    @Test("GUARD - selection numbering is stripped starting at the first selected line")
    func guardSelectionNumbers() async throws {
        let original = "Three\nFour"
        let doc = "One\nTwo\n\(original)\nFive\n"
        let s = OwlDocumentSnapshot(text: doc, generation: 1, selection: (doc as NSString).range(of: original))
        let o = try await rewrite(s, scope: .selection, answer: "```\n3| Third\n4| Fourth\n```")
        let p = try #require(o.proposal)
        #expect(p.firstLine == 3)
        #expect(p.original == original)
        #expect(p.replacement == "Third\nFourth")
    }

    @Test("FIX - a shorter rewrite that kept the shown numbers (a gap) is stripped")
    func fixGapIsStripped() async throws {
        let s = OwlDocumentSnapshot(text: "a0\nb0\nc0", generation: 1)
        let o = try await rewrite(s, answer: "```\n1| a\n3| c\n```")
        let p = try #require(o.proposal)
        #expect(p.replacement == "a\nc")
    }

    @Test("FIX - a leading blank line does not stop the prefixes being stripped")
    func fixLeadingBlankIsStripped() async throws {
        let s = OwlDocumentSnapshot(text: "a0\nb0", generation: 1)
        let o = try await rewrite(s, answer: "```\n\n1| a\n2| b\n```")
        let p = try #require(o.proposal)
        #expect(p.replacement == "\na\nb")
    }

    @Test("GUARD - a single numbered line that does not start at the first line stays verbatim")
    func guardSingleRecordVerbatim() async throws {
        let s = OwlDocumentSnapshot(text: "old", generation: 1)
        let o = try await rewrite(s, answer: "```\n1042| x\n```")
        let p = try #require(o.proposal)
        #expect(p.replacement == "1042| x")
    }

    @Test("GUARD - a selection at line 5 answered with a gap numbered from 1 stays verbatim")
    func guardSelectionGapVerbatim() async throws {
        let original = "1| a\n2| b"
        let doc = "Title\nNotes\n\nTable\n\(original)\nEnd\n"
        let s = OwlDocumentSnapshot(text: doc, generation: 1, selection: (doc as NSString).range(of: original))
        let o = try await rewrite(s, scope: .selection, answer: "```\n1| x\n3| y\n```")
        let p = try #require(o.proposal)
        #expect(p.replacement == "1| x\n3| y")
    }

    @Test("GUARD - a rewrite with more lines than it was shown loses all its numbers")
    func guardLongerRewriteIsStripped() async throws {
        let original = "Three\nFour"
        let doc = "One\nTwo\n\(original)\nFive\n"
        let s = OwlDocumentSnapshot(text: doc, generation: 1, selection: (doc as NSString).range(of: original))
        let o = try await rewrite(s, scope: .selection, answer: "```\n3| Third\n4| Fourth\n5| More\n6| And more\n```")
        #expect(try #require(o.proposal).replacement == "Third\nFourth\nMore\nAnd more")
    }

    @Test("GUARD - a selection further down, numbered from 1 by the model, loses the numbers")
    func guardCountedAnewIsStripped() async throws {
        let original = "Three\nFour"
        let doc = "One\nTwo\n\(original)\nFive\n"
        let s = OwlDocumentSnapshot(text: doc, generation: 1, selection: (doc as NSString).range(of: original))
        let o = try await rewrite(s, scope: .selection, answer: "```\n1| Third\n2| Fourth\n```")
        #expect(try #require(o.proposal).replacement == "Third\nFourth")
    }

    @Test("FIX - Rewrite Selection answered in words keeps the selection's own numbers")
    func fixInlineRewriteKeepsRecordIDs() async throws {
        let original = "1042| Awaiting pickup\n1043| Shipped"
        let doc = "Orders\n\(original)\nEnd\n"
        let s = OwlDocumentSnapshot(text: doc, generation: 1, selection: (doc as NSString).range(of: original))
        let ctx = try #require(OwlChatContext.build(s, scope: .selection, budget: 6000))
        let req = OwlChatRequest(question: "Rewrite", action: .rewrite, context: ctx, snapshot: s, useTools: true, prose: true, inlineSelection: original)
        try #require(req.inlineRewriteRange != nil)
        let o = try await OwlChatRunner.run(req, engine: Answering(answer: "```\n1042| Waiting for pickup\n1043| Shipped\n```")) { _ in }
        #expect(try #require(o.proposal).replacement == "1042| Waiting for pickup\n1043| Shipped")
    }

    @Test("FIX - original text that already has N| prefixes is never stripped")
    func fixOriginalPrefixesKept() async throws {
        let s = OwlDocumentSnapshot(text: "1| a\n2| b", generation: 1)
        let o = try await rewrite(s, answer: "```\n1| a\n2| c\n```")
        let p = try #require(o.proposal)
        #expect(p.original == "1| a\n2| b")
        #expect(p.replacement == "1| a\n2| c")
    }
}
