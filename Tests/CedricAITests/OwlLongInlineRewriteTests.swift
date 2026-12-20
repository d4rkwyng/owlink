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
}
