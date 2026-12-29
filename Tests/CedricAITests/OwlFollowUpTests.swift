import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// cedric-use-02: a follow-up question carries the lines the last answer was about, and one about the answer itself
/// ("Translate your last answer") is not taken for a question about the document.
@Suite struct OwlFollowUpTests {
    static let doc: String = {
        var rows = (1...300).map { "Clause \($0) is reviewed once a year." }
        rows[199] = "Staff must give 30 days' notice of resignation."
        rows[200] = "Managers must give 60 days' notice of resignation."
        return rows.joined(separator: "\n") + "\n"
    }()

    static func request(_ question: String, answer: String?, scope: OwlChatScope = .wholeDocument, doc: String = OwlFollowUpTests.doc,
                        action: OwlQuickAction? = nil, tools: Bool = true) -> OwlChatRequest {
        let s = OwlDocumentSnapshot(text: doc, generation: 1, visible: NSRange(location: 0, length: 300), fileName: "staff.md", language: "markdown")
        var history: [OwlChatEntry] = []
        if let answer {
            let about = OwlChatSubject(s, scope: scope)
            history = [OwlChatEntry(role: .user, text: "How much notice must staff give?", subject: about), OwlChatEntry(role: .owl, text: answer, subject: about)]
        }
        let ctx = OwlChatContext.build(s, scope: scope, budget: 1_000)!
        return OwlChatRequest(question: question, action: action, context: ctx, snapshot: s, history: history, useTools: tools, prose: true)
    }

    static let cited = "Staff must give 30 days' notice (line 200)."

    @Test(arguments: [true, false]) func theLinesTheLastAnswerCitesGoWithTheNextQuestion(tools: Bool) throws {
        let f = try #require(Self.request("And for managers?", answer: Self.cited, tools: tools).followUp(engineBudget: 6_000))
        #expect(f.lines == IndexSet(integersIn: 198...202))
        #expect(f.text.contains("201| Managers must give 60 days' notice"))
        #expect((f.text as NSString).length < 1_100)
    }

    @Test func anAnswerWithoutALineNumberIsFoundByItsWords() throws {
        let f = try #require(Self.request("Which line is that on?", answer: "Staff must give 30 days' notice of resignation.").followUp(engineBudget: 6_000))
        #expect(f.lines.contains(200))
        // Said by many lines, or by none: no guess.
        #expect(Self.request("Which line is that on?", answer: "The clause is reviewed once a year.").followUp(engineBudget: 6_000) == nil)
        #expect(Self.request("Which line is that on?", answer: "Copper tape keeps the slugs away.").followUp(engineBudget: 6_000) == nil)
    }

    @Test func nothingIsAddedWhereItIsNotNeededOrNotPromised() {
        #expect(Self.request("And for managers?", answer: nil).followUp(engineBudget: 6_000) == nil, "no earlier answer")
        #expect(Self.request("And then?", answer: "It is reviewed yearly (line 2).").followUp(engineBudget: 6_000) == nil, "a line sent anyway")
        #expect(Self.request("And then?", answer: "I can see lines 100–200 of 300. It is reviewed.").followUp(engineBudget: 6_000) == nil, "not a place")
        #expect(Self.request("And for managers?", answer: Self.cited, scope: .visible).followUp(engineBudget: 6_000) == nil, "outside the visible text")
        #expect(Self.request("", answer: Self.cited, action: .summarise).followUp(engineBudget: 6_000) == nil)
        #expect(Self.request("And for managers?", answer: "It isn't there (line 999).").followUp(engineBudget: 6_000) == nil)
    }

    /// A very long line can't push the document out of the request.
    @Test func aLongLineIsLeftOut() {
        let long = Self.doc.replacingOccurrences(of: "Managers must", with: String(repeating: "x", count: 5_000) + " Managers must")
        let f = Self.request("And for managers?", answer: Self.cited, doc: long).followUp(engineBudget: 6_000)
        #expect(f?.lines == IndexSet([198, 199, 200, 202]))
    }

    /// Room is kept for the lines, and the answer may cite them.
    @Test func theRequestStaysInItsBudget() async throws {
        let r = Self.request("And for managers?", answer: Self.cited)
        let without = Self.request("And for managers?", answer: "Yes.")
        let f = try #require(r.followUp(engineBudget: 6_000))
        #expect(r.documentBudget(engineBudget: 6_000, server: false) <= without.documentBudget(engineBudget: 6_000, server: false) - (f.text as NSString).length)

        let engine = Recorder("Managers must give 60 days' notice (line 201).")
        let o = try await OwlChatRunner.run(r, engine: engine) { _ in }
        #expect(o.answer.contains("(line 201)") && !o.answer.contains(OwlCitations.flag), "\(o.answer)")
        #expect(Self.sent(engine).contains("201| Managers must give"))
    }

