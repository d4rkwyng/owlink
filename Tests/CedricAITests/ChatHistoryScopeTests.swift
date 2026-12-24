import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// Ask Cedric history follows the scope: an Ask about a selection or the visible text carries an earlier question and
/// answer only when that turn was about text inside the same part (`OwlChatSubject`). Checked on every message the
/// engine is handed by `OwlChatRunner.run`.
@Suite struct ChatHistoryScopeTests {
    static let text = "alpha HEAD one\nbeta MIDDLE two\ngamma TAIL three\ndelta LAST four\n"
    static let device = OwlChatDestination.device("builtIn")
    static let server = OwlChatDestination.server(URL(string: "http://192.168.1.5:1234/v1")!)

    static func range(from a: String, through b: String) -> NSRange {
        let ns = text as NSString
        let start = ns.range(of: a).location
        return NSRange(location: start, length: NSMaxRange(ns.range(of: b)) - start)
    }

    static func snapshot(selection: NSRange = NSRange(location: 0, length: 0), visible: NSRange? = nil) -> OwlDocumentSnapshot {
        OwlDocumentSnapshot(text: text, generation: 1, selection: selection, visible: visible, fileName: "a.txt", language: "plain")
    }

    static func turn(_ name: String, _ subject: OwlChatSubject?, at destination: String? = device) -> [OwlChatEntry] {
        [OwlChatEntry(role: .user, text: "Q-\(name)", destination: destination, subject: subject),
         OwlChatEntry(role: .owl, text: "A-\(name)", destination: destination, subject: subject)]
    }

    static func string(_ m: OwlChatMessage) -> String {
        switch m {
        case .system(let t), .user(let t), .assistant(let t), .toolResult(_, _, let t): return t
        case .toolCalls(let calls): return calls.map { $0.arguments.jsonString }.joined(separator: "\n")
        }
    }

