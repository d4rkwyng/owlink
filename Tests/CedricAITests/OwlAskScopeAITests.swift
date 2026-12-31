import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// Ask Cedric on a document shown in part (0.4.0): the digest (outline
/// with counts, matching lines) for a model without the tool gate's
/// trust, get_outline's counts for one with tools, the coverage note
/// before the answer, and none of it when the model saw everything.
@Suite struct OwlAskScopeAITests {
    static let doc: String = {
        var s = "# Games\n"
        for sys in ["NES", "SNES", "Genesis"] {
            s += "## \(sys)\n"
            for i in 1...60 { s += "- \(sys) game \(i)\n" }
        }
        return s
    }()   // 184 lines
    static func snap(visibleLines: Int = 20) -> OwlDocumentSnapshot {
        let ns = doc as NSString
        var end = 0
        for _ in 0..<visibleLines { end = NSMaxRange(ns.lineRange(for: NSRange(location: end, length: 0))) }
        return OwlDocumentSnapshot(text: doc, generation: 1, visible: NSRange(location: 0, length: end),
                                   fileName: "games.md", language: "markdown")
    }
    static func request(_ q: String = "How many games per system?", action: OwlQuickAction? = nil, scope: OwlChatScope = .visible,
                        useTools: Bool = false, budget: Int = 5_000) -> OwlChatRequest {
        let s = snap()
        let ctx = OwlChatContext.build(s, scope: scope, budget: budget)!
        return OwlChatRequest(question: q, action: action, context: ctx, snapshot: s, useTools: useTools, prose: true)
    }

    /// The whole document trimmed to the budget (lines 1-N shown): the one scope that still gets a digest.
    static func trimmedWhole(_ q: String = "How many games per system?") -> OwlChatRequest {
        let s = snap()
        let ctx = OwlChatContext.build(s, scope: .wholeDocument, budget: 600)!
        return OwlChatRequest(question: q, action: nil, context: ctx, snapshot: s, useTools: false, prose: true)
    }

    /// Records what it was offered and its prompt, makes `call` once if offered tools, then answers.
    final class Probe: OwlChatEngine, @unchecked Sendable {
        var title: String { "probe" }; var scoreKey: String { "probe" }; var contextBudget: Int { 5_000 }
        var offered: [[String]] = []
        var system = ""
        var user = ""
        let call: OwlToolCall?
        init(call: OwlToolCall? = OwlToolCall(name: "get_outline")) { self.call = call }
        func turn(_ m: [OwlChatMessage], tools: [OwlToolSpec], toolbox: OwlToolbox?, maxTokens: Int,
                  onText: @escaping @Sendable (String) -> Void) async throws -> OwlTurn {
            offered.append(tools.map(\.name.rawValue))
            if case .system(let s)? = m.first { system = s }
            if offered.count == 1, case .user(let u)? = m.last { user = u }
            if let call, !tools.isEmpty, offered.count == 1 { return .toolCalls([call]) }
            onText("Each has 60.")
            return .answer("Each has 60.")
        }
    }

    @Test func toolsAreUnchangedTheDigestIsTheUngatedPath() {
        // No tools without the gate's trust (the digest instead); the full set with it.
        #expect(Self.request().tools.isEmpty)
        #expect(Self.request(scope: .wholeDocument, useTools: true).tools.contains(.getOutline))
        let sys = OwlPrompts.chatSystem(toolsOn: false, digest: true)
        #expect(sys.contains("count from the outline") && sys.contains("Never answer as if you had seen lines you haven't"))
        // Without a digest the prompts are what the tool eval measured.
        #expect(!OwlPrompts.chatSystem(toolsOn: false).contains("outline"))
        #expect(OwlPrompts.chatSystem(toolsOn: true, digest: true) == OwlPrompts.chatSystem(toolsOn: true))
    }

