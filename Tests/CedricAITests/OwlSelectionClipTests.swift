import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// astra-301: a selection Ask sends only the selected characters. Selecting from the middle of one line to the
/// middle of the next sent both whole lines: the unselected head of the first and tail of the last went too.
@Suite struct OwlSelectionClipTests {
    static let text = "HEADPRIVATE alpha MIDSTART beta\ngamma MIDEND TAILPRIVATE delta\nOUTSIDELINE last\n"

    /// From "MIDSTART" (mid-line 1) to the end of "MIDEND" (mid-line 2).
    static var snapshot: OwlDocumentSnapshot {
        let ns = text as NSString
        let start = ns.range(of: "MIDSTART").location
        let end = NSMaxRange(ns.range(of: "MIDEND"))
        return OwlDocumentSnapshot(text: text, generation: 1, selection: NSRange(location: start, length: end - start),
                                   visible: NSRange(location: 0, length: ns.length), fileName: "notes.txt", language: "plain")
    }

    /// Records every message of the first turn.
    final class AllMessagesProbe: OwlChatEngine, @unchecked Sendable {
        var title: String { "all" }; var scoreKey: String { "all" }; var contextBudget: Int { 5_000 }
        var sent: [String] = []
        func turn(_ m: [OwlChatMessage], tools: [OwlToolSpec], toolbox: OwlToolbox?, maxTokens: Int,
                  onText: @escaping @Sendable (String) -> Void) async throws -> OwlTurn {
            if sent.isEmpty { sent = m.map { "\($0)" } }
            onText("ok")
            return .answer("ok")
        }
    }

    static let unselected = ["HEADPRIVATE", "alpha", "TAILPRIVATE", "delta", "OUTSIDELINE"]

    @Test func selectionAskSendsOnlyTheSelectedCharacters() async throws {
        let s = Self.snapshot
        let ctx = try #require(OwlChatContext.build(s, scope: .selection, budget: 5_000))
        #expect(ctx.firstLine == 1 && ctx.lastLine == 2)
        #expect(ctx.numbered.contains("MIDSTART beta") && ctx.numbered.contains("gamma MIDEND"))
        let inContext = Self.unselected.filter { ctx.numbered.contains($0) }
        #expect(inContext.isEmpty, "the context holds unselected text: \(inContext)")
        let r = OwlChatRequest(question: "What is this?", context: ctx, snapshot: s, useTools: false, prose: true)
        let probe = AllMessagesProbe()
        _ = try await OwlChatRunner.run(r, engine: probe) { _ in }
        let all = probe.sent.joined(separator: "\n")
        #expect(all.contains("MIDSTART beta") && all.contains("gamma MIDEND"))
        let leaked = Self.unselected.filter { all.contains($0) }
        #expect(leaked.isEmpty, "the request sent unselected text: \(leaked)")
    }

    @Test func getSelectionReturnsOnlyTheSelectedCharacters() {
        let r = OwlTools.run(OwlToolCall(name: "get_selection"), on: Self.snapshot)
        #expect(r.text.contains("lines 1-2"), "\(r.text)")
        #expect(r.text.contains("MIDSTART beta") && r.text.contains("gamma MIDEND"), "\(r.text)")
        let leaked = Self.unselected.filter { r.text.contains($0) }
        #expect(leaked.isEmpty, "get_selection returned unselected text: \(leaked)")
    }

    // MARK: - Trimming

    /// A selection trimmed to the budget keeps whole lines of the selection and still nothing outside it.
    @Test func trimmedSelectionKeepsOnlySelectedCharacters() throws {
        let text = "HEADPRIVATE one MIDSTART\n" + (2...40).map { "line \($0) of the selection" }.joined(separator: "\n")
            + " MIDEND TAILPRIVATE\nOUTSIDELINE\n"
        let ns = text as NSString
        let start = ns.range(of: "MIDSTART").location
        let end = NSMaxRange(ns.range(of: "MIDEND"))
        let s = OwlDocumentSnapshot(text: text, generation: 1, selection: NSRange(location: start, length: end - start))
        let ctx = try #require(OwlChatContext.build(s, scope: .selection, budget: 200))
        #expect(ctx.truncated && ctx.firstLine == 1 && ctx.lastLine < 40)
        #expect((ctx.numbered as NSString).length <= 200)
        #expect(ctx.numbered.hasPrefix("1| MIDSTART\n2| line 2 of the selection"))
        #expect(!ctx.numbered.contains("HEADPRIVATE") && !ctx.numbered.contains("TAILPRIVATE") && !ctx.numbered.contains("MIDEND"))
        // The range is what was shown: from the selection's start to the end of the last line kept.
        #expect(ctx.range.location == start)
        #expect(NSMaxRange(ctx.range) == NSMaxRange(s.lines.contentRange(ofLine: ctx.lastLine - 1)))
        #expect(ctx.label == "Selection (\(ctx.lastLine) lines, trimmed)")
    }

