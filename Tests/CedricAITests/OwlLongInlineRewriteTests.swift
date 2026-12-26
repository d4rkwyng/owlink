import Foundation
import Testing
import CedricAI
import CedricCore

@Suite struct OwlLongInlineRewriteTests {
    private static let selection = String(repeating: "word ", count: 399) + "text🦉"

    private func snapshot(_ selected: String) -> OwlDocumentSnapshot {
        let text = "Before " + selected + " after"
        return OwlDocumentSnapshot(text: text, generation: 1, selection: (text as NSString).range(of: selected))
    }

    private func edit(_ find: String, _ replace: String = "Shorter") -> OwlToolCall {
        OwlToolCall(name: "propose_edit", arguments: .object([
            "find": .string(find), "replace": .string(replace), "reason": .string("Shorten")
        ]))
    }

    @Test func rewriteAcceptsTheEntireLongSelection() async throws {
        let s = snapshot(Self.selection)
        #expect(s.selection.length == 2_001)
        let context = try #require(OwlChatContext.build(s, scope: .selection, budget: 5_000))
        let request = OwlChatRequest(question: "Rewrite Selection", action: .rewrite, context: context,
                                     snapshot: s, useTools: true, prose: true, inlineSelection: Self.selection)
        let engine = OwlSelectionToolsTests.ToolCaller([edit(Self.selection)])
        let outcome = try await OwlChatRunner.run(request, engine: engine) { _ in }
        let p = try #require(outcome.proposal)
        #expect(p.anchor == .text && p.original == Self.selection && p.replacement == "Shorter")
        #expect(p.scopeRange == s.selection)
        #expect(p.state(text: s.text as NSString, generation: s.generation) == .ready(s.selection))
    }

    @Test func selectionScopeAloneKeepsTheFindLimit() {
        let s = snapshot(Self.selection)
        let box = OwlToolbox(snapshot: s, allowed: [.proposeEdit], confinedTo: s.selection)
        let r = box.run(edit(Self.selection))
        #expect(!r.ok && r.text.contains("too long: find at most \(OwlTools.maxFindLength)"), "refused for another reason: \(r.text)")
        #expect(box.proposals.isEmpty)
    }

    @Test func inlineRewriteRejectsPartialAndOutsideMatches() {
        let s = snapshot(Self.selection)
        let box = OwlToolbox(snapshot: s, allowed: [.proposeEdit], inlineSelection: Self.selection)
        #expect(!box.run(edit("text🦉")).ok)
        #expect(!box.run(edit("Before")).ok)
        #expect(box.proposals.isEmpty)
    }

    @Test func inlineRewriteKeepsTheReplacementLimit() {
        let boundary = String(repeating: "a", count: 2_000)
        for selected in [boundary, Self.selection] {
            let box = OwlToolbox(snapshot: snapshot(selected), allowed: [.proposeEdit], inlineSelection: selected)
            let r = box.run(edit(selected, String(repeating: "b", count: 1_999) + "🦉"))
            #expect(!r.ok && r.text.contains("replace at most \(OwlTools.maxReplaceLength)"), "refused for another reason: \(r.text)")
            #expect(box.proposals.isEmpty)
        }
        let box = OwlToolbox(snapshot: snapshot(boundary), allowed: [.proposeEdit], inlineSelection: boundary)
        #expect(box.run(edit(boundary, String(repeating: "b", count: 2_000))).ok)
    }

    /// Answers in words, never with a tool call.
    private final class Writer: OwlChatEngine, @unchecked Sendable {
        var title: String { "writer" }; var scoreKey: String { "writer" }; var contextBudget: Int { 5_000 }
        var usesServer: Bool { true }
        let said: String
        init(_ said: String) { self.said = said }
        func turn(_ m: [OwlChatMessage], tools: [OwlToolSpec], toolbox: OwlToolbox?, maxTokens: Int,
                  onText: @escaping @Sendable (String) -> Void) async throws -> OwlTurn {
            if !said.isEmpty { onText(said) }
            return .answer(said)
        }
    }

