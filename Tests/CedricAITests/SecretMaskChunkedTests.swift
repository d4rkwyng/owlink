import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// Batch B follow-up: each part of a whole-document review numbers its placeholders from [secret-1],
/// so two parts can use the same placeholder for different tokens. The combine step must never turn
/// one into the other's token, nor into any token: it only ever sees the parts' masked notes
/// (`OwlChunkedReviewRunner.run` builds `reduceNotes` from `outcome.modelAnswer`, which `OwlChatRunner.run`
/// masked), its own session therefore hands out no placeholder to restore (`SecretMask.Session.restore`
/// leaves an unknown one alone), and it is called with `tools: []` and no toolbox (`reduce`'s `call`), so
/// it cannot propose an edit. This is a GUARD: it passes with the fix and says why that is enough.
@Suite(.timely, .userAsked) struct SecretMaskChunkedTests {
    static let tokenA = "gh" + "p_" + String(repeating: "aB3dE", count: 8)
    static let tokenB = "gh" + "p_" + String(repeating: "Zq9Xw", count: 8)

    /// The server engine with a small context, so the document is reviewed in parts.
    struct SmallContext: OwlChatEngine {
        let inner: ServerChatEngine
        var contextBudget: Int { 5_000 }
        var title: String { "small" }
        var scoreKey: String { "small" }
        var usesServer: Bool { true }
        func turn(_ messages: [OwlChatMessage], tools: [OwlToolSpec], toolbox: OwlToolbox?, maxTokens: Int,
                  onText: @escaping @Sendable (String) -> Void) async throws -> OwlTurn {
            try await inner.turn(messages, tools: tools, toolbox: toolbox, maxTokens: maxTokens, onText: onText)
        }
    }

    static func snapshot() -> OwlDocumentSnapshot {
        var lines = (1...263).map { "line-\($0) " + String(repeating: "x", count: 28) }
        lines[9] = "line-10 token \(tokenA)"
        lines[249] = "line-250 token \(tokenB)"
        return OwlDocumentSnapshot(text: lines.joined(separator: "\n"), generation: 1, language: "python")
    }

    @Test(.timeLimit(.minutes(2))) func theCombineStepNeverMapsOnePartsPlaceholderToAnotherPartsToken() async throws {
        let server = StubServer()
        let s = Self.snapshot()
        let client = LocalModelClient(baseURL: server.baseURL, session: server.session).withoutRealDeadline()
        let engine = SmallContext(inner: ServerChatEngine(client: client, model: "m", kind: .lmStudio))
        let req = OwlChatRequest(question: "Summarize", action: .summarise,
                                 context: OwlChatContext.reviewPart(s, first: 1, last: s.countedLines),
                                 snapshot: s, useTools: false, prose: false)
        let plan = try #require(OwlChunkedReviewRunner.plan(req, engine: engine))
        let parts = plan.parts.count
        #expect(parts >= 2, "the document is reviewed in parts: \(parts)")
        let n = Locked(0)
        server.route("/v1/chat/completions") { _, _ in
            let call = n.mutate { $0 += 1; return $0 }
            // Every part says "[secret-1]", whichever token its own session numbered 1; the combine step says it too.
            let text = call <= parts ? "Line \(call * 10): this line holds [secret-1] and [secret-2]."
                                      : "Both parts name [secret-1] and [secret-2]."
            return StubServer.Response(body: try! JSONSerialization.data(withJSONObject: chatCompletion(text)))
        }
        let result = await OwlChunkedReviewRunner.run(req, plan: plan, engine: engine, describeError: { String(describing: $0) }) { _, _ in }
        let bodies = server.recorded.filter { $0.path == "/v1/chat/completions" }.map { String(decoding: $0.body ?? Data(), as: UTF8.self) }
        #expect(bodies.count == parts + 1, "\(parts) part call(s) and one combine call: \(bodies.count)")
        // Nothing sent holds either token.
        for b in bodies { #expect(!b.contains(Self.tokenA) && !b.contains(Self.tokenB)) }
        // The parts that read the token lines each numbered theirs from 1: the same placeholder, different tokens.
        #expect(bodies.prefix(parts).filter { $0.contains("[secret-1]") }.count >= 2)
        let answer = result.outcome.answer
        #expect(!answer.contains(Self.tokenA) && !answer.contains(Self.tokenB), "the combined answer shows a token")
        #expect(answer.contains("[secret-1]"), "the placeholder is shown as text")
        // No edit can come from the combine step.
        #expect(result.outcome.proposals.isEmpty)
        for section in result.outcome.sections { #expect(!section.text.contains(Self.tokenA) && !section.text.contains(Self.tokenB)) }
    }
}
