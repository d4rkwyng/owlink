import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// cedric-use-12: what an earlier answer proposed is on its cards, and the next question couldn't see it.
@Suite struct OwlRewriteFollowUpTests {
    static let old = "The visit to the site has been moved to 12 March.", new = "The site visit is now on 12 March."
    static func doc(_ line: String, above: String = "") -> String { above + "# Visit\n\n\(line)\n\nBring boots.\n" }

    static func ask(_ q: String, now: String, proposals: [OwlEditProposal]? = nil) -> OwlChatRequest {
        let before = OwlDocumentSnapshot(text: doc(old), generation: 1, fileName: "visit.md", language: "markdown")
        let snap = OwlDocumentSnapshot(text: now, generation: 2, fileName: "visit.md", language: "markdown")
        let made = proposals ?? [OwlEditProposal.lines(3, 3, with: new, in: before)!]
        let about = OwlChatSubject(snap, scope: .wholeDocument)
        return OwlChatRequest(question: q, context: OwlChatContext.build(snap, scope: .wholeDocument, budget: 4_000)!, snapshot: snap,
                              history: [OwlChatEntry(role: .user, text: "Rewrite Selection", subject: about),
                                        OwlChatEntry(role: .owl, text: "I propose a shorter one.", proposals: made, subject: about)],
                              useTools: false, prose: true)
    }

    @Test func theNextQuestionCarriesWhatWasProposed() throws {
        let r = Self.ask("What did you change?", now: Self.doc(Self.new))
        guard case .assistant(let said)? = OwlPrompts.chatHistoryMessages(r.history).last else { Issue.record("no answer sent"); return }
        #expect(said.contains(Self.old) && said.contains(Self.new) && said.contains("Line 3"))
        // Long texts are cut, and only two changes go.
        let big = OwlDocumentSnapshot(text: (1...9).map { "\($0) " + String(repeating: "word ", count: 400) }.joined(separator: "\n"), generation: 1)
        let many = (1...5).map { OwlEditProposal.lines($0, $0, with: String(repeating: "new ", count: 400), in: big)! }
        #expect((OwlPrompts.proposedText(OwlChatEntry(role: .owl, text: "", proposals: many)) as NSString).length < 2_200)
        #expect(OwlPrompts.proposedText(OwlChatEntry(role: .owl, text: "Yes.")).isEmpty)
    }

    @Test(arguments: ["Undo that change.", "undo", "Please revert it", "Can you undo your last edit?"])
    func undoPutsTheOldTextBackWithoutAModel(question: String) async throws {
        // Text typed above it since then.
        let now = Self.doc(Self.new, above: "Draft\n")
        let o = try await OwlChatRunner.run(Self.ask(question, now: now), engine: Never()) { _ in }
        let p = try #require(o.proposals.first)
        #expect(o.proposals.count == 1)
        #expect((now as NSString).replacingCharacters(in: p.range, with: p.replacement) == Self.doc(Self.old, above: "Draft\n"))
    }

    @Test func undoNeverGuesses() async throws {
        func undo(_ now: String, _ made: [OwlEditProposal]? = nil) async throws -> OwlChatOutcome {
            try await OwlChatRunner.run(Self.ask("Undo that change.", now: now, proposals: made), engine: Never()) { _ in }
        }
        let never = try await undo(Self.doc(Self.old))
        #expect(never.proposals.isEmpty && never.answer.contains("nothing to undo"))
        // Not applied, though the new text is somewhere else.
        #expect(try await undo(Self.doc(Self.old) + Self.new + "\n").proposals.isEmpty)
        // Twice in the text, or edited since.
        #expect(try await undo(Self.doc(Self.new) + Self.new + "\n").proposals.isEmpty)
        #expect(try await undo(Self.doc("The site visit is on 13 March.")).proposals.isEmpty)
        // A short new text on another line is something else.
        let before = OwlDocumentSnapshot(text: "a = 1\nb = 2\n", generation: 1)
        let small = OwlEditProposal.lines(1, 1, with: "a = 7", in: before)!
        #expect(try await undo("x = 0\ny = 0\nz = 0\na = 7\n", [small]).proposals.isEmpty)
        #expect(try await undo("a = 7\nb = 2\n", [small]).proposals.first?.replacement == "a = 1")
        // The new text is the start of the old one: still the old one.
        let longer = OwlDocumentSnapshot(text: "Bring boots and a helmet.\n", generation: 1)
        let cut = OwlEditProposal.lines(1, 1, with: "Bring boots and", in: longer)!
        #expect(try await undo("Bring boots and a helmet.\n", [cut]).proposals.isEmpty)
    }

    @Test func otherQuestionsStillGoToTheModel() {
        for q in ["How do I undo a commit?", "Undo that change and add a title.", "What did you change?", "Does revert work here?"] {
            #expect(Self.ask(q, now: Self.doc(Self.new)).undoOfLastChange() == nil, "\(q)")
        }
        #expect(Self.ask("Undo that change.", now: Self.doc(Self.new), proposals: []).undoOfLastChange() == nil)
    }

    private struct Never: OwlChatEngine {
        var title: String { "Never" }
        var scoreKey: String { "never" }
        var contextBudget: Int { 6_000 }
        func turn(_ messages: [OwlChatMessage], tools: [OwlToolSpec], toolbox: OwlToolbox?, maxTokens: Int,
                  onText: @escaping @Sendable (String) -> Void) async throws -> OwlTurn {
            Issue.record("the model was asked")
            return .answer("")
        }
    }
}