    private func rewrite(_ selected: String, saying said: String, clipped: Bool = false) async throws -> (OwlChatOutcome, OwlDocumentSnapshot) {
        let s = snapshot(selected)
        let context = try #require(OwlChatContext.build(s, scope: .selection, budget: 5_000))
        let request = OwlChatRequest(question: "Rewrite Selection", action: .rewrite, context: context, snapshot: s, useTools: true,
                                     prose: true, inlineSelection: selected, inlineSelectionNote: clipped ? "The selection was truncated" : nil)
        return (try await OwlChatRunner.run(request, engine: Writer(said)) { _ in }, s)
    }

    /// astra-884, cedric-use-11: the model wrote the rewrite as a block instead of calling the tool.
    @Test func aRewriteWrittenAsABlockGetsACardForExactlyTheSelection() async throws {
        let (outcome, s) = try await rewrite("the words that were selected", saying: "Shorter:\n\n```\nthe selected words\n```\n")
        let p = try #require(outcome.proposal)
        #expect(p.range == s.selection && p.original == "the words that were selected" && p.replacement == "the selected words")
        #expect(p.state(text: s.text as NSString, generation: s.generation) == .ready(s.selection))
        #expect(!outcome.answer.contains(OwlChatOutcome.noEditNote))
    }

    /// Part of the selection was sent: its block is no rewrite of all of it.
    @Test func aClippedSelectionGetsNoCardFromABlock() async throws {
        let (outcome, _) = try await rewrite("the words that were selected", saying: "```\nthe selected words\n```", clipped: true)
        #expect(outcome.proposals.isEmpty)
        #expect(outcome.answer.hasSuffix(OwlChatOutcome.noEditNote))
    }

    @Test func aRewriteWithoutAnEditSaysSo() async throws {
        for said in ["It already reads well.", "", "<think>hm</think>"] {
            let (outcome, _) = try await rewrite("the words that were selected", saying: said)
            #expect(outcome.proposals.isEmpty)
            #expect(outcome.answer.hasSuffix(OwlChatOutcome.noEditNote), "\(said) -> \(outcome.answer)")
        }
    }

    /// A server gets a placeholder in a token's place. A block that repeats it would write "[secret-1]" over the
    /// token, so it gets no card, from Rewrite Selection or from the Rewrite button; propose_edit refuses it too.
    @Test func aBlockNeverPutsAPlaceholderOverAToken() async throws {
        let token = "ghp_" + "A1b2C3d4E5f6G7h8I9j0K1l2M3n4O5p6Q7r8"
        let selected = "use the token " + token + " to log in"
        let block = "```\nlog in with [secret-1]\n```"
        let (inline, s) = try await rewrite(selected, saying: block)
        #expect(inline.proposals.isEmpty)
        #expect(inline.answer.contains(OwlChatOutcome.noEditNote))
        let context = try #require(OwlChatContext.build(s, scope: .selection, budget: 5_000))
        let button = OwlChatRequest(question: "Rewrite", action: .rewrite, context: context, snapshot: s, useTools: true, prose: true)
        #expect(try await OwlChatRunner.run(button, engine: Writer(block)) { _ in }.proposals.isEmpty)
        // One that keeps the token is fine.
        let kept = try await OwlChatRunner.run(button, engine: Writer("```\nlog in with \(token)\n```")) { _ in }
        #expect(kept.proposals.count == 1)
    }

    /// astra-809: the Rewrite and Add Comments buttons end without a card too, as when the new text holds a block of its own.
    @Test func theButtonsSayWhenThereIsNoEdit() async throws {
        let s = OwlDocumentSnapshot(text: "Intro\n\n```\nls\n```\n\nOutro\n", generation: 1, language: "markdown")
        let context = try #require(OwlChatContext.build(s, scope: .wholeDocument, budget: 5_000))
        for action in [OwlQuickAction.rewrite, .addComments] {
            let request = OwlChatRequest(question: "", action: action, context: context, snapshot: s, useTools: true, prose: true)
            let nested = "```\nIntro\n\n```\nls -l\n```\n\nOutro\n```"
            for said in [nested, "It already reads well."] {
                let outcome = try await OwlChatRunner.run(request, engine: Writer(said)) { _ in }
                #expect(outcome.proposals.isEmpty)
                #expect(outcome.answer.hasSuffix(OwlChatOutcome.noEditNote))
            }
        }
        let explain = OwlChatRequest(question: "", action: .explain, context: context, snapshot: s, useTools: true, prose: true)
        #expect(try await OwlChatRunner.run(explain, engine: Writer("A listing.")) { _ in }.answer == "A listing.")
    }
}