    /// Runs one Ask the way the panels do, and returns the earlier turns sent with it. Every message of every engine
    /// turn is checked for each name in `absent`.
    static func earlierTurns(_ s: OwlDocumentSnapshot, _ scope: OwlChatScope, _ history: [OwlChatEntry], absent: [String] = [],
                             to destination: String = device) async throws -> [OwlChatMessage] {
        let engine = ChatHistoryDestinationTests.Recording(destination: destination)
        let ctx = try #require(OwlChatRequest.documentContext(s, scope: scope, engineBudget: engine.contextBudget, history: history,
                                                              question: "now", action: nil, tools: false,
                                                              server: engine.usesServer, prose: true))
        let req = OwlChatRequest(question: "now", context: ctx, snapshot: s, history: history, useTools: false, prose: true)
        _ = try await OwlChatRunner.run(req, engine: engine) { _ in }
        let all = engine.sent.flatMap { $0 }.map(string).joined(separator: "\n")
        #expect(!all.isEmpty)
        for name in absent {
            #expect(!all.contains("Q-\(name)") && !all.contains("A-\(name)"), "the turn \(name) was sent")
        }
        return ChatHistoryDestinationTests.earlierTurns(try #require(engine.sent.first))
    }

    // MARK: Turns that stay out

    @Test func aSelectionAskCarriesNoWholeDocumentTurn() async throws {
        let sent = try await Self.earlierTurns(Self.snapshot(selection: Self.range(from: "MIDDLE", through: "MIDDLE")), .selection,
                                               Self.turn("whole", .wholeDocument), absent: ["whole"])
        #expect(sent.isEmpty)
    }

    @Test func aSelectionAskCarriesNoTurnAboutAnotherSelection() async throws {
        let sent = try await Self.earlierTurns(Self.snapshot(selection: Self.range(from: "TAIL", through: "TAIL")), .selection,
                                               Self.turn("other", .part("MIDDLE two")), absent: ["other"])
        #expect(sent.isEmpty)
    }

    @Test func aVisibleTextAskCarriesNoWholeDocumentTurn() async throws {
        let s = Self.snapshot(visible: Self.range(from: "beta", through: "TAIL"))
        let sent = try await Self.earlierTurns(s, .visible, Self.turn("whole", .wholeDocument), absent: ["whole"])
        #expect(sent.isEmpty)
    }

    @Test func aTurnThatDoesNotSayIsNotCarriedByAPartAsk() async throws {
        let selected = Self.snapshot(selection: Self.range(from: "MIDDLE", through: "MIDDLE"))
        #expect(try await Self.earlierTurns(selected, .selection, Self.turn("untagged", nil), absent: ["untagged"]).isEmpty)
        let visible = Self.snapshot(visible: Self.range(from: "beta", through: "TAIL"))
        #expect(try await Self.earlierTurns(visible, .visible, Self.turn("untagged", nil), absent: ["untagged"]).isEmpty)
    }

    /// The selection starts and ends inside a line; a turn about the full lines was about more than the selection.
    @Test func aSelectionInsideItsLinesCarriesNoTurnAboutTheFullLines() async throws {
        let s = Self.snapshot(selection: Self.range(from: "MIDDLE", through: "TAIL"))
        let sent = try await Self.earlierTurns(s, .selection, Self.turn("lines", .part("beta MIDDLE two\ngamma TAIL three")),
                                               absent: ["lines"])
        #expect(sent.isEmpty)
    }

    /// The turns left out don't count toward the last two: an older one about the same selection still goes.
    @Test func turnsLeftOutDoNotUseUpTheLastTwo() async throws {
        let sel = Self.range(from: "MIDDLE", through: "TAIL")
        let s = Self.snapshot(selection: sel)
        let history = Self.turn("same", .part(s.substring(sel))) + Self.turn("whole", .wholeDocument) + Self.turn("other", .part("LAST"))
        let sent = try await Self.earlierTurns(s, .selection, history, absent: ["whole", "other"])
        #expect(sent == [.user("Q-same"), .assistant("A-same")])
    }

    /// FIX (astra-797): what was said about text that has been replaced goes with no request, whatever it is about.
    @Test func aTurnAboutReplacedTextStaysOut() async throws {
        let s = Self.snapshot(selection: Self.range(from: "MIDDLE", through: "MIDDLE"))
        let h = Self.turn("old", .replaced) + Self.turn("new", .wholeDocument)
        #expect(try await Self.earlierTurns(s, .wholeDocument, h, absent: ["old"]) == [.user("Q-new"), .assistant("A-new")])
        #expect(try await Self.earlierTurns(s, .selection, h, absent: ["old", "new"]).isEmpty)
    }

    /// A question and its answer go together: when they disagree, neither goes.
    @Test func aQuestionAndItsAnswerGoOrStayTogether() async throws {
        let s = Self.snapshot(selection: Self.range(from: "MIDDLE", through: "MIDDLE"))
        for (q, a) in [(OwlChatSubject.part("MIDDLE"), OwlChatSubject?.none), (.wholeDocument, .part("MIDDLE"))] {
            let h = [OwlChatEntry(role: .user, text: "Q-mixed", destination: Self.device, subject: q),
                     OwlChatEntry(role: .owl, text: "A-mixed", destination: Self.device, subject: a)]
            #expect(try await Self.earlierTurns(s, .selection, h, absent: ["mixed"]).isEmpty)
        }
    }

    /// The room for the document is measured with the turns that go, so one left out takes none, and no line it
    /// names may be cited.
    @Test func theBudgetAndTheCitableLinesFollowTheSameTurns() throws {
        let long = (1...200).map { "line \($0) of the text" }.joined(separator: "\n")
        let s = OwlDocumentSnapshot(text: long, generation: 1, selection: NSRange(location: 0, length: (long as NSString).length),
                                    fileName: "a.txt", language: "plain")
        let h = [OwlChatEntry(role: .user, text: "See line 199. " + String(repeating: "q", count: 1_100), subject: .wholeDocument),
                 OwlChatEntry(role: .owl, text: "Line 199. " + String(repeating: "a", count: 1_100), subject: .wholeDocument)]
        func context(_ history: [OwlChatEntry], preview: Bool) -> OwlChatContext? {
            OwlChatRequest.documentContext(s, scope: .selection, engineBudget: 5_000, history: history, question: "now", action: nil,
                                           tools: false, server: false, prose: true, preview: preview)
        }
        for preview in [false, true] { #expect(context(h, preview: preview) == context([], preview: preview)) }
        let ctx = try #require(context(h, preview: false))
        #expect(ctx.truncated)
        let req = OwlChatRequest(question: "now", context: ctx, snapshot: s, history: h, useTools: false, prose: true)
        #expect(req.history.isEmpty)
        #expect(OwlPrompts.historyCitations(req.history).isEmpty)
    }

    // MARK: Guards: turns that still go

    @Test func aFollowUpOnTheSameSelectionKeepsItsHistory() async throws {
        let sel = Self.range(from: "MIDDLE", through: "TAIL")
        let s = Self.snapshot(selection: sel)
        let sent = try await Self.earlierTurns(s, .selection, Self.turn("same", OwlChatSubject(s, scope: .selection)))
        #expect(sent == [.user("Q-same"), .assistant("A-same")])
    }

    @Test func aFollowUpOnTheSameVisibleTextKeepsItsHistory() async throws {
        let s = Self.snapshot(visible: Self.range(from: "MIDDLE", through: "TAIL"))
        #expect(OwlChatSubject(s, scope: .visible) == .part("beta MIDDLE two\ngamma TAIL three"))
        let sent = try await Self.earlierTurns(s, .visible, Self.turn("same", OwlChatSubject(s, scope: .visible)))
        #expect(sent == [.user("Q-same"), .assistant("A-same")])
    }

    @Test func aSmallerSelectionInsideThisOneIsKept() async throws {
        let s = Self.snapshot(selection: Self.range(from: "beta", through: "three"))
        let sent = try await Self.earlierTurns(s, .selection, Self.turn("inner", .part("MIDDLE two\ngamma")))
        #expect(sent == [.user("Q-inner"), .assistant("A-inner")])
    }

    @Test func aWholeDocumentAskKeepsTheLastTwoTurnsWhateverTheyWereAbout() async throws {
        let h = Self.turn("1", .wholeDocument) + Self.turn("2", .part("MIDDLE")) + Self.turn("3", nil)
        let sent = try await Self.earlierTurns(Self.snapshot(), .wholeDocument, h)
        #expect(sent == [.user("Q-2"), .assistant("A-2"), .user("Q-3"), .assistant("A-3")])
    }

    @Test func theDestinationStillCountsForTheSameSelection() async throws {
        let s = Self.snapshot(selection: Self.range(from: "MIDDLE", through: "MIDDLE"))
        let sent = try await Self.earlierTurns(s, .selection, Self.turn("device", .part("MIDDLE")) + Self.turn("server", .part("MIDDLE"), at: Self.server),
                                               absent: ["device"], to: Self.server)
        #expect(sent == [.user("Q-server"), .assistant("A-server")])
    }

    /// An inline command clips the selection to the budget; what it is about stays the full selection.
    @Test func anInlineFollowUpOnAClippedSelectionKeepsItsHistory() async throws {
        let sel = Self.range(from: "MIDDLE", through: "LAST")
        let full = Self.snapshot(selection: sel)
        let clipped = Self.snapshot(selection: NSRange(location: sel.location, length: 10))
        let subject = OwlChatSubject(full, scope: .selection)
        let ctx = try #require(OwlChatContext.build(full, scope: .selection, budget: 6_000))
        let engine = ChatHistoryDestinationTests.Recording(destination: Self.device)
        let req = OwlChatRequest(question: "again", action: .explain, context: ctx, snapshot: clipped,
                                 history: Self.turn("whole", .wholeDocument) + Self.turn("same", subject), useTools: false, prose: true,
                                 inlineSelection: clipped.substring(clipped.selection), subject: subject)
        _ = try await OwlChatRunner.run(req, engine: engine) { _ in }
        #expect(ChatHistoryDestinationTests.earlierTurns(try #require(engine.sent.first)) == [.user("Q-same"), .assistant("A-same")])
    }

    // MARK: Marking

    /// The question asked and its answer are marked, across a scan line and over an older mark; earlier turns keep theirs.
    @Test func markingReachesTheTrailingTurnOnly() {
        let h = Self.turn("old", .part("x")) + [OwlChatEntry(role: .user, text: "q", subject: .part("y")),
                                                OwlChatEntry(role: .scan, text: "scan"), OwlChatEntry(role: .owl, text: "")]
        let m = OwlChatDestination.markTrailing(h, about: .wholeDocument)
        #expect(m.map(\.subject) == [.part("x"), .part("x"), .wholeDocument, nil, .wholeDocument])
        #expect(m.map(\.destination) == h.map(\.destination))
        let unanswered = [OwlChatEntry(role: .user, text: "q")]
        #expect(OwlChatDestination.markTrailing(unanswered, about: .wholeDocument) == unanswered)
    }

    /// Characters are compared exactly: text that only looks the same is other text; an empty part is inside nothing else.
    @Test func partsAreComparedExactly() {
        #expect(!OwlChatSubject.part("cafe\u{301} table").admits(.part("caf\u{e9}")))
        #expect(OwlChatSubject.part("caf\u{e9} table").admits(.part("caf\u{e9}")))
        #expect(!OwlChatSubject.part("Text").admits(.part("text")))
        #expect(!OwlChatSubject.part("text").admits(.part("")))
    }
}
