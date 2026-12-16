import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// A streamed answer that ends without its finish marker (no finish_reason, no [DONE]) was cut off: the text that
/// arrived stays on screen, but it is never an answer, never carries an edit proposal and never runs a half-sent tool call.
@Suite(.serialized) struct CutOffStreamTests {
    private func client(_ body: String) -> LocalModelClient {
        let server = StubServer()
        server.route("/v1/chat/completions") { _, _ in StubServer.Response(body: Data(body.utf8)) }
        return LocalModelClient(baseURL: server.baseURL, session: server.session).withoutRealDeadline()
    }

    private func stream(_ c: LocalModelClient) async throws -> (acc: OpenAIStreamAccumulator, seen: String) {
        let seen = Locked("")
        let acc = try await c.chatStream(model: "m", messages: [], tools: nil, maxTokens: 8) { t in seen.mutate { $0 += t } }
        return (acc, seen.mutate { $0 })
    }

    private let delta = #"data: {"choices":[{"delta":{"content":"The answer is"}}]}"# + "\n\n"

    @Test(.timeLimit(.minutes(1))) func aStreamThatEndsWithNoFinishMarkerIsCutOff() async {
        let seen = Locked("")
        let c = client(delta)
        await #expect(throws: LocalAIError.cutOff) {
            _ = try await c.chatStream(model: "m", messages: [], tools: nil, maxTokens: 8) { t in seen.mutate { $0 += t } }
        }
        #expect(seen.mutate { $0 } == "The answer is", "the text that arrived is still delivered to the screen")
    }

    @Test(.timeLimit(.minutes(1))) func aToolCallCutInTheMiddleIsNotRun() async {
        let body = #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"c1","function":{"name":"propose_edit","arguments":"{\"find\":\"a"}}]}}]}"# + "\n\n"
        let c = client(body)
        await #expect(throws: LocalAIError.cutOff) { _ = try await stream(c) }
    }

    @Test(.timeLimit(.minutes(1))) func aCutAnswerIsNoOutcomeAndNoProposal() async {
        let c = client(delta)
        let engine = ServerChatEngine(client: c, model: "m", kind: .lmStudio)
        let req = AskGateTests.request()
        do {
            let o = try await OwlChatRunner.run(req, engine: engine) { _ in }
            Issue.record("a cut-off stream became an answer: \(o.answer)")
        } catch LocalAIError.cutOff {
        } catch { Issue.record("unexpected error: \(error)") }
    }

    // Servers that finish properly, or answer in one JSON body, are untouched.

    @Test(.timeLimit(.minutes(1))) func guardAFinishReasonWithoutDoneIsComplete() async throws {
        let body = delta + #"data: {"choices":[{"delta":{},"finish_reason":"stop"}]}"# + "\n\n"
        let r = try await stream(client(body))
        #expect(r.acc.content == "The answer is")
    }

    @Test(.timeLimit(.minutes(1))) func guardDoneWithoutAFinishReasonIsComplete() async throws {
        let r = try await stream(client(delta + "data: [DONE]\n"))
        #expect(r.acc.content == "The answer is")
    }

    @Test(.timeLimit(.minutes(1))) func guardAPlainJSONBodyWithNoFinishReasonIsComplete() async throws {
        let body = #"{"choices":[{"message":{"role":"assistant","content":"Whole answer."}}]}"#
        let r = try await stream(client(body))
        #expect(r.acc.content == "Whole answer.")
    }
}
