import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// eval-02: "no problems" on a text that has some.
struct OwlProblemsSecondLookTests {
    private final class Script: OwlChatEngine, @unchecked Sendable {
        private let lock = NSLock()
        private var answers: [String]
        private var sent: [[OwlChatMessage]] = []
        var turns: [[OwlChatMessage]] { lock.withLock { sent } }
        init(_ answers: String...) { self.answers = answers }
        var title: String { "script" }
        var scoreKey: String { "script" }
        var contextBudget: Int { 8_000 }
        func turn(_ m: [OwlChatMessage], tools: [OwlToolSpec], toolbox: OwlToolbox?, maxTokens: Int,
                  onText: @escaping @Sendable (String) -> Void) async throws -> OwlTurn {
            let a = lock.withLock { sent.append(m); return answers.isEmpty ? "" : answers.removeFirst() }
            onText(a)
            return .answer(a)
        }
    }

    static let prose = "# Notes\n\nThe team meet every Monday.\n\nThey confirms the plan by email.\n"
    static let issue = #"{"issues":[{"find":"They confirms","replacement":"They confirm","why":"The verb must agree."}]}"#

    static func request(_ q: String = "", _ text: String = prose, action: OwlQuickAction? = .findProblems, language: String = "markdown",
                        prose: Bool = true, scope: OwlChatScope = .wholeDocument, visible: NSRange? = nil) -> OwlChatRequest {
        let s = OwlDocumentSnapshot(text: text, generation: 1, visible: visible ?? NSRange(location: 0, length: (text as NSString).length),
                                    fileName: "a", language: language)
        return OwlChatRequest(question: q, action: action, context: OwlChatContext.build(s, scope: scope, budget: 6_000)!, snapshot: s,
                              history: [], useTools: false, prose: prose)
    }

