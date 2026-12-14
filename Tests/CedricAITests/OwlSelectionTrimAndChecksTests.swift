import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// astra-301 follow-up (HK-47 review): a selection trimmed to fit gets no fenced-rewrite card and no edit on its
/// unsent lines; the offline checks of a selection Ask drop findings on a line it only partly selects.
@Suite struct OwlSelectionTrimAndChecksTests {
    // MARK: - Trimmed selection

    static let long = "HEADPRIVATE one MIDSTART\n" + (2...40).map { "line \($0) of the selection" }.joined(separator: "\n")
        + " MIDEND TAILPRIVATE\nOUTSIDELINE\n"

    static var longSnapshot: OwlDocumentSnapshot {
        let ns = long as NSString
        let start = ns.range(of: "MIDSTART").location
        let end = NSMaxRange(ns.range(of: "MIDEND"))
        return OwlDocumentSnapshot(text: long, generation: 1, selection: NSRange(location: start, length: end - start),
                                   visible: NSRange(location: 0, length: ns.length), fileName: "notes.txt", language: "plain")
    }

    static func trimmedContext() throws -> OwlChatContext {
        let ctx = try #require(OwlChatContext.build(longSnapshot, scope: .selection, budget: 200))
        #expect(ctx.truncated && ctx.lastLine < 40)
        return ctx
    }

    final class FenceProbe: OwlChatEngine, @unchecked Sendable {
        var title: String { "fence" }; var scoreKey: String { "fence" }; var contextBudget: Int { 5_000 }
        func turn(_ m: [OwlChatMessage], tools: [OwlToolSpec], toolbox: OwlToolbox?, maxTokens: Int,
                  onText: @escaping @Sendable (String) -> Void) async throws -> OwlTurn {
            let a = "```\nREWRITTEN selection\n```\nTightened it."
            onText(a)
            return .answer(a)
        }
    }

    final class EditProbe: OwlChatEngine, @unchecked Sendable {
        var title: String { "edit" }; var scoreKey: String { "edit" }; var contextBudget: Int { 5_000 }
        let find: String
        var turns = 0
        init(find: String) { self.find = find }
        func turn(_ m: [OwlChatMessage], tools: [OwlToolSpec], toolbox: OwlToolbox?, maxTokens: Int,
                  onText: @escaping @Sendable (String) -> Void) async throws -> OwlTurn {
            turns += 1
            if turns == 1, tools.contains(where: { $0.name == .proposeEdit }) {
                let args: OwlJSON = .object(["find": .string(find), "replace": .string("CHANGED"), "reason": .string("test")])
                return .toolCalls([OwlToolCall(name: "propose_edit", arguments: args)])
            }
            onText("done")
            return .answer("done")
        }
    }

    /// A Rewrite of a selection trimmed to the budget answered with a fenced block: no card, as any refused fence.
    @Test func trimmedSelectionFenceMakesNoCard() async throws {
        let ctx = try Self.trimmedContext()
        let r = OwlChatRequest(question: "Rewrite", action: .rewrite, context: ctx, snapshot: Self.longSnapshot, useTools: false, prose: true)
        let o = try await OwlChatRunner.run(r, engine: FenceProbe()) { _ in }
        #expect(o.proposals.isEmpty, "a card was made for a trimmed selection: \(o.proposals.map(\.original))")
    }

