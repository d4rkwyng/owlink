import Foundation
import Testing
@testable import CedricCore

/// Review of propose_edit cards: a replaced buffer, large-document Apply,
/// refresh cost, invisible characters, and a refused Apply's undo.
@Suite struct OwlEditReviewTests {
    static let doc = "# Notes\n\nSeeds cost 40 euros.\nCompost cost 25 euros.\n\nWater every 2 days.\nWater every 3 days.\n"
    func snap(_ text: String = doc, generation: Int = 4) -> OwlDocumentSnapshot {
        OwlDocumentSnapshot(text: text, generation: generation, fileName: "notes.md", language: "markdown")
    }

    @Test func aReplacedBufferDropsProposalsAndMovesTheGeneration() throws {
        let s = snap()
        let lines = try #require(OwlEditProposal.lines(3, 3, with: "Seeds cost 45 euros.", in: s))
        let text = try OwlEditProposal.anchored(find: "Seeds cost 40 euros.", replace: "Seeds cost 45 euros.", in: s).get()
        let ns = Self.doc as NSString
        // Same bytes at the stored offset: without a new generation, Apply would edit them.
        #expect(lines.state(text: ns, generation: s.generation) == .ready(lines.range))
        let next = OwlBufferReplacement.generation(after: s.generation)
        #expect(next == s.generation + 1)
        #expect(lines.state(text: ns, generation: next) == .stale)
        // A find/replace is not generation-keyed, so the cards themselves have to go.
        #expect(text.state(text: ns, generation: next) == .ready(ns.range(of: "Seeds cost 40 euros.")))
        #expect(OwlBufferReplacement.kept([lines, text]).isEmpty)
        #expect(OwlBufferReplacement.kept([]).isEmpty)
    }

    @Test func largeModeAndPausedExtrasAreReadOnly() throws {
        #expect(OwlEditAccess.readOnly(editable: true, following: false, largeDocument: true, extrasPaused: false))
        #expect(OwlEditAccess.readOnly(editable: true, following: false, largeDocument: false, extrasPaused: true))
        #expect(OwlEditAccess.readOnly(editable: false, following: false, largeDocument: false, extrasPaused: false))
        #expect(OwlEditAccess.readOnly(editable: true, following: true, largeDocument: false, extrasPaused: false))
        #expect(!OwlEditAccess.readOnly(editable: true, following: false, largeDocument: false, extrasPaused: false))
        let p = try OwlEditProposal.anchored(find: "Seeds cost 40 euros.", replace: "Seeds cost 45 euros.", in: snap()).get()
        #expect(p.state(text: Self.doc as NSString, generation: 4, readOnly: true) == .readOnly)
    }

    /// Tells which threads it was asked on.
    private final class ThreadSpy: OwlScriptSyntaxChecker, @unchecked Sendable {
        private let lock = NSLock()
        private var main: [Bool] = []
        func syntaxError(in text: String) -> OwlSyntaxError? {
            lock.withLock { main.append(Thread.isMainThread) }
            return text.contains("BROKEN") ? OwlSyntaxError(message: "Unexpected identifier", line: 1) : nil
        }
        var calls: [Bool] { lock.withLock { main } }
    }

    /// After typing in a long file the cards are checked off the main thread, with the verdicts the check on it gives;
    /// asked again meanwhile, once more, on the text of that moment.
    @MainActor @Test func aLongFilesCardsAreCheckedOffTheMainThread() async throws {
        func text(_ n: Int, _ end: String) -> String { String(repeating: "let a = 1;\n", count: n) + "let limit = 10;\n" + end }
        func recheck(_ t: String, _ generation: Int) throws -> OwlCardRecheck {
            let s = OwlDocumentSnapshot(text: text(8_000, ""), generation: 1, fileName: "a.js", language: "javascript")
            let good = try OwlEditProposal.anchored(find: "limit = 10", replace: "limit = 20", in: s).get()
            let bad = try OwlEditProposal.anchored(find: "limit = 10", replace: "limit = BROKEN", in: s).get()
            return OwlCardRecheck(proposals: [good, bad], text: t, generation: generation, language: "javascript", fileName: "a.js")
        }
        let checker = OwlCardChecker()
        var got: [(Int, [OwlEditProposal.ApplyState])] = []

        // Short: at once.
        let short = ThreadSpy(), small = try recheck(text(10, ""), 2)
        checker.check(script: short) { small } deliver: { job, states, _ in got.append((job.generation, states)) }
        #expect(got.count == 1 && !short.calls.isEmpty && short.calls.allSatisfy { $0 })

        let long = ThreadSpy(), first = try recheck(text(8_000, ""), 3), last = try recheck(text(8_000, "limit = 10;\n"), 5)
        #expect((first.text as NSString).length > OwlCardChecker.inlineLimit)
        checker.check(script: long) { first } deliver: { job, states, _ in got.append((job.generation, states)) }
        #expect(got.count == 1, "the main thread goes on")
        var skipped = 0
        checker.check(script: long) { skipped += 1; return first } deliver: { job, states, _ in got.append((job.generation, states)) }
        checker.check(script: long) { last } deliver: { job, states, _ in got.append((job.generation, states)) }
        let end = Date().addingTimeInterval(20)
        while got.count < 3, Date() < end { try await Task.sleep(for: .milliseconds(5)) }
        try #require(got.count == 3)
        #expect(got.map(\.0) == [2, 3, 5] && skipped == 0, "only the latest of those asked for meanwhile")
        #expect(!long.calls.isEmpty && long.calls.allSatisfy { !$0 })
        #expect(got[1].1 == first.states(script: long))
        if case .ready = got[1].1[0] {} else { Issue.record("\(got[1].1[0])") }
        if case .ready = got[1].1[1] { Issue.record("a broken edit is not ready") }
        #expect(got[2].1 == [.stale, .stale], "its text is there twice now")
    }