    @Test func coverageNoteSaysWhatWasSeen() {
        let r = Self.request()
        #expect(r.coverageNote() == "I can see lines 1–20 of 184.")
        #expect(r.coverageNote(linesRead: IndexSet(integersIn: 100...120), looks: [.getOutline])
                == "I can see lines 1–20 and 100–120 of 184, plus the outline and counts of the whole file.")
        #expect(r.coverageNote(linesRead: IndexSet(integersIn: 21...184)) == nil)
        #expect(Self.request(scope: .wholeDocument, budget: 50_000).coverageNote() == nil)
        #expect(Self.request("Explain", action: .explain).coverageNote() == nil)
        // A pure sum has no note. General knowledge keeps it (France is not in this file).
        // A question that only points at the document keeps it.
        #expect(Self.request("What is 12 times 7?").coverageNote() == nil)
        #expect(Self.request("3+4*2").coverageNote() == nil)
        #expect(Self.request("What is the capital of France?").coverageNote() == "I can see lines 1–20 of 184.")
        #expect(Self.request("What's this about?").coverageNote() == "I can see lines 1–20 of 184.")
        #expect(Self.request("Explain this.").coverageNote() == "I can see lines 1–20 of 184.")
        #expect(Self.request("What does it say about multiplayer?").coverageNote() == "I can see lines 1–20 of 184.")
        // The whole document asked for but trimmed to the budget: said too.
        let trimmed = Self.request(scope: .visible, budget: 200)
        #expect(trimmed.coverageNote()?.hasPrefix("I can see lines 1–") == true)
    }

    @Test func ungatedRunnerSendsTheDigestAndSaysCoverageFirst() async throws {
        let probe = Probe()
        let events = TextBuffer()
        let r = Self.trimmedWhole("How many games for Genesis?")
        let last = r.context.lastLine
        #expect(r.context.scope == .wholeDocument && r.context.truncated && last < 119)
        let o = try await OwlChatRunner.run(r, engine: probe) { e in if case .text(let t) = e { events.append(t) } }
        #expect(probe.offered == [[]])
        #expect(probe.system.contains("count from the outline"))
        #expect(probe.user.contains("OUTLINE OF THE WHOLE DOCUMENT") && probe.user.contains("124| ## Genesis"))
        #expect(probe.user.hasSuffix("How many games for Genesis?"))
        // Shown 1-last; the digest showed 119-129 and the outline.
        let note = "I can see lines 1–\(last) and 119–129 of 184, plus the outline and counts of the whole file."
        #expect(o.answer == note + "\n\nEach has 60.")
        #expect(events.value == o.answer)
        #expect(o.coverageNote == note && o.modelAnswer == "Each has 60.")
    }

    /// Proposes one edit, then says nothing.
    final class SilentEditor: OwlChatEngine, @unchecked Sendable {
        var title: String { "editor" }; var scoreKey: String { "editor" }; var contextBudget: Int { 5_000 }
        let find: String
        var turns = 0
        init(find: String) { self.find = find }
        func turn(_ m: [OwlChatMessage], tools: [OwlToolSpec], toolbox: OwlToolbox?, maxTokens: Int,
                  onText: @escaping @Sendable (String) -> Void) async throws -> OwlTurn {
            turns += 1
            guard turns == 1 else { return .answer("") }
            return .toolCalls([OwlToolCall(name: "propose_edit", arguments: .object(["find": .string(find), "replace": .string("New words")]))])
        }
    }

    /// cedric-scope-02: an edit card alone said nothing about the lines that weren't sent.
    @Test func anEditOfPartOfTheDocumentSaysWhichPart() async throws {
        let s = Self.snap()
        let first = (s.text as NSString).substring(with: s.lines.contentRange(ofLine: 0))
        func request(_ budget: Int) -> OwlChatRequest {
            OwlChatRequest(question: "Rewrite the title", action: nil, context: OwlChatContext.build(s, scope: .wholeDocument, budget: budget)!,
                           snapshot: s, useTools: true, prose: true)
        }
        let part = request(600)
        let o = try await OwlChatRunner.run(part, engine: SilentEditor(find: first)) { _ in }
        #expect(o.proposals.count == 1)
        #expect(o.answer == "I can see lines 1–\(part.context.lastLine) of 184.")
        #expect(o.modelAnswer.isEmpty)
        // GUARD: the whole document was sent, so there is nothing to say.
        let whole = try await OwlChatRunner.run(request(50_000), engine: SilentEditor(find: first)) { _ in }
        #expect(whole.proposals.count == 1 && whole.answer.isEmpty)
    }

    @Test func rewriteOfATrimmedDocumentSaysWhichPart() {
        let s = Self.snap()
        func note(_ action: OwlQuickAction, _ budget: Int) -> String? {
            OwlChatRequest(question: "", action: action, context: OwlChatContext.build(s, scope: .wholeDocument, budget: budget)!,
                           snapshot: s, useTools: false, prose: true).coverageNote()
        }
        #expect(note(.rewrite, 600)?.hasPrefix("I can see lines 1–") == true)
        #expect(note(.rewrite, 50_000) == nil)
        #expect(note(.explain, 600) == nil)
    }

    /// Records every message of the first turn, not just the last user one.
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

    /// Asking about a selection sends the selection, not the headings of the rest of the document.
    @Test func selectionAskSendsNoOutlineOrOutsideLines() async throws {
        let ns = Self.doc as NSString
        let start = ns.range(of: "- NES game 3").location
        let sel = NSRange(location: start, length: NSMaxRange(ns.range(of: "- NES game 5")) - start)
        let s = OwlDocumentSnapshot(text: Self.doc, generation: 1, selection: sel,
                                    visible: NSRange(location: 0, length: ns.length), fileName: "games.md", language: "markdown")
        let ctx = try #require(OwlChatContext.build(s, scope: .selection, budget: 5_000))
        let r = OwlChatRequest(question: "How many games per system?", context: ctx, snapshot: s, useTools: false, prose: true)
        let probe = AllMessagesProbe()
        _ = try await OwlChatRunner.run(r, engine: probe) { _ in }
        let all = probe.sent.joined(separator: "\n")
        #expect(all.contains("NES game 3"))
        #expect(!all.contains("OUTLINE OF THE WHOLE DOCUMENT"))
        let outside = ["## SNES", "## Genesis", "## NES", "# Games"]
        let leaked = outside.filter { all.contains($0) }
        #expect(leaked.isEmpty, "headings outside the selection were sent: \(leaked)")
        #expect(r.contextAdditions(engineBudget: 5_000).digest == nil)
    }

    /// A visible-text Ask sends what the chip says and no outline of the rest (main's rule: only a whole-document Ask gets a digest).
    @Test func visibleAskSendsNoOutline() async throws {
        let probe = AllMessagesProbe()
        _ = try await OwlChatRunner.run(Self.request("How many games per system?"), engine: probe) { _ in }
        let all = probe.sent.joined(separator: "\n")
        #expect(!all.contains("OUTLINE OF THE WHOLE DOCUMENT"))
        #expect(!all.contains("## Genesis"))
    }

    static func selectionSnapshot(grammar: [GrammarIssue] = []) -> OwlDocumentSnapshot {
        let ns = doc as NSString
        let start = ns.range(of: "- NES game 3").location
        let sel = NSRange(location: start, length: NSMaxRange(ns.range(of: "- NES game 5")) - start)
        return OwlDocumentSnapshot(text: doc, generation: 1, selection: sel, visible: NSRange(location: 0, length: ns.length),
                                   fileName: "games.md", language: "markdown", grammar: grammar)
    }

    /// A selection Ask offers no tool that returns text from outside the selection (astra-786).
    @Test func selectionAskOffersNoDocumentReadingTools() throws {
        let s = Self.selectionSnapshot()
        let ctx = try #require(OwlChatContext.build(s, scope: .selection, budget: 5_000))
        let question = "What problems are in the Genesis section? How many games are there? Please fix the typos."
        let typed = OwlChatRequest(question: question, context: ctx, snapshot: s, useTools: true, prose: true)
        let rewrite = OwlChatRequest(question: "Rewrite", action: .rewrite, context: ctx, snapshot: s, useTools: true, prose: true)
        let explain = OwlChatRequest(question: "Explain", action: .explain, context: ctx, snapshot: s, useTools: true, prose: true)
        let reading: Set<OwlToolName> = [.getLines, .searchDocument, .getOutline, .documentStats, .checkDocument, .readSection, .describeImage]
        for (name, r) in [("typed", typed), ("rewrite", rewrite), ("explain", explain)] {
            let offered = Set(r.tools)
            let leaked = offered.intersection(reading)
            #expect(leaked.isEmpty, "\(name) offers \(leaked.map(\.rawValue).sorted())")
        }
        #expect(typed.tools.contains(.getSelection))
        #expect(typed.tools.contains(.proposeEdit))
        #expect(rewrite.tools.contains(.getSelection) && rewrite.tools.contains(.proposeEdit))
    }

    /// A visible-text Ask offers no tool that returns text from outside the visible range (astra-857).
    /// Control: the whole-document scope keeps its tools.
    @Test func visibleAskOffersNoDocumentReadingTools() throws {
        let s = Self.snap()
        let ctx = try #require(OwlChatContext.build(s, scope: .visible, budget: 5_000))
        let question = "What problems are in the Genesis section? How many games are there? Please fix the typos."
        let typed = OwlChatRequest(question: question, context: ctx, snapshot: s, useTools: true, prose: true)
        let rewrite = OwlChatRequest(question: "Rewrite", action: .rewrite, context: ctx, snapshot: s, useTools: true, prose: true)
        let explain = OwlChatRequest(question: "Explain", action: .explain, context: ctx, snapshot: s, useTools: true, prose: true)
        let reading = OwlTools.readsOutsideTheSelection.union([.getSelection])
        for (name, r) in [("typed", typed), ("rewrite", rewrite), ("explain", explain)] {
            let leaked = Set(r.tools).intersection(reading)
            #expect(leaked.isEmpty, "\(name) offers \(leaked.map(\.rawValue).sorted())")
        }
        #expect(typed.tools.contains(.proposeEdit))
        #expect(rewrite.tools.contains(.proposeEdit))
        // Even when a selection exists outside the visible range, a visible Ask never offers get_selection.
        let ns = Self.doc as NSString
        let selRange = ns.range(of: "- Genesis game 7")
        let sWithSel = OwlDocumentSnapshot(text: Self.doc, generation: 1, selection: selRange,
                                           visible: NSRange(location: 0, length: 120), fileName: "games.md", language: "markdown")
        let visCtx = try #require(OwlChatContext.build(sWithSel, scope: .visible, budget: 5_000))
        let visReq = OwlChatRequest(question: "What is selected?", context: visCtx, snapshot: sWithSel, useTools: true, prose: true)
        #expect(Set(visReq.tools).isDisjoint(with: reading))

        let w = try #require(OwlChatContext.build(s, scope: .wholeDocument, budget: 50_000))
        let rw = OwlChatRequest(question: "Explain", action: .explain, context: w, snapshot: s, useTools: true, prose: true)
        #expect(rw.tools.contains(.getLines) && rw.tools.contains(.getOutline))
        let rwt = OwlChatRequest(question: "How many games per system?", context: w, snapshot: s, useTools: true, prose: true)
        #expect(rwt.tools.contains(.getLines) && rwt.tools.contains(.getOutline) && rwt.tools.contains(.searchDocument))
    }

    /// The offline checks for a selection Ask list only findings inside the selection.
    @Test func selectionAskChecksHoldNothingFromOutside() throws {
        let ns = Self.doc as NSString
        let outsideAt = ns.range(of: "- Genesis game 7").location
        let insideAt = ns.range(of: "- NES game 4").location
        let outside = GrammarIssue(range: NSRange(location: outsideAt, length: 7), original: "OUTSIDEWORD", description: "outside finding", corrections: [])
        let inside = GrammarIssue(range: NSRange(location: insideAt, length: 5), original: "INSIDEWORD", description: "inside finding", corrections: [])
        let s = Self.selectionSnapshot(grammar: [outside, inside])
        let ctx = try #require(OwlChatContext.build(s, scope: .selection, budget: 5_000))
        let r = OwlChatRequest(question: "What problems does this have?", context: ctx, snapshot: s, useTools: false, prose: true)
        let list = try #require(r.checks(budget: 2_000))
        #expect(list.contains("INSIDEWORD"))
        #expect(!list.contains("OUTSIDEWORD"), "a finding outside the selection was sent")
        #expect(!list.contains("outside finding"))
    }

    /// A visible-scope Ask gets the checks of its own lines, and no digest (main's rule: only a whole-document Ask gets one).
    @Test func visibleAskGetsTheChecksButNoDigest() throws {
        let ns = Self.doc as NSString
        let at = ns.range(of: "- NES game 4").location
        let g = GrammarIssue(range: NSRange(location: at, length: 5), original: "SOMEWORD", description: "a finding", corrections: [])
        let s = OwlDocumentSnapshot(text: Self.doc, generation: 1, visible: NSRange(location: 0, length: 120), fileName: "games.md",
                                    language: "markdown", grammar: [g])
        let ctx = try #require(OwlChatContext.build(s, scope: .visible, budget: 5_000))
        let r = OwlChatRequest(question: "What problems does this have?", context: ctx, snapshot: s, useTools: false, prose: true)
        let list = try #require(r.checks(budget: 2_000))
        #expect(list.contains("SOMEWORD"))
        #expect(r.digest(budget: 2_000) == nil)
        #expect(r.contextAdditions(engineBudget: 5_000).digest == nil)
    }

    /// Makes one propose_edit call for `find`, then records every tool result it is shown.
    final class EditProbe: OwlChatEngine, @unchecked Sendable {
        var title: String { "edit" }; var scoreKey: String { "edit" }; var contextBudget: Int { 5_000 }
        let find: String
        var replace = "- changed"
        var results: [String] = []
        var turns = 0
        init(find: String) { self.find = find }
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

    func selectionEdit(find: String, replace: String = "- changed", snapshot: OwlDocumentSnapshot? = nil) async throws -> (proposals: Int, results: [String]) {
        let s = snapshot ?? Self.selectionSnapshot()
        let ctx = try #require(OwlChatContext.build(s, scope: .selection, budget: 5_000))
        let r = OwlChatRequest(question: "Please fix the typo.", context: ctx, snapshot: s, useTools: true, prose: true)
        let probe = EditProbe(find: find)
        probe.replace = replace
        let o = try await OwlChatRunner.run(r, engine: probe) { _ in }
        return (o.proposals.count, probe.results)
    }

    /// propose_edit in selection scope: text outside the selection is refused, not proposed.
    @Test func selectionEditOutsideTheSelectionIsRefused() async throws {
        let out = try await selectionEdit(find: "- Genesis game 7")
        #expect(out.proposals == 0, "an edit outside the selection was proposed")
    }

    /// Lock-in: no tool result in selection scope quotes text from outside the selection.
    @Test func selectionEditResultsQuoteNothingFromOutside() async throws {
        let outside = try await selectionEdit(find: "- Genesis game 7")
        let missing = try await selectionEdit(find: "- NOPE game 99")
        let all = (outside.results + missing.results).joined(separator: "\n")
        #expect(!all.contains("Genesis"))
        #expect(!all.contains("SNES"))
        #expect(!all.isEmpty)
    }

    /// A parse failure told to the model in selection scope holds line numbers only: no tag name or token from the rest of the file.
    @Test func selectionEditParseFeedbackQuotesNoOutsideText() async throws {
        let xml = "<root>\n<outsideTagName>\n<a>x</a>\n</outsideTagName>\n</root>\n"
        let ns = xml as NSString
        let sel = ns.range(of: "<a>x</a>")
        let s = OwlDocumentSnapshot(text: xml, generation: 1, selection: sel, visible: NSRange(location: 0, length: ns.length),
                                    fileName: "data.xml", language: "xml")
        let out = try await selectionEdit(find: "<a>x</a>", replace: "<a>x", snapshot: s)
        let all = out.results.joined(separator: "\n")
        #expect(all.contains("parse"), "the model is told the change does not parse: \(all)")
        #expect(!all.contains("outsideTagName"), "a tag name from outside the selection was quoted: \(all)")
    }

    /// Control: an edit inside the selection still works.
    @Test func selectionEditInsideTheSelectionStillWorks() async throws {
        let out = try await selectionEdit(find: "- NES game 4\n")
        #expect(out.proposals == 1)
    }

    func selectionProposal(find: String) async throws -> OwlEditProposal {
        let s = Self.selectionSnapshot()
        let ctx = try #require(OwlChatContext.build(s, scope: .selection, budget: 5_000))
        let r = OwlChatRequest(question: "Please fix the typo.", context: ctx, snapshot: s, useTools: true, prose: true)
        let o = try await OwlChatRunner.run(r, engine: EditProbe(find: find)) { _ in }
        return try #require(o.proposals.first)
    }

    /// Apply after the user typed above the selection: the edit lands on the moved text inside the selection.
    @Test func selectionProposalFollowsTypingAboveTheSelection() async throws {
        let p = try await selectionProposal(find: "- NES game 4\n")
        let typed = "A new first line\n" + Self.doc
        let ns = typed as NSString
        guard case .ready(let range) = p.state(text: ns, generation: 2) else { Issue.record("not ready after typing above"); return }
        #expect(ns.substring(with: range) == "- NES game 4\n")
        let sel = ns.range(of: "- NES game 3")
        let selEnd = NSMaxRange(ns.range(of: "- NES game 5"))
        #expect(range.location >= sel.location && NSMaxRange(range) <= selEnd, "the edit landed outside the moved selection")
    }

    /// Apply after the selection's own text changed and the find text now exists only outside it: refused.
    @Test func selectionProposalRefusesWhenFindIsOnlyOutsideNow() async throws {
        let p = try await selectionProposal(find: "- NES game 4\n")
        var typed = Self.doc.replacingOccurrences(of: "- NES game 4\n", with: "- something else\n")
        typed += "- NES game 4\n"
        let state = p.state(text: typed as NSString, generation: 2)
        #expect(state == .stale, "Apply would have landed outside the selection: \(state)")
    }

    static let selectedText = "- NES game 3\n- NES game 4\n- NES game 5"

    /// Where the selection's proposal applies in `text` (generation 2), by the card's state and by the cards' refresh.
    private func applies(_ p: OwlEditProposal, _ text: String) -> (state: NSRange?, refresh: NSRange?) {
        var a: NSRange?, b: NSRange?
        if case .ready(let r) = p.state(text: text as NSString, generation: 2) { a = r }
        let states = OwlEditProposal.refresh([p], text: text as NSString, generation: 2, readOnly: false).states
        if case .ready(let r) = states.first { b = r }
        return (a, b)
    }

    /// Copilot r6-land F3: the user edited inside the selection, and one identical copy of the selected text is
    /// elsewhere (below it). Apply must not edit the copy.
    @Test func editedSelectionWithACopyBelowDoesNotApplyToTheCopy() async throws {
        let p = try await selectionProposal(find: "- NES game 4\n")
        let typed = Self.doc.replacingOccurrences(of: "- NES game 3\n", with: "- NES game three\n") + Self.selectedText + "\n"
        let copy = (typed as NSString).range(of: Self.selectedText)
        #expect(copy.location != NSNotFound)
        let at = applies(p, typed)
        #expect(at.state == nil, "Apply would edit the copy outside the selection at \(String(describing: at.state))")
        #expect(at.refresh == nil, "the card would offer Apply on the copy outside the selection at \(String(describing: at.refresh))")
    }

    /// The same with the copy above the selection.
    @Test func editedSelectionWithACopyAboveDoesNotApplyToTheCopy() async throws {
        let p = try await selectionProposal(find: "- NES game 4\n")
        let edited = Self.doc.replacingOccurrences(of: "- NES game 5\n", with: "- NES game five\n")
        let typed = edited.replacingOccurrences(of: "# Games\n", with: "# Games\n" + Self.selectedText + "\n")
        let at = applies(p, typed)
        #expect(at.state == nil, "Apply would edit the copy above the selection at \(String(describing: at.state))")
        #expect(at.refresh == nil, "the card would offer Apply on the copy above the selection")
    }

    /// HK-47 F3 review: only the selection itself was edited (head and tail both unchanged), and a copy of the old
    /// selected text was already in the head when the proposal was made. The re-find must be positional: the copy is
    /// never taken for the selection.
    /// propose_edit refuses a find that is not unique in the document, so a live Ask cannot make a proposal while the
    /// copy is already there; the proposal is made on the usual document and then confined to the selection of the
    /// document that holds the copy, which is exactly the state `textHits` judges.
    @Test func editedSelectionWithACopyAlreadyInTheHeadIsStale() async throws {
        let head = "# Notes\n" + Self.selectedText + "\n----\n"
        let text = head + Self.selectedText + "\n# End\n"
        let ns = text as NSString
        let sel = NSRange(location: (head as NSString).length, length: (Self.selectedText as NSString).length)
        #expect(ns.substring(with: sel) == Self.selectedText)
        var p = try await selectionProposal(find: "- NES game 4\n")
        p.confine(to: sel, in: ns)
        // Edit inside the selection only: head and tail stay byte-identical.
        let editedSel = Self.selectedText.replacingOccurrences(of: "- NES game 5", with: "- NES game five")
        let edited = head + editedSel + "\n# End\n"
        #expect((edited as NSString).range(of: Self.selectedText).location < (head as NSString).length, "the only copy is in the head")
        let at = applies(p, edited)
        #expect(at.state == nil, "Apply would edit the copy in the head at \(String(describing: at.state))")
        #expect(at.refresh == nil, "the card would offer Apply on the copy in the head at \(String(describing: at.refresh))")
    }

    /// GUARD: typing below the selection leaves it in place; Apply still lands inside it.
    @Test func selectionProposalStillAppliesAfterTypingBelowTheSelection() async throws {
        let p = try await selectionProposal(find: "- NES game 4\n")
        let typed = Self.doc + "- one more line\n"
        let at = applies(p, typed)
        let expected = (Self.doc as NSString).range(of: "- NES game 4\n")
        #expect(at.state == expected)
        #expect(at.refresh == expected)
    }

    /// A selected line that is also elsewhere (a lone `}`, a list repeated further down): typing above or below the
    /// selection leaves no doubt which one it is, so Apply stays (astra-788).
    @Test func aSelectionRepeatedElsewhereStillFollowsTypingAroundIt() async throws {
        let head = "# Notes\n" + Self.selectedText + "\n----\n", tail = "\n# End\n" + Self.selectedText + "\n"
        let text = head + Self.selectedText + tail, h = (head as NSString).length
        var p = try await selectionProposal(find: "- NES game 4\n")
        p.confine(to: NSRange(location: h, length: (Self.selectedText as NSString).length), in: text as NSString)
        let inside = (Self.selectedText as NSString).range(of: "- NES game 4\n")
        #expect(applies(p, text + "typed below\n").state == NSRange(location: h + inside.location, length: inside.length))
        #expect(applies(p, "typed above\n" + text).state == NSRange(location: 12 + h + inside.location, length: inside.length))
        // Both sides edited at once: nothing says which copy it is.
        #expect(applies(p, "typed above\n" + text + "typed below\n").state == nil)
        // The selection itself edited: never one of the copies.
        #expect(applies(p, head + "- NES game 3\n- NES game four\n- NES game 5" + tail).state == nil)
        // Pasted again right after itself, with a line between: it could be either.
        #expect(applies(p, head + Self.selectedText + "\nnew\n" + Self.selectedText + tail).state == nil)
    }

    /// FIX (astra-788): an edit above the selection and a later one below it, with the cards checked in between.
    @Test func aSelectionIsFollowedThroughEditsOnBothSides() async throws {
        let head = "# Notes\n" + Self.selectedText + "\n----\n", tail = "\n# End\n" + Self.selectedText + "\n"
        let text = head + Self.selectedText + tail, h = (head as NSString).length
        var p = try await selectionProposal(find: "- NES game 4\n")
        p.confine(to: NSRange(location: h, length: (Self.selectedText as NSString).length), in: text as NSString)
        let inside = (Self.selectedText as NSString).range(of: "- NES game 4\n")
        func check(_ p: OwlEditProposal, _ now: String, _ g: Int) -> OwlEditProposal {
            OwlCardRecheck(proposals: [p], text: now, generation: g, language: nil, fileName: nil).followed()[0]
        }
        let above = "typed above\n" + text, both = above + "typed below\n", more = "again\n" + both
        p = check(p, above, 2)
        #expect(applies(p, both).state == NSRange(location: 12 + h + inside.location, length: inside.length))
        p = check(p, both, 3)
        let at = applies(p, more)
        #expect(at.state == NSRange(location: 18 + h + inside.location, length: inside.length))
        #expect(at.refresh == at.state)
        // GUARD: the selection itself edited is stale, and following changes nothing, so undoing that brings it back.
        let edited = (more as NSString).replacingCharacters(in: NSRange(location: 18 + h + inside.location, length: 5), with: "- SNES")
        p = check(p, more, 4)
        #expect(applies(p, edited).state == nil)
        #expect(check(p, edited, 5) == p)
        #expect(applies(check(p, edited, 5), more).state == at.state)
    }

    /// The card (Mac and iOS) reads `staleText`: a selection proposal says its own thing, others keep the old wording.
    @Test func staleCardWordingForASelectionProposal() async throws {
        let p = try await selectionProposal(find: "- NES game 4\n")
        #expect(p.staleText == "The selected text changed or now appears more than once; ask again.")
        let plain = OwlEditProposal(range: NSRange(location: 0, length: 1), original: "a", replacement: "b", reason: "",
                                    firstLine: 1, lastLine: 1, generation: 1, anchor: .text)
        #expect(plain.staleText == "Text changed or isn’t unique; ask again.")
        // The state the card shows it for: the selected text repeated.
        let twice = Self.doc + Self.doc
        #expect(p.state(text: twice as NSString, generation: 2) == .stale)
    }

    @Test func gatedRunnerCountsTheToolsItUsed() async throws {
        let s = Self.snap()
        let b20 = (s.numbered(lines: 1, 20) as NSString).length
        let wholeReq = Self.request(scope: .wholeDocument, useTools: true, budget: b20)
        let probe = Probe(call: OwlToolCall(name: "get_lines", arguments: .object(["start": .number(21), "end": .number(40)])))
        let o = try await OwlChatRunner.run(wholeReq, engine: probe) { _ in }
        #expect(probe.offered.first?.contains("get_outline") == true)
        #expect(!probe.user.contains("OUTLINE OF THE WHOLE DOCUMENT"))
        #expect(o.coverageNote == "I can see lines 1–40 of 184.")
        let outlined = try await OwlChatRunner.run(wholeReq, engine: Probe()) { _ in }
        #expect(outlined.coverageNote == "I can see lines 1–20 of 184, plus the outline and counts of the whole file.")
    }

    /// The small model's digest: the outline with counts, and the
    /// section matching the question's words, inside the budget.
    @Test func digestGivesTheOutlineAndTheMatchingSection() {
        let d = Self.trimmedWhole("What is in the Genesis section?").digest(budget: 2_000)!
        #expect(d.hasOutline)
        #expect(d.text.contains("OUTLINE OF THE WHOLE DOCUMENT (184 lines"))
        #expect(d.text.contains("Total in all 184 lines: 180 list items, 0 table rows"))
        #expect(d.text.contains("63| ## SNES [60 list items]"))
        // "genesis" matches line 124's heading: its section is 61 lines, too long, so lines around it.
        #expect(d.lines == IndexSet(integersIn: 119...129))
        #expect(d.text.contains("124| ## Genesis"))
        #expect((d.text as NSString).length <= 2_000)
        // Tight budget: no room, no digest parts that don't fit.
        #expect(Self.trimmedWhole().digest(budget: 100) == nil)
        // A gated model and a quick action get none (tools / their scope).
        #expect(Self.request(useTools: true).digest(budget: 2_000) == nil)
        #expect(Self.request("Explain", action: .explain).digest(budget: 2_000) == nil)
    }

    /// A snapshot with lines `first...last` selected (the whole lines).
    static func selecting(lines first: Int, _ last: Int) -> OwlDocumentSnapshot {
        let ns = doc as NSString
        var start = 0
        for _ in 1..<first { start = NSMaxRange(ns.lineRange(for: NSRange(location: start, length: 0))) }
        var end = start
        for _ in first...last { end = NSMaxRange(ns.lineRange(for: NSRange(location: end, length: 0))) }
        return OwlDocumentSnapshot(text: doc, generation: 1, selection: NSRange(location: start, length: max(0, end - start - 1)),
                                   visible: NSRange(location: 0, length: 40), fileName: "games.md", language: "markdown")
    }
    static func selectionRequest(_ q: String, lines first: Int, _ last: Int, budget: Int = 5_000) -> OwlChatRequest {
        let s = selecting(lines: first, last)
        let ctx = OwlChatContext.build(s, scope: .selection, budget: budget)!
        return OwlChatRequest(question: q, action: nil, context: ctx, snapshot: s, useTools: false, prose: true)
    }

    /// astra-849: a selection Ask on a model without tools sent the whole document's outline and the best
    /// matching lines from outside the selection, while the chip said "Selection (1 line)".
    @Test func selectionAskWithNoToolsSendsNothingFromOutsideTheSelection() async throws {
        let r = Self.selectionRequest("How many games for Genesis?", lines: 10, 10)
        #expect(r.context.label == "Selection (1 line)" && !r.context.truncated)
        #expect(r.digest(budget: 2_000) == nil)
        #expect(r.contextAdditions(engineBudget: 5_000).digest == nil)
        let probe = Probe()
        _ = try await OwlChatRunner.run(r, engine: probe) { _ in }
        #expect(probe.offered == [[]])
        #expect(probe.user.contains("10| - NES game 8"))
        #expect(!probe.user.contains("OUTLINE OF THE WHOLE DOCUMENT"))
        #expect(!probe.user.contains("WHICH MATCH"))
        #expect(!probe.user.contains("124| ## Genesis"))
        #expect(!probe.system.contains("count from the outline"))
    }

    /// Guard: a whole-document Ask trimmed to fit still gets the digest.
    @Test func trimmedWholeDocumentAskStillGetsTheDigest() {
        let s = Self.snap()
        let ctx = OwlChatContext.build(s, scope: .wholeDocument, budget: 600)!
        #expect(ctx.truncated)
        let r = OwlChatRequest(question: "How many games for Genesis?", action: nil, context: ctx, snapshot: s, useTools: false, prose: true)
        let d = r.digest(budget: 2_000)
        #expect(d?.hasOutline == true)
        #expect(d?.text.contains("WHICH MATCH") == true && d?.text.contains("124| ## Genesis") == true)
    }

    /// A selection trimmed to the budget also sends nothing from outside it: the digest sends text, and
    /// a trimmed selection still promises only part of the selection.
    @Test func truncatedSelectionAskWithNoToolsGetsNoDigest() async throws {
        let r = Self.selectionRequest("How many games for Genesis?", lines: 3, 100, budget: 400)
        #expect(r.context.scope == .selection && r.context.truncated)
        #expect(r.digest(budget: 2_000) == nil)
        #expect(r.contextAdditions(engineBudget: 5_000).digest == nil)
        let probe = Probe()
        _ = try await OwlChatRunner.run(r, engine: probe) { _ in }
        #expect(probe.offered == [[]])
        #expect(probe.user.contains("3| - NES game 1"))
        #expect(!probe.user.contains("OUTLINE OF THE WHOLE DOCUMENT"))
        #expect(!probe.user.contains("WHICH MATCH"))
        #expect(!probe.user.contains("124| ## Genesis"))
    }

    /// K2 (g74): a no-tools Ask on the visible text sends nothing from outside the window either.
    @Test func visibleTextAskWithNoToolsSendsNothingFromOutsideTheWindow() async throws {
        let r = Self.request("How many games for Genesis?")
        #expect(r.context.scope == .visible && r.contextIsPartial)
        #expect(r.digest(budget: 2_000) == nil)
        #expect(r.contextAdditions(engineBudget: 5_000).digest == nil)
        let probe = Probe()
        _ = try await OwlChatRunner.run(r, engine: probe) { _ in }
        #expect(probe.offered == [[]])
        #expect(probe.user.contains("1| # Games"))
        #expect(!probe.user.contains("OUTLINE OF THE WHOLE DOCUMENT"))
        #expect(!probe.user.contains("WHICH MATCH"))
        #expect(!probe.user.contains("124| ## Genesis"))
    }

    // MARK: K1 (g74): the offline-check list is bounded to the scope

    static let notes = "# Notes\n\nSee [setup](#setpu) for details.\n\n### Deep\n\nText here.\n\n## Setup\n\nMore text.\n"
    static func notesRequest(scope: OwlChatScope, selectLine7: Bool = true) -> OwlChatRequest {
        let ns = notes as NSString
        func issue(_ w: String, _ d: String) -> GrammarIssue {
            GrammarIssue(range: ns.range(of: w), original: w, description: d, corrections: [])
        }
        let sel = selectLine7 ? ns.range(of: "Text here.") : NSRange(location: 0, length: 0)
        let s = OwlDocumentSnapshot(text: notes, generation: 1, selection: sel, visible: ns.range(of: "Text here."),
                                    fileName: "notes.md", language: "markdown",
                                    grammar: [issue("Text here", "INSIDE-GRAMMAR"), issue("More text", "OUTSIDE-GRAMMAR")])
        let ctx = OwlChatContext.build(s, scope: scope, budget: 5_000)!
        return OwlChatRequest(question: "Any problems here?", action: nil, context: ctx, snapshot: s, useTools: false, prose: true)
    }

    @Test func problemsQuestionOnASelectionCarriesNoFindingFromOutsideIt() async throws {
        let r = Self.notesRequest(scope: .selection)
        #expect(r.context.firstLine == 7 && r.context.lastLine == 7)
        let list = try #require(r.checks(budget: 1_000))
        #expect(list.contains("INSIDE-GRAMMAR"))
        #expect(!list.contains("OUTSIDE-GRAMMAR") && !list.contains("More text"))
        #expect(!list.contains("md.broken-anchor") && !list.contains("md.heading-skip"))
        let probe = Probe()
        _ = try await OwlChatRunner.run(r, engine: probe) { _ in }
        #expect(probe.user.contains("INSIDE-GRAMMAR"))
        #expect(!probe.user.contains("OUTSIDE-GRAMMAR") && !probe.user.contains("More text"))
        #expect(!probe.user.contains("md.broken-anchor"))
    }

    @Test func problemsQuestionOnTheVisibleTextIsBoundedToTheWindowToo() throws {
        let r = Self.notesRequest(scope: .visible)
        let list = try #require(r.checks(budget: 1_000))
        #expect(list.contains("INSIDE-GRAMMAR") && !list.contains("OUTSIDE-GRAMMAR") && !list.contains("md.broken-anchor"))
    }

    /// Guard: the whole document's list is unchanged.
    @Test func problemsQuestionOnTheWholeDocumentKeepsEveryFinding() throws {
        let r = Self.notesRequest(scope: .wholeDocument)
        let list = try #require(r.checks(budget: 1_000))
        #expect(list.contains(OwlChecks.listing(OwlChecks.run(r.snapshot, forModel: true), bytes: 900, details: true)))
        #expect(list.contains("INSIDE-GRAMMAR") && list.contains("OUTSIDE-GRAMMAR"))
        #expect(list.contains("3| md.broken-anchor") && list.contains("5| md.heading-skip"))
    }

    @Test func wholeDocumentAnswerHasNoNote() async throws {
        let probe = Probe()
        let o = try await OwlChatRunner.run(Self.request(scope: .wholeDocument, budget: 50_000), engine: probe) { _ in }
        #expect(o.answer == "Each has 60." && o.coverageNote == nil && o.modelAnswer == o.answer)
        #expect(probe.offered == [[]])
    }

    @Test func promptsDescribeActualCoverage() throws {
        let s = OwlDocumentSnapshot(text: "print('hello')\nprint('world')\n", generation: 1,
                                    visible: NSRange(location: 0, length: 5), language: "python")
        for scope in [OwlChatScope.wholeDocument, .visible] {
            let ctx = try #require(OwlChatContext.build(s, scope: scope, budget: 5_000))
            let partial = scope == .visible
            let req = OwlChatRequest(question: "Check risks", action: .scriptSafety, context: ctx, snapshot: s,
                                     useTools: true, prose: false)
            let messages = OwlPrompts.chatMessages(question: req.prompt, context: ctx, language: "Python", fileName: nil,
                                                   history: [], toolsOn: true, model: "", totalLines: s.countedLines)
            guard case .system(let system)? = messages.first, case .user(let user)? = messages.last else {
                Issue.record("Expected system and user messages"); return
            }
            #expect(system.contains("You usually see only part of the document") == partial)
            #expect(req.prompt.contains("lines 1-1 of 2") == partial)
            #expect(user.contains("You see lines 1-1 of 2") == partial)
            #expect(user.contains(" of 2") == partial)
            #expect(req.forcedVerdict == (partial ? .truncated : nil))
            #expect(!OwlPrompts.envelopeInstructions(OwlTools.specs(req.tools)).contains("You were shown only some lines"))
            if !partial {
                #expect(!user.contains("(trimmed;"))
                #expect(!req.contextIsPartial)
                var scanTruncated = req
                scanTruncated.scanTruncated = true
                #expect(scanTruncated.forcedVerdict == .truncated)
            }
        }
        let trimmed = try #require(OwlChatContext.build(s, scope: .wholeDocument, budget: 15))
        let req = OwlChatRequest(question: "Check risks", action: .scriptSafety, context: trimmed, snapshot: s,
                                 useTools: false, prose: false)
        #expect(req.prompt.contains("lines 1-1 of 2"))
        #expect(req.forcedVerdict == .truncated)
    }

    @Test func documentContextReservesTheActualPromptAndDigest() throws {
        let s = Self.snap()
        let history = [OwlChatEntry(role: .user, text: String(repeating: "h", count: 300))]
        let question = "What is in the Genesis section?"
        let ctx = try #require(OwlChatRequest.documentContext(s, scope: .wholeDocument, engineBudget: 5_000,
                                                              history: history, question: question, action: nil,
                                                              tools: false, server: false, prose: true))
        let req = OwlChatRequest(question: question, context: ctx, snapshot: s, history: history, useTools: false, prose: true)
        let additions = req.contextAdditions(engineBudget: 5_000)
        #expect(ctx.truncated && additions.digest != nil && additions.digestReservation > 0)
        #expect((ctx.numbered as NSString).length <= req.documentBudget(engineBudget: 5_000, server: false))

        let preview = try #require(OwlChatRequest.documentContext(s, scope: .wholeDocument, engineBudget: 5_000,
                                                                  history: history, question: question, action: nil,
                                                                  tools: false, server: false, prose: true, preview: true))
        #expect((preview.numbered as NSString).length >= (ctx.numbered as NSString).length)
        let action = try #require(OwlChatRequest.documentContext(s, scope: .wholeDocument, engineBudget: 5_000,
                                                                 history: history, question: "Check risks",
                                                                 action: .scriptSafety, tools: false, server: false,
                                                                 prose: false, scan: String(repeating: "finding ", count: 100)))
        let actionReq = OwlChatRequest(question: "Check risks", action: .scriptSafety, context: action, snapshot: s,
                                       history: history, useTools: false, prose: false,
                                       scan: String(repeating: "finding ", count: 100))
        #expect((action.numbered as NSString).length <= actionReq.documentBudget(engineBudget: 5_000, server: false))
    }

    @Test func largeScriptDocumentContextFitsTheRemainingBudget() throws {
        let text = (1...263).map { i in
            let prefix = "line-\(i) "
            return prefix + String(repeating: "x", count: (i <= 52 ? 36 : 35) - prefix.count)
        }.joined(separator: "\n")
        #expect((text as NSString).length == 9_519)
        let ns = text as NSString
        let caret = ns.range(of: "line-132 ").location
        let visibleEnd = ns.range(of: "line-53 ").location
        let s = OwlDocumentSnapshot(text: text, generation: 1, selection: NSRange(location: caret, length: 0),
                                    visible: NSRange(location: 0, length: visibleEnd), language: "python")
        let typed = try #require(OwlChatRequest.documentContext(s, scope: .wholeDocument, engineBudget: 5_000,
                                                                history: [], question: "What does this script do?",
                                                                action: nil, tools: false, server: false, prose: false))
        #expect(typed.truncated && typed.numbered.contains("line-132 "))
        let typedReq = OwlChatRequest(question: "What does this script do?", context: typed, snapshot: s,
                                      useTools: false, prose: false)
        #expect((typed.numbered as NSString).length <= typedReq.documentBudget(engineBudget: 5_000, server: false))
        #expect(typedReq.contextIsPartial && typedReq.forcedVerdict == nil)
        #expect(typed.label.hasSuffix("of 263 (trimmed to fit)"))

        let safety = try #require(OwlChatRequest.documentContext(s, scope: .wholeDocument, engineBudget: 5_000,
                                                                 history: [], question: "Check risks",
                                                                 action: .scriptSafety, tools: false, server: false,
                                                                 prose: false))
        #expect(safety.truncated && safety.numbered.contains("line-132 "))
        let safetyReq = OwlChatRequest(question: "Check risks", action: .scriptSafety, context: safety, snapshot: s,
                                       useTools: false, prose: false)
        #expect((safety.numbered as NSString).length <= safetyReq.documentBudget(engineBudget: 5_000, server: false))
        #expect(safetyReq.forcedVerdict == .truncated)
        #expect(safety.lastLine - safety.firstLine + 1 > 0)
    }
}