    @Test(arguments: ["Translate your last answer into French.", "Can you make your answer shorter?", "Rephrase what you just said."])
    func aQuestionAboutTheAnswerWorksFromTheAnswer(question: String) async throws {
        let engine = Recorder("Le document ne mentionne pas cela.")
        let r = Self.request(question, answer: Self.cited)
        #expect(r.reworksLastAnswer)
        let o = try await OwlChatRunner.run(r, engine: engine) { _ in }
        #expect(Self.sent(engine).contains(Self.cited) && !Self.sent(engine).contains("Clause 1 is reviewed"))
        #expect(o.coverageNote == nil && !o.absenceRetried)
    }

    @Test func aQuestionAboutTheDocumentIsNotTakenForOne() {
        for q in ["Translate this document into French.", "Is your answer right?", "Which answer is shorter, A or B?", "Shorten line 12."] {
            #expect(!Self.request(q, answer: Self.cited).reworksLastAnswer, "\(q)")
        }
        #expect(!Self.request("Translate your last answer.", answer: nil).reworksLastAnswer)
    }

    /// An answer from another server isn't sent, so the document goes as usual.
    @Test func anAnswerThatMayNotBeSentIsNotWorkedFrom() {
        let r = Self.request("Translate your last answer.", answer: Self.cited)
        let elsewhere = r.history.map { OwlChatEntry(role: $0.role, text: $0.text, destination: "http://a.local:1") }
        let m = OwlPrompts.chatMessages(question: r.question, context: r.context, language: "Markdown", fileName: nil, history: elsewhere,
                                        destination: "http://b.local:1", toolsOn: true, model: "m", totalLines: 300, reworksAnswer: true)
        guard case .user(let last)? = m.last else { Issue.record("no question"); return }
        #expect(last.contains("Clause 1 is reviewed") && !last.contains(Self.cited))
    }

    /// cedric-use-14: a model without tools can't look up a line the question names, and said it couldn't see it. A
    /// small one with tools took the last line it saw for the document's last.
    @Test(arguments: [true, false]) func theLinesAQuestionNamesAreSent(tools: Bool) async throws {
        func named(_ q: String, scope: OwlChatScope = .wholeDocument) -> OwlChatRequest.FollowUp? {
            Self.request(q, answer: nil, scope: scope, tools: tools).namedLines(engineBudget: 6_000)
        }
        #expect(named("What does line 201 say?")?.lines == IndexSet(integersIn: 199...203))
        #expect(named("Compare lines 200 to 201.")?.lines == IndexSet(integersIn: 200...201))
        #expect(named("What is on the last line?")?.lines == IndexSet(integer: 300))
        #expect(named("Show the last 3 lines.")?.lines == IndexSet(integersIn: 298...300))
        #expect(named("What does line 2 say?") == nil, "sent anyway")
        #expect(named("What is this about?") == nil)
        #expect(named("What does line 201 say?", scope: .visible) == nil, "outside the visible text")

        let none = try #require(named("What does line 9999 say?"))
        #expect(none.lines.isEmpty && none.text.contains("the document has 300 lines"))
        // A range far longer than the room, or than any document.
        for q in ["Summarize lines 100 to 299.", "Summarize lines 100 to 9223372036854775807."] {
            let long = try #require(named(q))
            #expect(long.lines.contains(100) && (long.text as NSString).length < 1_800, "\(q)")
        }

        let engine = Recorder("Managers must give 60 days' notice (line 201).")
        let o = try await OwlChatRunner.run(Self.request("What does line 201 say?", answer: Self.cited, tools: tools), engine: engine) { _ in }
        #expect(Self.sent(engine).contains("201| Managers must give") && !o.answer.contains(OwlCitations.flag))
    }

    @Test func theLastHeadingsGoWithAQuestionAboutTheLastSection() throws {
        var lines = (1...300).map { "Clause \($0) is reviewed every year." }
        for (n, h) in [(1, "# Handbook"), (150, "## Leave"), (240, "## Records"), (280, "## Amendments"), (290, "### Dates")] { lines[n - 1] = h }
        let doc = lines.joined(separator: "\n")
        for q in ["What is the last section called?", "Summarize the final chapter.", "What is the last heading?"] {
            let f = try #require(Self.request(q, answer: nil, doc: doc).namedLines(engineBudget: 6_000), "\(q)")
            #expect(f.lines == [240, 280, 290] && f.text.contains("280| ## Amendments"), "\(q)")
        }
        #expect(Self.request("What is the last section called?", answer: nil).namedLines(engineBudget: 6_000) == nil, "no headings")
    }

