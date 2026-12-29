import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// fable-09: a question that fits a small window, and lookups that don't fit in it with the question.
@Suite struct OwlToolRoomTests {
    /// Like the built-in engine: refuses a prompt over `window` characters before writing anything.
    private final class Small: OwlChatEngine, @unchecked Sendable {
        var title: String { "small" }; var scoreKey: String { "small" }; var contextBudget: Int { 5_000 }
        var window: Int
        let calls: [OwlToolCall], answers: [String]
        private(set) var sent: [[OwlChatMessage]] = []
        private var answered = 0, round = 0
        init(window: Int, calls: [OwlToolCall] = [], answers: [String] = ["Line 5 says so."]) { self.window = window; self.calls = calls; self.answers = answers }
        static func size(_ m: [OwlChatMessage]) -> Int {
            m.reduce(0) { n, m in
                switch m {
                case .system(let t), .user(let t), .assistant(let t): n + t.count
                case .toolResult(_, _, let c): n + c.count
                case .toolCalls: n
                }
            }
        }
        func turn(_ m: [OwlChatMessage], tools: [OwlToolSpec], toolbox: OwlToolbox?, maxTokens: Int,
                  onText: @escaping @Sendable (String) -> Void) async throws -> OwlTurn {
            guard Self.size(m) <= window else { throw BuiltInError.promptTooLong(tokens: Self.size(m), limit: window) }
            sent.append(m)
            if round < calls.count, !tools.isEmpty { round += 1; return .toolCalls([calls[round - 1]]) }
            let a = answers[min(answered, answers.count - 1)]
            answered += 1
            onText(a)
            return .answer(a)
        }
        var results: [String] { (sent.last ?? []).compactMap { if case .toolResult(_, _, let c) = $0 { c } else { nil } } }
    }

    static let text = (1...400).map { $0 == 333 ? "The copper tape is in shed four." : "Line \($0) of the log says that the job number \($0) ended well." }.joined(separator: "\n") + "\n"
    private func request(_ q: String = "What does the log say about the jobs?") throws -> OwlChatRequest {
        let s = OwlDocumentSnapshot(text: Self.text, generation: 1, visible: NSRange(location: 0, length: 300), fileName: "a.txt", language: "plain")
        let c = try #require(OwlChatContext.build(s, scope: .wholeDocument, budget: 1_000))
        return OwlChatRequest(question: q, context: c, snapshot: s, useTools: true, prose: true)
    }
    private func lines(_ a: Int, _ b: Int) -> OwlToolCall {
        OwlToolCall(name: "get_lines", arguments: .object(["start": .number(Double(a)), "end": .number(Double(b))]))
    }

    @Test func theOldestLookupGoesWhenTheWindowIsFull() async throws {
        let calls = [lines(100, 115), lines(200, 215), lines(300, 315)]
        let roomy = Small(window: .max, calls: calls)
        _ = try await OwlChatRunner.run(try request(), engine: roomy) { _ in }
        let all = roomy.results
        #expect(all.count == 3 && all.allSatisfy { $0.count > 500 }, "\(all.map(\.count))")

        let tight = Small(window: Small.size(roomy.sent.last!) - 100, calls: calls)
        let o = try await OwlChatRunner.run(try request(), engine: tight) { _ in }
        #expect(o.answer.contains("Line 5 says so."))
        #expect(tight.results == [OwlChatRunner.droppedResult, all[1], all[2]])

        // No room for any of them: still an answer, from the question alone.
        let bare = Small(window: Small.size(roomy.sent[0]) + 200, calls: calls)
        let b = try await OwlChatRunner.run(try request(), engine: bare) { _ in }
        #expect(b.answer.contains("Line 5 says so.") && bare.results.allSatisfy { $0 == OwlChatRunner.droppedResult })
    }

    /// A question too long by itself is still refused: the user can select less.
    @Test func aQuestionTooLongByItselfIsRefused() async throws {
        await #expect(throws: BuiltInError.self) { _ = try await OwlChatRunner.run(try request(), engine: Small(window: 100)) { _ in } }
    }

    /// The second look for something "not mentioned" doesn't fit: the finished answer stays, no error.
    @Test func aSecondRequestThatDoesNotFitLeavesTheAnswer() async throws {
        let q = "Where is the copper tape?", said = "The document doesn't mention copper tape."
        let roomy = Small(window: .max, answers: [said, "Line 333: in shed four."])
        _ = try await OwlChatRunner.run(try request(q), engine: roomy) { _ in }
        #expect(roomy.sent.count == 2, "the second look is asked for")
        let tight = Small(window: Small.size(roomy.sent[0]) + 5, answers: [said])
        let o = try await OwlChatRunner.run(try request(q), engine: tight) { _ in }
        #expect(o.answer.contains(said) && tight.sent.count == 1)
    }

    /// cedric-absence-03: the check on "doesn't mention" gave up on a 10 MB file, and the wrong answer stood.
    @Test func theCheckOnAVeryLargeFileHasTimeToFinish() async throws {
        #expect(OwlAbsence.searchBudget(length: 1_000_000) == OwlTools.searchTimeLimit)
        #expect(abs(OwlAbsence.searchBudget(length: 12_000_000) - 2.4) < 0.001)
        #expect(OwlAbsence.searchBudget(length: 1 << 40) == 5)

        let text = OwlGroundingLatencyTests.big + "The copper tape is in shed four.\n"
        let s = OwlDocumentSnapshot(text: text, generation: 1, visible: NSRange(location: 0, length: 300), fileName: "big.txt", language: "plain")
        let c = try #require(OwlChatContext.build(s, scope: .wholeDocument, budget: 1_000))
        let e = Small(window: .max, answers: ["The document doesn't mention copper tape.", "It is in shed four."])
        let r = OwlChatRequest(question: "Where is the copper tape?", context: c, snapshot: s, useTools: true, prose: true)
        // More time than users get (2 s here, and the search takes about 0.5 s): a busy test machine can be ten times slower.
        let o = try await OwlChatRunner.run(r, engine: e, absenceBudget: 60) { _ in }
        #expect(e.sent.count == 2 && o.answer.contains("shed four"), "\(o.answer)")
    }
}