    @Test func cardsAreSearchedOncePerFindAndOnlyWhileThePanelIsVisible() throws {
        #expect(OwlCardRefresh.debounce == 0.15)
        #expect(!OwlCardRefresh.shouldRefresh(panelVisible: false, largeDocument: false, extrasPaused: false, hasCards: true))
        #expect(!OwlCardRefresh.shouldRefresh(panelVisible: true, largeDocument: true, extrasPaused: false, hasCards: true))
        #expect(!OwlCardRefresh.shouldRefresh(panelVisible: true, largeDocument: false, extrasPaused: true, hasCards: true))
        #expect(!OwlCardRefresh.shouldRefresh(panelVisible: true, largeDocument: false, extrasPaused: false, hasCards: false))
        #expect(OwlCardRefresh.shouldRefresh(panelVisible: true, largeDocument: false, extrasPaused: false, hasCards: true))

        let s = snap()
        let ns = Self.doc as NSString
        let seeds = try OwlEditProposal.anchored(find: "Seeds cost 40 euros.", replace: "Seeds cost 45 euros.", in: s).get()
        let seedsAgain = try OwlEditProposal.anchored(find: "Seeds cost 40 euros.", replace: "Seeds cost 41 euros.", in: s).get()
        let compost = try OwlEditProposal.anchored(find: "Compost cost 25 euros.", replace: "Compost cost 30 euros.", in: s).get()
        let once = OwlEditProposal.refresh([seeds, seedsAgain, compost], text: ns, generation: 9, readOnly: false)
        #expect(once.searches == 2)
        #expect(once.states.count == 3 && once.states.allSatisfy { if case .ready = $0 { return true }; return false })

        let lines = try #require(OwlEditProposal.lines(3, 3, with: "Seeds cost 45 euros.", in: s))
        let byLine = OwlEditProposal.refresh([lines], text: ns, generation: s.generation, readOnly: false)
        #expect(byLine.searches == 0 && byLine.states == [.ready(lines.range)])

        let many = String(repeating: "a", count: 5_000) as NSString
        let hit = OwlEditProposal(range: NSRange(location: 0, length: 1), original: "a", replacement: "b",
                                  reason: "", firstLine: 1, lastLine: 1, generation: 1, anchor: .text)
        let bounded = OwlEditProposal.refresh([hit, hit], text: many, generation: 1, readOnly: false)
        #expect(bounded.searches == 1 && bounded.states == [.stale, .stale])
        #expect(OwlEditProposal.occurrences(of: "a", in: many, limit: 2).count == 2)

        let blocked = OwlEditProposal.refresh([seeds, compost], text: ns, generation: 4, readOnly: true)
        #expect(blocked.searches == 0 && blocked.states == [.readOnly, .readOnly])
    }

    @Test func invisibleCharactersAreShownAndNamed() {
        #expect(OwlTools.maxFindLength == 2_000 && OwlTools.maxReplaceLength == 2_000)
        #expect(!OwlEditInvisibles.contains("a\tb\nc"))
        #expect(OwlEditInvisibles.render("a\tb").text == "a\tb")
        #expect(OwlEditInvisibles.render("a\tb").invisibleRanges.isEmpty)
        let rendered = OwlEditInvisibles.render("a\u{200B}\u{0000}b")
        #expect(rendered.text == "a⟨U+200B⟩⟨U+0000⟩b")
        #expect(rendered.containsInvisible && rendered.invisibleRanges.count == 2)
        let token = "⟨U+200B⟩" as NSString
        #expect(rendered.invisibleRanges[0] == NSRange(location: 1, length: token.length))
        #expect(OwlEditInvisibles.spoken("a\u{200B}") == "a zero width space (U+200B)")
        #expect(OwlEditInvisibles.warning == "Contains invisible characters")
        let long = String(repeating: "b", count: 500)
        let p = OwlEditProposal(range: NSRange(location: 0, length: 2), original: "a\u{200B}", replacement: long,
                                reason: "", firstLine: 1, lastLine: 1, generation: 1, anchor: .text)
        #expect(p.spokenDiff == "Replace “a zero width space (U+200B)” with “\(long)”.")
        #expect(!p.spokenDiff.contains("…"))
        let gone = OwlEditProposal(range: NSRange(location: 0, length: 2), original: "\u{FEFF}x", replacement: "",
                                   reason: "", firstLine: 1, lastLine: 1, generation: 1, anchor: .text)
        #expect(gone.spokenDiff.contains("byte order mark (U+FEFF)"))
        #expect(gone.spokenDiff.hasPrefix("Delete"))
    }