    @Test(arguments: ["None found.", "No real problems found in the text. The sentences are clear, and free of contradictions.",
                      "No problems were found in the document according to the offline checks.", "There is nothing wrong with the document.",
                      "The document has no errors or issues.", "The text does not contain any mistakes.", "I don't see any real problems."])
    func saysThereAreNone(_ a: String) { #expect(OwlProblemsSecondLook.claimsNone(a)) }

    @Test(arguments: ["- Line 5: \"confirms\" should be \"confirm\". No other problems.", "Line 5 has a doubled word. There are no other issues.",
                      "The second sentence contradicts the first. Tell me if you have any issues.", "There are no other problems.", "1. The date is wrong.\nNo other errors.", "The second sentence contradicts the first."])
    func namesOne(_ a: String) { #expect(!OwlProblemsSecondLook.claimsNone(a)) }

    @Test func theGrammarPassFindsWhatTheFirstAnswerDenied() async throws {
        let engine = Script("No real problems found in the text.", Self.issue)
        let o = try await OwlChatRunner.run(Self.request(), engine: engine) { _ in }
        #expect(engine.turns.count == 4, "grammar, tone, wording")
        #expect(o.answer.contains("Line 5: “They confirms” should be “They confirm”. The verb must agree.") && !o.answer.contains("No real problems"))
        #expect(!o.answer.contains(OwlCitations.flag) && !o.answer.localizedCaseInsensitiveContains("not found in the document"))
    }

    @Test func theOfflineChecksAreListedWhateverTheModelSays() async throws {
        let text = "# Notes\n\nSee [the plan](#nowhere) for more.\n"
        let engine = Script("No problems found in the document.", #"{"issues":[]}"#)
        let o = try await OwlChatRunner.run(Self.request("Is anything wrong with this document?", text, action: nil), engine: engine) { _ in }
        #expect(o.answer.contains("- Line 3: ") && o.answer.contains("nowhere"), "\(o.answer)")
    }

    @Test func toneAndWordingAreAskedAboutOnTheirOwn() async throws {
        let text = "Hello,\n\nSend it today or we will take our business elsewhere.\n"
        let engine = Script("None found.", #"{"issues":[]}"#,
                            #"{"issues":[{"find":"Send it today or we will","kind":"threat","why":"It threatens."},{"find":"never in the text","kind":"insult","why":"x"}]}"#,
                            "I found nothing.")
        let o = try await OwlChatRunner.run(Self.request("", text), engine: engine) { _ in }
        #expect(o.answer.contains("- Line 3: “Send it today or we will”: It threatens.") && !o.answer.contains("never in"), "\(o.answer)")
    }

    @Test func onlyAGeneralQuestionGetsIt() {
        for q in ["Is anything wrong with this document?", "Are there any problems in this file?", "What's wrong with my text?", "Find mistakes."] {
            #expect(OwlProblemsSecondLook.asksInGeneral(q), "\(q)")
        }
        for q in ["Are there any broken links?", "What's wrong with the date on line 5?", "Any typos?", "What is this about?"] {
            #expect(!OwlProblemsSecondLook.asksInGeneral(q), "\(q)")
        }
    }

    @Test func aCleanTextKeepsItsAnswer() async throws {
        let engine = Script("No real problems found in the text.", #"{"issues":[]}"#)
        let o = try await OwlChatRunner.run(Self.request("", "# Notes\n\nThe team meets every Monday.\n"), engine: engine) { _ in }
        #expect(o.answer == "No real problems found in the text.")
    }

    @Test func onlyOneTurnWhenItFoundSomethingOrWasAskedSomethingElse() async throws {
        let found = Script("- Line 5: the verb doesn't agree.", Self.issue)
        _ = try await OwlChatRunner.run(Self.request(), engine: found) { _ in }
        #expect(found.turns.count == 1)
        let other = Script("There are no problems with Mondays in it.", Self.issue)
        _ = try await OwlChatRunner.run(Self.request("Who meets on Monday?", action: nil), engine: other) { _ in }
        #expect(other.turns.count == 1)
    }

    /// A long file is read in parts: a part that finds nothing gets the same second look, and what it finds is in the answer.
    @Test func partsOfALongFileToo() async throws {
        let filler = String(repeating: "The team meets every Monday and writes down what it decided.\n\n", count: 260)
        let req = Self.request("", "# Notes\n\n" + filler + "They confirms the plan by email.\n")
        let engine = Parts()
        let plan = try #require(OwlChunkedReviewRunner.plan(req, engine: engine))
        let r = await OwlChunkedReviewRunner.run(req, plan: plan, engine: engine, describeError: { "\($0)" }, progress: { _, _ in })
        #expect(plan.parts.count > 1 && r.published(cancelled: false).outcome.answer.contains("“They confirms” should be “They confirm”."))
    }

    private final class Parts: OwlChatEngine, @unchecked Sendable {
        var title: String { "parts" }
        var scoreKey: String { "parts" }
        var contextBudget: Int { 8_000 }
        func turn(_ m: [OwlChatMessage], tools: [OwlToolSpec], toolbox: OwlToolbox?, maxTokens: Int,
                  onText: @escaping @Sendable (String) -> Void) async throws -> OwlTurn {
            let all = m.map { "\($0)" }.joined()
            guard all.contains("find grammar mistakes") else { return .answer("No real problems found in the text.") }
            return .answer(all.contains("They confirms") ? OwlProblemsSecondLookTests.issue : #"{"issues":[]}"#)
        }
    }

    @Test func codeGetsALookAtItsComments() async throws {
        let code = "/// The age in days.\nfunc age() -> Int { years }\n"
        let engine = Script("No real bugs or likely mistakes found in the code as written.",
                            #"{"issues":[{"find":"The age in days.","why":"It returns years."}]}"#)
        let o = try await OwlChatRunner.run(Self.request("", code, language: "swift", prose: false), engine: engine) { _ in }
        #expect(engine.turns.count == 2 && o.answer.contains("- Line 1: “The age in days.”: It returns years."), "\(o.answer)")
    }

    /// Asked about the visible text: nothing from outside it is sent or told.
    @Test func onlyTheTextAskedAbout() async throws {
        let text = "# Notes\n\nAll is well here.\n\n" + String(repeating: "More of the same text.\n\n", count: 40) + "See [the plan](#nowhere).\n"
        let engine = Script("No real problems found in the text.", #"{"issues":[]}"#)
        let o = try await OwlChatRunner.run(Self.request("", text, scope: .visible, visible: NSRange(location: 0, length: 20)), engine: engine) { _ in }
        #expect(!o.answer.contains("nowhere") && engine.turns.count == 4)
        #expect(!engine.turns.joined().contains { "\($0)".contains("nowhere") })
    }
}