    /// propose_edit on a trimmed selection reaches only the lines that were sent: the unsent selected text stays
    /// byte-identical after Apply, and an edit of it is refused.
    @Test func trimmedSelectionProposeEditLeavesUnsentSelectedTextAlone() async throws {
        let s = Self.longSnapshot
        let ctx = try Self.trimmedContext()
        func run(_ find: String) async throws -> [OwlEditProposal] {
            let r = OwlChatRequest(question: "Please fix the typo.", context: ctx, snapshot: s, useTools: true, prose: true)
            return try await OwlChatRunner.run(r, engine: EditProbe(find: find)) { _ in }.proposals
        }
        // An unsent selected line, and an edit straddling the last sent line and the first unsent one: refused.
        #expect(try await run("line 30 of the selection").isEmpty)
        let straddle = "line \(ctx.lastLine) of the selection\nline \(ctx.lastLine + 1) of the selection"
        #expect(try await run(straddle).isEmpty)
        // An edit inside the sent part applies; everything after the sent range is byte-identical.
        let p = try #require(try await run("line 2 of the selection").first)
        let ns = s.text as NSString
        guard case .ready(let at) = p.state(text: ns, generation: 1) else { Issue.record("not ready"); return }
        #expect(NSMaxRange(at) <= NSMaxRange(ctx.range))
        let after = ns.replacingCharacters(in: at, with: p.replacement)
        let unsent = ns.substring(from: NSMaxRange(ctx.range))
        #expect(Data(after.utf8).suffix(unsent.utf8.count) == Data(unsent.utf8))
    }

    // MARK: - Checks on a partly selected line

    static let notes = "# Notes\nHEADTYPO start SELSTART middle\nfull line FULLTYPO here\nend SELEND TAILTYPO rest\nafter\n"

    static func notesSnapshot(selection: NSRange) -> OwlDocumentSnapshot {
        let ns = notes as NSString
        func issue(_ w: String, _ d: String) -> GrammarIssue {
            GrammarIssue(range: ns.range(of: w), original: w, description: d, corrections: [])
        }
        return OwlDocumentSnapshot(text: notes, generation: 1, selection: selection, visible: NSRange(location: 0, length: ns.length),
                                   fileName: "notes.md", language: "markdown",
                                   grammar: [issue("HEADTYPO", "head finding"), issue("FULLTYPO", "full finding"), issue("TAILTYPO", "tail finding")])
    }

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

    /// Selection from mid-line 2 to mid-line 4: the findings in the unselected head of line 2 and tail of line 4
    /// are not sent, in the checks block or anywhere in the request; the fully selected line 3 keeps its finding.
    @Test func checksDropFindingsOnPartlySelectedLines() async throws {
        let ns = Self.notes as NSString
        let start = ns.range(of: "SELSTART").location
        let s = Self.notesSnapshot(selection: NSRange(location: start, length: NSMaxRange(ns.range(of: "SELEND")) - start))
        let ctx = try #require(OwlChatContext.build(s, scope: .selection, budget: 5_000))
        let r = OwlChatRequest(question: "What problems does this have?", context: ctx, snapshot: s, useTools: false, prose: true)
        let list = try #require(r.checks(budget: 2_000))
        #expect(list.contains("FULLTYPO") || list.contains("full finding"), "\(list)")
        let probe = AllMessagesProbe()
        _ = try await OwlChatRunner.run(r, engine: probe) { _ in }
        let all = probe.sent.joined(separator: "\n")
        #expect(all.contains("OFFLINE CHECKS"))   // the block was sent ("\($0)" escapes its apostrophe)
        for leaked in ["HEADTYPO", "head finding", "TAILTYPO", "tail finding"] {
            #expect(!list.contains(leaked) && !all.contains(leaked), "sent \(leaked)")
        }
    }

    /// Guard: a fully selected first and last line keep their findings.
    @Test func checksKeepFindingsOnFullySelectedLines() throws {
        let ns = Self.notes as NSString
        let start = ns.range(of: "HEADTYPO").location
        let end = NSMaxRange(ns.range(of: "rest"))
        let s = Self.notesSnapshot(selection: NSRange(location: start, length: end - start))
        let ctx = try #require(OwlChatContext.build(s, scope: .selection, budget: 5_000))
        let r = OwlChatRequest(question: "What problems does this have?", context: ctx, snapshot: s, useTools: false, prose: true)
        let list = try #require(r.checks(budget: 2_000))
        for kept in ["HEADTYPO", "FULLTYPO", "TAILTYPO"] {
            #expect(list.contains(kept) || list.contains(kept == "HEADTYPO" ? "head finding" : kept == "FULLTYPO" ? "full finding" : "tail finding"),
                    "\(kept) missing: \(list)")
        }
    }
}