    @Test func applyWaitsUntilTheFullReplacementHasBeenShown() {
        #expect(!OwlEditReview.needsShowAll(rows: ["old", "new"], charsPerRow: 40))
        #expect(OwlEditReview.needsShowAll(rows: [String(repeating: "a", count: 2_000)], charsPerRow: 40))
        #expect(OwlEditReview.needsShowAll(rows: (0..<7).map { "line \($0)" }, charsPerRow: 80))
        #expect(!OwlEditReview.needsShowAll(rows: (0..<6).map { "line \($0)" }, charsPerRow: 80))
        let zw = String(repeating: "\u{200B}", count: 40)
        #expect(OwlEditReview.needsShowAll(rows: [zw], charsPerRow: 40))
        #expect(!OwlEditReview.applyEnabled(ready: true, needsShowAll: true, hasShownAll: false))
        #expect(OwlEditReview.applyEnabled(ready: true, needsShowAll: true, hasShownAll: true))
        #expect(OwlEditReview.applyEnabled(ready: true, needsShowAll: false, hasShownAll: false))
        #expect(!OwlEditReview.applyEnabled(ready: false, needsShowAll: false, hasShownAll: true))
        #expect(!OwlEditReview.applyEnabled(ready: false, needsShowAll: true, hasShownAll: true))
    }

    @Test func theLineTitleFollowsTheUniqueMatch() {
        let text = "one\ntwo\nSeeds cost 40 euros.\n" as NSString
        let index = LineIndex(text)
        let at = text.range(of: "Seeds cost 40 euros.")
        #expect(OwlEditProposal.lineSpan(at, in: index) == (first: 3, last: 3))
        let shifted = "\n" + (text as String) as NSString
        let moved = shifted.range(of: "Seeds cost 40 euros.")
        #expect(OwlEditProposal.lineSpan(moved, lines: LineIndex(shifted), length: shifted.length) == (first: 4, last: 4))
        // The newline belongs to the line it ends, not the one it starts.
        #expect(OwlEditProposal.lineSpan(NSRange(location: 0, length: 4), lines: index, length: text.length) == (first: 1, last: 1))
        #expect(OwlEditProposal.lineSpan(NSRange(location: 0, length: 8), lines: index, length: text.length) == (first: 1, last: 2))
    }

    @Test func aRefusedApplyOpensNoUndoGroup() {
        let refused = OwlApplyUndo.plan(changeAccepted: false, tracksBookmarks: true)
        #expect(!refused.openGroup && !refused.registerBookmarkBefore && !refused.replaceText)
        #expect(!refused.registerBookmarkAfter && !refused.closeAndNameGroup)
        let plain = OwlApplyUndo.plan(changeAccepted: true, tracksBookmarks: false)
        #expect(plain.openGroup && plain.replaceText && plain.closeAndNameGroup)
        #expect(!plain.registerBookmarkBefore && !plain.registerBookmarkAfter)
        let marked = OwlApplyUndo.plan(changeAccepted: true, tracksBookmarks: true)
        #expect(marked.openGroup && marked.registerBookmarkBefore && marked.replaceText)
        #expect(marked.registerBookmarkAfter && marked.closeAndNameGroup)
    }

    /// An Ask that started before a buffer replacement shows no proposals when its answer arrives (astra-796).
    @Test func proposalsOfAnAskStartedBeforeAReplacementDoNotSurvive() {
        #expect(OwlBufferReplacement.proposalsSurvive(startGeneration: 5, currentGeneration: 5), "no replacement: kept")
        let after = OwlBufferReplacement.generation(after: 5)
        #expect(!OwlBufferReplacement.proposalsSurvive(startGeneration: 5, currentGeneration: after), "one replacement: dropped")
        #expect(!OwlBufferReplacement.proposalsSurvive(startGeneration: 5, currentGeneration: 9), "several: dropped")
    }

    @Test func droppedProposalsNoteIsUSEnglish() {
        #expect(OwlBufferReplacement.droppedNote == "The text was replaced while Cedric was answering; ask again.")
    }
}
