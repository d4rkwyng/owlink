import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// 0.7.4 privacy package (HK-47 A): "Check Grammar with Cedric" is one POST per pass. It asks for no tools, so the
/// client's retry without tools never applies; there are no chunks or rounds. A server that answers 400 or 500 still
/// receives exactly one request, so there is no later request for a gate to stop.
@Suite(.userAsked) struct AIGrammarSinglePostTests {
    @Test(.timeLimit(.minutes(1))) func aPassIsOnePostEvenWhenTheServerRefuses() async throws {
        for status in [200, 400, 500] {
            let server = StubServer()
            server.route("/v1/chat/completions") { _, _ in
                StubServer.Response(status: status, body: try! JSONSerialization.data(withJSONObject: chatCompletion(#"{"issues":[]}"#)))
            }
            let engine = ServerChatEngine(client: LocalModelClient(baseURL: server.baseURL, session: server.session).withoutRealDeadline(),
                                          model: "m", kind: .lmStudio)
            _ = try? await AIGrammar.check("This sentence have a mistake.", engine: engine, sendAllowed: nil)
            let n = server.recorded.filter { $0.path == "/v1/chat/completions" }.count
            #expect(n == 1, "status \(status): \(n) POSTs for one grammar pass")
        }
    }
}
