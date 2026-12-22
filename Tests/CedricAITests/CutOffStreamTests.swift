import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// A streamed answer that ends without its finish marker (no finish_reason, no [DONE]) was cut off: the text that
/// arrived stays on screen, but it is never an answer, never carries an edit proposal and never runs a half-sent tool call.
@Suite(.serialized, .userAsked) struct CutOffStreamTests {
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
        let shown = Locked("")
        do {
            let o = try await OwlChatRunner.run(req, engine: engine) { ev in
                if case .text(let t) = ev { shown.mutate { $0 += t } }
            }
            Issue.record("a cut-off stream became an answer: \(o.answer)")
        } catch LocalAIError.cutOff {
        } catch { Issue.record("unexpected error: \(error)") }
        #expect(shown.mutate { $0 }.hasSuffix("The answer is"), "held tail must flush on cut-off")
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

    // MARK: a server that says it failed or stopped at its limit (mlx-serve: finish_reason "error" and an error object)

    private func chunk(_ json: String) -> String { "data: " + json + "\n\n" }
    private func fails(_ body: String, _ error: LocalAIError) async -> String {
        let seen = Locked("")
        let c = client(body)
        await #expect(throws: error) {
            _ = try await c.chatStream(model: "m", messages: [], tools: nil, maxTokens: 8) { t in seen.mutate { $0 += t } }
        }
        return seen.mutate { $0 }
    }

    @Test(.timeLimit(.minutes(1))) func aFinishReasonErrorWithTheServersMessageFailsTheTurnAndKeepsTheText() async {
        let body = delta + chunk(#"{"error":{"message":"out of memory"},"choices":[{"index":0,"delta":{},"finish_reason":"error"}]}"#) + "data: [DONE]\n"
        let shown = await fails(body, .serverError("out of memory"))
        #expect(shown == "The answer is")
    }

    @Test(.timeLimit(.minutes(1))) func anErrorObjectWithNoChoicesFailsTheTurnEvenAfterDone() async {
        let body = delta + chunk(#"{"error":{"message":"model unloaded"}}"#) + "data: [DONE]\n"
        _ = await fails(body, .serverError("model unloaded"))
    }

    @Test(.timeLimit(.minutes(1))) func anErrorBodyInsteadOfAnAnswerFailsTheTurn() async {
        _ = await fails(#"{"error":{"message":"no such model"}}"#, .serverError("no such model"))
    }

    @Test func aServersMessageIsMadeSafeToShow() {
        #expect(OpenAIStreamAccumulator.safeMessage("bad\nthing\u{7}\t  here") == "bad thing here")
        let long = String(repeating: "x", count: 500)
        #expect(OpenAIStreamAccumulator.safeMessage(long).count == 121, "capped at 120 characters and an ellipsis")
    }

    @Test(.timeLimit(.minutes(1))) func aFinishReasonLengthIsCutAtTheLimitAndKeepsTheText() async {
        let body = delta + chunk(#"{"choices":[{"delta":{},"finish_reason":"length"}]}"#) + "data: [DONE]\n"
        let shown = await fails(body, .cutAtLimit)
        #expect(shown == "The answer is")
    }

    @Test(.timeLimit(.minutes(1))) func aToolCallStoppedAtTheLimitIsNotRun() async {
        let body = chunk(#"{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"c1","function":{"name":"get_lines","arguments":"{\"start\":1,\"end\":3}"}}]},"finish_reason":"length"}]}"#)
        _ = await fails(body, .cutAtLimit)
    }

    @Test(.timeLimit(.minutes(1))) func aPlainBodyThatStoppedAtTheLimitIsCutAtTheLimit() async {
        _ = await fails(#"{"choices":[{"message":{"content":"Part"},"finish_reason":"length"}]}"#, .cutAtLimit)
    }

    @Test(.timeLimit(.minutes(1))) func aToolCallWithArgumentsThatDoNotParseIsNotRun() async {
        let body = chunk(#"{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"c1","function":{"name":"get_lines","arguments":"{\"start\":1,\"en"}}]},"finish_reason":"tool_calls"}]}"#) + "data: [DONE]\n"
        _ = await fails(body, .badToolCall)
    }

    @Test(.timeLimit(.minutes(1))) func aBadToolCallEndsTheAskTurnWithNoSecondRequest() async {
        let server = StubServer()
        let posts = Locked(0)
        let body = chunk(#"{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"c1","function":{"name":"get_lines","arguments":"{\"start\":"}}]},"finish_reason":"tool_calls"}]}"#) + "data: [DONE]\n"
        server.route("/v1/chat/completions") { _, _ in posts.mutate { $0 += 1 }; return StubServer.Response(body: Data(body.utf8)) }
        let engine = ServerChatEngine(client: LocalModelClient(baseURL: server.baseURL, session: server.session).withoutRealDeadline(),
                                      model: "m", kind: .lmStudio)
        do {
            let o = try await OwlChatRunner.run(AskGateTests.request(), engine: engine) { _ in }
            Issue.record("answered: \(o.answer)")
        } catch LocalAIError.badToolCall {
        } catch { Issue.record("unexpected: \(error)") }
        #expect(posts.mutate { $0 } == 1)
    }

    // Values that finish normally, and unknown ones, stay as they were.

    @Test(.timeLimit(.minutes(1))) func guardStopToolCallsAndAnUnknownFinishReasonAreComplete() async throws {
        for reason in ["stop", "tool_calls", "function_call", "content_filter", "some_new_reason"] {
            let r = try await stream(client(delta + chunk(#"{"choices":[{"delta":{},"finish_reason":"\#(reason)"}]}"#)))
            #expect(r.acc.content == "The answer is", "\(reason)")
        }
    }

    @Test(.timeLimit(.minutes(1))) func guardAToolCallWithNoArgumentsStillRuns() async throws {
        let body = chunk(#"{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"c1","function":{"name":"get_outline"}}]},"finish_reason":"tool_calls"}]}"#)
        let r = try await stream(client(body))
        #expect(r.acc.toolCalls.map(\.name) == ["get_outline"])
    }

    @Test func whichErrorsKeepWhatArrived() {
        #expect(AIResultCurrency.keepsPartial(for: LocalAIError.cutOff))
        #expect(AIResultCurrency.keepsPartial(for: LocalAIError.cutAtLimit))
        #expect(AIResultCurrency.keepsPartial(for: LocalAIError.serverError("x")))
        #expect(!AIResultCurrency.keepsPartial(for: LocalAIError.timedOut))
        #expect(!AIResultCurrency.keepsPartial(for: LocalAIError.http(500)))
        #expect(!AIResultCurrency.keepsPartial(for: LocalAIError.badToolCall))
    }
}