    // MARK: - Edits on a mid-line selection

    /// Makes one propose_edit call (find, replace), then answers.
    final class EditProbe: OwlChatEngine, @unchecked Sendable {
        var title: String { "edit" }; var scoreKey: String { "edit" }; var contextBudget: Int { 5_000 }
        let find: String, replace: String
        var results: [String] = []
        var turns = 0
        init(find: String, replace: String) { self.find = find; self.replace = replace }
        func turn(_ m: [OwlChatMessage], tools: [OwlToolSpec], toolbox: OwlToolbox?, maxTokens: Int,
                  onText: @escaping @Sendable (String) -> Void) async throws -> OwlTurn {
            turns += 1
            for case .toolResult(_, _, let content) in m { results.append(content) }
            if turns == 1, tools.contains(where: { $0.name == .proposeEdit }) {
                let args: OwlJSON = .object(["find": .string(find), "replace": .string(replace), "reason": .string("test")])
                return .toolCalls([OwlToolCall(name: "propose_edit", arguments: args)])
            }
            onText("done")
            return .answer("done")
        }
    }

    /// Answers a quick action with a fenced block and no tool call.
    final class FenceProbe: OwlChatEngine, @unchecked Sendable {
        var title: String { "fence" }; var scoreKey: String { "fence" }; var contextBudget: Int { 5_000 }
        let block: String
        init(block: String) { self.block = block }
        func turn(_ m: [OwlChatMessage], tools: [OwlToolSpec], toolbox: OwlToolbox?, maxTokens: Int,
                  onText: @escaping @Sendable (String) -> Void) async throws -> OwlTurn {
            let a = "```\n\(block)\n```\nTightened it."
            onText(a)
            return .answer(a)
        }
    }

    /// Applies `p` as the card does (its live state), or nil when Apply would be off.
    static func applied(_ p: OwlEditProposal, to text: String, generation: Int = 1) -> String? {
        let ns = text as NSString
        let refreshed = OwlEditProposal.refresh([p], text: ns, generation: generation, readOnly: false).states.first
        guard case .ready(let r)? = refreshed, case .ready(let r2) = p.state(text: ns, generation: generation), r == r2 else { return nil }
        return ns.replacingCharacters(in: r, with: p.replacement)
    }

    /// The unselected head of line 1 and tail of line 2 (and the line after) are byte-identical after Apply.
    static func expectHeadAndTailUnchanged(_ after: String) {
        let ns = text as NSString
        let sel = snapshot.selection
        let head = ns.substring(to: sel.location)
        let tail = ns.substring(from: NSMaxRange(sel))
        #expect(Data(after.utf8).starts(with: Data(head.utf8)), "head changed: \(after.debugDescription)")
        #expect(Data(after.utf8).suffix(tail.utf8.count) == Data(tail.utf8), "tail changed: \(after.debugDescription)")
    }

    @Test func proposeEditOnAMidLineSelectionAppliesOnlyInsideIt() async throws {
        let s = Self.snapshot
        let ctx = try #require(OwlChatContext.build(s, scope: .selection, budget: 5_000))
        #expect(ctx.range == s.selection)
        let r = OwlChatRequest(question: "Please fix the typo.", context: ctx, snapshot: s, useTools: true, prose: true)
        let o = try await OwlChatRunner.run(r, engine: EditProbe(find: "MIDSTART beta\ngamma MIDEND", replace: "CHANGED")) { _ in }
        let p = try #require(o.proposals.first)
        #expect(o.proposals.count == 1)
        let after = try #require(Self.applied(p, to: Self.text))
        #expect(after == "HEADPRIVATE alpha CHANGED TAILPRIVATE delta\nOUTSIDELINE last\n")
        Self.expectHeadAndTailUnchanged(after)
    }

