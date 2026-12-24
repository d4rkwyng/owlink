import Foundation
import Testing
@testable import CedricAI

/// astra-62: a server that works but has no small Qwen said "No AI engine is ready".
@Suite(.timely) struct ServerModelChoiceTests {
    private func needsChoice(_ ids: [String], model: String? = nil, enabled: Bool = true, status: Int = 200) async -> Bool {
        let server = StubServer()
        server.json("/v1/models", ["data": ids.map { ["id": $0] }], status: status)
        var s = LocalAISettings.default
        s.enabled = enabled
        s.selectBackend(.custom)
        s.baseURL = server.baseURL
        s.model = model
        // A busy CI Mac took 33 s to come back to this test; the default gives up long before.
        s.timeout = 120
        return await OwlChatEngines.needsModelChoice(settings: s, session: server.session)
    }

    @Test func aServerWithOnlyOtherModelsNeedsAChoice() async {
        #expect(await needsChoice(["llama-3.2-3b-instruct", "gemma-3-12b"]))
        #expect(await needsChoice(["qwen2.5-coder-32b-instruct"]), "too large to be picked on its own")
    }

    @Test func otherwiseTheOldMessageIsRight() async {
        #expect(await !needsChoice(["llama-3.2-3b-instruct", "qwen2.5-coder-3b-instruct"]), "one is picked")
        #expect(await !needsChoice(["llama-3.2-3b-instruct"], model: "llama-3.2-3b-instruct"), "one was chosen")
        #expect(await !needsChoice([]), "nothing to choose")
        #expect(await !needsChoice(["text-embedding-nomic"]), "nothing that answers")
        #expect(await !needsChoice(["llama-3.2-3b-instruct"], enabled: false))
        #expect(await !needsChoice(["llama-3.2-3b-instruct"], status: 500))
    }

    @Test func anotherServersAddressForgetsTheModel() {
        var s = LocalAISettings.default
        _ = ServerAddressDraft.commit("192.168.1.20:1234", into: &s)
        s.model = "llama-3.2-3b-instruct"
        _ = ServerAddressDraft.commit("192.168.1.20:1234", into: &s)
        #expect(s.model == "llama-3.2-3b-instruct", "the same address keeps it")
        _ = ServerAddressDraft.commit("192.168.1.30:1234", into: &s)
        #expect(s.model == nil)
    }
}
