import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// A Rewrite or Add Comments answer that ends without a propose_edit call
/// falls back to its first code block. That block is the rewrite of the whole
/// context only when it is about as big as the context: a snippet of one
/// function must not become an edit that deletes the other functions.
@Suite struct OwlRewriteFenceTests {
    static let doc = (1...20).map { "func f\($0)() { return \($0) }" }.joined(separator: "\n") + "\n"
    static func snap() -> OwlDocumentSnapshot {
        OwlDocumentSnapshot(text: doc, generation: 3, fileName: "a.swift", language: "swift")
    }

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

    func run(_ answer: String, doc: String? = nil, language: String = "swift", fileName: String = "a.swift") async throws -> OwlChatOutcome {
        let s = doc.map { OwlDocumentSnapshot(text: $0, generation: 3, fileName: fileName, language: language) } ?? Self.snap()
        let ctx = try #require(OwlChatContext.build(s, scope: .wholeDocument, budget: 6000))
        let req = OwlChatRequest(question: "Rewrite", action: .rewrite, context: ctx, snapshot: s, useTools: false, prose: false)
        return try await OwlChatRunner.run(req, engine: Answering(answer: answer)) { _ in }
    }

    @Test func oneFunctionSnippetGivesNoCard() async throws {
        let o = try await run("Only f3 needed a change:\n```swift\nfunc f3() -> Int { return 3 }\n```\nI simplified f3.")
        #expect(o.proposal == nil)
        #expect(o.answer.contains("func f3() -> Int"), "the answer still shows the code")
    }

    @Test func oneLineSnippetGivesNoCard() async throws {
        let o = try await run("```\nfunc f1() {}\n```")
        #expect(o.proposal == nil)
    }

    /// A real rewrite of the whole context still becomes a card, and Apply keeps every function.
    @Test func wholeRewriteStillGivesACard() async throws {
        let rewritten = Self.doc.replacingOccurrences(of: "func f3() { return 3 }", with: "func f3() -> Int { return 3 }")
        let o = try await run("Here it is:\n```swift\n" + rewritten + "```\n")
        let p = try #require(o.proposal)
        let after = (Self.doc as NSString).replacingCharacters(in: p.range, with: p.replacement)
        #expect(after.contains("func f1()") && after.contains("func f20()") && after.contains("func f3() -> Int"))
    }

    @Test func fenceSizeRule() {
        let s = Self.snap()
        let half = (1...11).map { "func f\($0)() { return \($0) }" }.joined(separator: "\n")
        #expect(OwlEditProposal.fenceCanReplace(Self.doc, lines: 1, 20, in: s))
        #expect(OwlEditProposal.fenceCanReplace(half, lines: 1, 20, in: s), "about half is the limit")
        #expect(!OwlEditProposal.fenceCanReplace("func f3() {}", lines: 1, 20, in: s))
        #expect(!OwlEditProposal.fenceCanReplace("", lines: 1, 20, in: s))
        // A one-line context rewritten as one line is fine.
        #expect(OwlEditProposal.fenceCanReplace("func f2() -> Int { return 2 }", lines: 2, 2, in: s))
        #expect(!OwlEditProposal.fenceCanReplace("x", lines: 99, 100, in: s), "lines that aren't there")
    }

    // MARK: the kind rule ("make this shorter" keeps its card)

    static let paragraph = "The harbour town lies at the mouth of a slow river, and most of its trade still arrives by water. "
        + "In spring the fishing boats leave before dawn and return at dusk with their holds full. "
        + "The market opens as soon as the first catch is landed, and the best fish is gone by nine. "
        + "Visitors are advised to arrive early, bring cash, and expect to haggle a little. "
        + "Afterwards the cafes along the quay fill with people who have nowhere in particular to be.\n"

    @Test func shortenParagraphToThirtyPercentGivesACard() async throws {
        let short = "The harbour town trades by water: boats leave before dawn, the market sells out by nine, and the quay cafes fill afterwards."
        #expect(Double(short.count) < 0.35 * Double(Self.paragraph.count))
        let o = try await run("Shorter:\n```\n" + short + "\n```\n", doc: Self.paragraph, language: "markdown", fileName: "a.md")
        let p = try #require(o.proposal, "same kind (prose over prose): a card at any size")
        #expect(p.replacement.hasPrefix("The harbour town trades by water"))
    }

    @Test func shortenParagraphInPlainTextGivesACard() async throws {
        let o = try await run("```text\nThe harbour town trades by water.\n```", doc: Self.paragraph, language: "plain", fileName: "a.txt")
        #expect(o.proposal != nil)
    }

    @Test func shortenFunctionBodyGivesACard() async throws {
        let fn = "func total(_ xs: [Int]) -> Int {\n    var sum = 0\n    for x in xs {\n        if x > 0 {\n            sum += x\n        }\n    }\n    // done\n    return sum\n}\n"
        let o = try await run("```swift\nfunc total(_ xs: [Int]) -> Int { xs.filter { $0 > 0 }.reduce(0, +) }\n```", doc: fn)
        let p = try #require(o.proposal, "one declaration, same name: code over code")
        #expect(p.replacement.contains("reduce"))
    }

    @Test func sixtyLinesOfStatementsOverOneLineGivesNoCard() async throws {
        let body = (1...60).map { "    total += compute(\($0))" }.joined(separator: "\n") + "\n"
        let o = try await run("```swift\ntotal = 0\n```", doc: body)
        #expect(o.proposal == nil)
    }

    @Test func codeFenceOverProseNeedsHalfTheLength() async throws {
        let s = OwlDocumentSnapshot(text: Self.paragraph, generation: 1, fileName: "a.md", language: "markdown")
        #expect(!OwlEditProposal.fenceCanReplace("let x = 1;", tag: "swift", lines: 1, 1, in: s), "a snippet is not the paragraph")
        let half = String(Self.paragraph.prefix(Self.paragraph.count / 2 + 20))
        #expect(OwlEditProposal.fenceCanReplace(half, tag: "text", lines: 1, 1, in: s))
    }

    @Test func proseOverCodeNeedsHalfTheLength() {
        let s = Self.snap()
        #expect(!OwlEditProposal.fenceCanReplace("These functions return their numbers.", tag: "", lines: 1, 20, in: s))
    }

    @Test func codeKeepingMostDeclarationsGetsACard() {
        let s = Self.snap()
        let most = (1...12).map { "func f\($0)() -> Int { $0 }" }.joined(separator: "\n")
        #expect(OwlEditProposal.fenceCanReplace(most, tag: "swift", lines: 1, 20, in: s), "names kept: 12 of 20")
        let renamed = (1...20).map { "func g\($0)() { }" }.joined(separator: "\n")
        #expect(!OwlEditProposal.fenceCanReplace(renamed, tag: "swift", lines: 1, 20, in: s), "none of the names")
    }
}