    /// An edit whose find reaches into the unselected head or tail of a partly selected line is refused.
    @Test func proposeEditReachingIntoTheUnselectedPartOfALineIsRefused() async throws {
        let s = Self.snapshot
        let ctx = try #require(OwlChatContext.build(s, scope: .selection, budget: 5_000))
        for find in ["alpha MIDSTART", "MIDEND TAILPRIVATE", "HEADPRIVATE alpha MIDSTART beta"] {
            let r = OwlChatRequest(question: "Please fix the typo.", context: ctx, snapshot: s, useTools: true, prose: true)
            let probe = EditProbe(find: find, replace: "X")
            let o = try await OwlChatRunner.run(r, engine: probe) { _ in }
            #expect(o.proposals.isEmpty, "an edit of \(find.debugDescription) outside the selection was proposed")
            let quoted = probe.results.joined(separator: "\n")
            #expect(!quoted.contains("HEADPRIVATE") && !quoted.contains("TAILPRIVATE"), "\(quoted)")
        }
    }

    /// A Rewrite answered with a fenced block (no tools) replaces exactly the selected characters.
    @Test func rewriteFenceOnAMidLineSelectionReplacesOnlyTheSelection() async throws {
        let s = Self.snapshot
        let ctx = try #require(OwlChatContext.build(s, scope: .selection, budget: 5_000))
        let r = OwlChatRequest(question: "Rewrite", action: .rewrite, context: ctx, snapshot: s, useTools: false, prose: true)
        let o = try await OwlChatRunner.run(r, engine: FenceProbe(block: "REWRITTEN words\nhere")) { _ in }
        let p = try #require(o.proposals.first)
        #expect(p.range == s.selection && p.original == "MIDSTART beta\ngamma MIDEND")
        let after = try #require(Self.applied(p, to: Self.text))
        #expect(after == "HEADPRIVATE alpha REWRITTEN words\nhere TAILPRIVATE delta\nOUTSIDELINE last\n")
        Self.expectHeadAndTailUnchanged(after)
        // Once the selected text changed, Apply is off rather than landing elsewhere.
        let edited = Self.text.replacingOccurrences(of: "MIDSTART", with: "MIDSTART!")
        #expect(Self.applied(p, to: edited, generation: 2) == nil)
    }

    // MARK: - Empty and whitespace-only selections (kept as main had them)

    /// Main: an empty selection is no selection (`hasSelection` is `length > 0`): no Selection scope, the default is
    /// the whole document, build returns nil, and get_selection says nothing is selected.
    @Test func emptySelectionIsNoSelectionAsOnMain() {
        let s = OwlDocumentSnapshot(text: Self.text, generation: 1, selection: NSRange(location: 20, length: 0))
        #expect(!s.hasSelection)
        #expect(OwlChatContext.build(s, scope: .selection, budget: 5_000) == nil)
        #expect(!OwlChatContext.scopes(for: s, budget: 5_000).contains(.selection))
        #expect(OwlChatContext.defaultScope(for: s, budget: 5_000) == .wholeDocument)
        #expect(OwlTools.run(OwlToolCall(name: "get_selection"), on: s).text == "(nothing selected)")
    }

    /// Main: a whitespace-only selection is a selection like any other (no trimming test). It now sends only the
    /// selected whitespace, never the words around it.
    @Test func whitespaceOnlySelectionIsASelectionAndSendsOnlyTheWhitespace() throws {
        let text = "HEADWORD   TAILWORD\nnext line\n"
        let ns = text as NSString
        let spaces = NSRange(location: ns.range(of: "HEADWORD").length, length: 3)
        let s = OwlDocumentSnapshot(text: text, generation: 1, selection: spaces)
        #expect(s.hasSelection)
        #expect(OwlChatContext.scopes(for: s, budget: 5_000).contains(.selection))
        #expect(OwlChatContext.defaultScope(for: s, budget: 5_000) == .selection)
        let ctx = try #require(OwlChatContext.build(s, scope: .selection, budget: 5_000))
        #expect(ctx.numbered == "1|    " && ctx.range == spaces && ctx.label == "Selection (1 line)")
        #expect(OwlTools.run(OwlToolCall(name: "get_selection"), on: s).text == "Selected text (lines 1-1):\n1|    ")
        // Only a newline selected: still a selection, and nothing of either line is sent.
        let newline = NSRange(location: ns.range(of: "\n").location, length: 1)
        let n = OwlDocumentSnapshot(text: text, generation: 1, selection: newline)
        let nctx = try #require(OwlChatContext.build(n, scope: .selection, budget: 5_000))
        #expect(nctx.numbered == "1| ")
        #expect(!nctx.numbered.contains("TAILWORD") && !nctx.numbered.contains("next"))
    }
}