    private final class Recorder: OwlChatEngine, @unchecked Sendable {
        let answer: String
        private let lock = NSLock()
        private var asked: [[OwlChatMessage]] = []
        var requests: [[OwlChatMessage]] { lock.withLock { asked } }
        init(_ answer: String) { self.answer = answer }
        var title: String { "Recorder" }
        var scoreKey: String { "recorder" }
        var contextBudget: Int { 6_000 }
        func turn(_ messages: [OwlChatMessage], tools: [OwlToolSpec], toolbox: OwlToolbox?, maxTokens: Int,
                  onText: @escaping @Sendable (String) -> Void) async throws -> OwlTurn {
            lock.withLock { asked.append(messages) }
            onText(answer)
            return .answer(answer)
        }
    }

    private static func sent(_ engine: Recorder) -> String {
        guard case .user(let t)? = engine.requests.first?.last else { return "" }
        return t
    }
}

/// cedric-use-06: a question that asks for a count goes with the count.
@Suite struct OwlTableFiguresRequestTests {
    static let csv = "region,units\n" + (0..<400).map { "\($0 % 4 == 0 ? "North" : "West"),\($0)" }.joined(separator: "\n") + "\n"

    static func request(_ q: String, scope: OwlChatScope = .wholeDocument, tools: Bool = false) -> OwlChatRequest {
        let snap = OwlDocumentSnapshot(text: csv, generation: 1, selection: NSRange(location: 0, length: 60), fileName: "s.csv", language: "csv")
        let ctx = OwlChatRequest.documentContext(snap, scope: scope, engineBudget: 6_000, history: [], question: q, action: nil, tools: tools, server: false, prose: false)!
        return OwlChatRequest(question: q, context: ctx, snapshot: snap, history: [], useTools: tools, prose: false)
    }

    @Test(arguments: [true, false]) func theCountGoesWithTheQuestion(tools: Bool) throws {
        let text = try #require(Self.request("How many rows are for North?", tools: tools).contextAdditions(engineBudget: 6_000).followUp?.text)
        #expect(text.contains("Rows where region is North: 100 rows") && text.contains("COUNTED BY OWLINK"))
    }

    /// The table is more than was selected, and other questions need none.
    @Test func onlyForTheWholeDocument() {
        #expect(Self.request("How many rows are for North?", scope: .selection).contextAdditions(engineBudget: 6_000).followUp == nil)
        #expect(Self.request("What is this file about?").contextAdditions(engineBudget: 6_000).followUp == nil)
    }
}

/// A question about a log's errors goes with what the whole log holds.
@Suite struct OwlLogFiguresRequestTests {
    static func request(_ q: String, scope: OwlChatScope = .wholeDocument, tools: Bool) throws -> OwlChatRequest {
        let log = (1...900).map { "2026-03-01 04:10:12 \($0 == 700 ? "ERROR disk full" : "INFO job \($0) done")" }.joined(separator: "\n") + "\n"
        let snap = OwlDocumentSnapshot(text: log, generation: 1, selection: NSRange(location: 0, length: 90), fileName: "a.log", language: "log")
        let ctx = try #require(OwlChatRequest.documentContext(snap, scope: scope, engineBudget: 6_000, history: [], question: q, action: nil, tools: tools, server: false, prose: false))
        return OwlChatRequest(question: q, context: ctx, snapshot: snap, history: [], useTools: tools, prose: false)
    }

    @Test(arguments: [true, false]) func theErrorsGoWithTheQuestion(tools: Bool) throws {
        let extra = try #require(Self.request("Did anything fail?", tools: tools).contextAdditions(engineBudget: 6_000).followUp)
        #expect(extra.text.contains("ERROR: 1") && extra.text.contains("700| 2026-03-01 04:10:12 ERROR disk full") && extra.lines == IndexSet(integer: 700))
        // A line the question names comes first.
        let named = try #require(Self.request("What does the error on line 650 mean?", tools: tools).contextAdditions(engineBudget: 6_000).followUp)
        #expect(named.text.contains("650| ") && !named.text.contains("COUNTED"))
        #expect(try Self.request("Did anything fail?", scope: .selection, tools: tools).contextAdditions(engineBudget: 6_000).followUp == nil)
    }
}
