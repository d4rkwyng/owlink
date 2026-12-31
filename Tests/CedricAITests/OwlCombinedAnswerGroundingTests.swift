import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// cedric-use-13, astra-166: the answer combined from a long document's parts is checked against the document too.
@Suite struct OwlCombinedAnswerGroundingTests {
    private struct Combining: OwlChatEngine {
        let combined: String
        var title: String { "test" }
        var scoreKey: String { "test" }
        var contextBudget: Int { 5_000 }
        func turn(_ messages: [OwlChatMessage], tools: [OwlToolSpec], toolbox: OwlToolbox?, maxTokens: Int,
                  onText: @escaping @Sendable (String) -> Void) async throws -> OwlTurn {
            var last = ""
            if case .user(let t)? = messages.last { last = t }
            let text = last.contains("Write one answer for the whole document") ? combined : "The log covers backups."
            onText(text)
            return .answer(text)
        }
    }

    static func answer(_ combined: String, action: OwlQuickAction?, question: String = "Summarize this log.") async throws -> String {
        let log = (1...400).map { "2026-0\(1 + $0 / 50)-1\($0 % 10) backup of Orion finished, job \(1_000 + $0)" }.joined(separator: "\n")
        let s = OwlDocumentSnapshot(text: log, generation: 1, fileName: "ops.md", language: "markdown")
        let r = OwlChatRequest(question: question, action: action, context: OwlChatContext.reviewPart(s, first: 1, last: s.countedLines),
                               snapshot: s, useTools: false, prose: true)
        let plan = try #require(OwlChunkedReviewRunner.plan(r, engine: Combining(combined: combined)))
        return await OwlChunkedReviewRunner.run(r, plan: plan, engine: Combining(combined: combined), describeError: { String(describing: $0) }) { _, _ in }.outcome.answer
    }

    @Test func anInventedYearIsListed() async throws {
        let made = try await Self.answer("The log runs from 2026 to mid 2031 and names Orion.", action: .summarise)
        #expect(made.contains("Not found in the document") && made.contains("2031") && !made.contains("2026,"))
        let typed = try await Self.answer("The log runs from 2026 to mid 2031.", action: nil)
        #expect(typed.contains("Not found in the document"))
    }

    @Test func anInventedQuoteIsListed() async throws {
        let made = try await Self.answer("It says \"all deployments are now done by hand\".", action: .explain)
        #expect(made.contains("can’t find in the document: \"all deployments are now done by hand\""), "\(made)")
    }

    @Test func aTrueSummaryStaysAsItIs() async throws {
        let made = try await Self.answer("The log has 400 lines on backups of Orion in 2026, up to job 1400.", action: .summarise)
        #expect(!made.contains("Not found in the document"))
    }
}
