import Foundation
import Testing
@testable import CedricAI

/// Z4: Settings Done lost a server address that was typed but not submitted.
@Suite struct ServerAddressDraftTests {
    private func custom(_ url: String) -> LocalAISettings {
        var s = LocalAISettings.default
        s.enabled = true
        s.selectBackend(.custom)
        s.baseURL = URL(string: url)!
        return s
    }

    @Test func doneKeepsATypedAddress() {
        var s = custom("http://192.168.1.20:1234/v1")
        let outcome = ServerAddressDraft.commitOnDone("192.168.1.50:1234", into: &s)
        #expect(outcome == .applied(URL(string: "http://192.168.1.50:1234/v1")!))
        #expect(s.baseURL.absoluteString == "http://192.168.1.50:1234/v1")
        #expect(s.backend == .custom)
    }

    @Test func doneLeavesTheSavedAddressWhenTheFieldIsUntouchedOrEmpty() {
        var s = custom("http://192.168.1.20:1234/v1")
        #expect(ServerAddressDraft.commitOnDone("http://192.168.1.20:1234/v1", into: &s) == .unchanged)
        #expect(ServerAddressDraft.commitOnDone("  ", into: &s) == .unchanged)
        #expect(s.baseURL.absoluteString == "http://192.168.1.20:1234/v1")
    }

    @Test func doneNeverAppliesAPublicAddressOrAnotherEnginesField() {
        var s = custom("http://192.168.1.20:1234/v1")
        let outcome = ServerAddressDraft.commitOnDone("http://example.com/v1", into: &s)
        if case .rejected = outcome {} else { Issue.record("a public host is refused: \(outcome)") }
        #expect(s.baseURL.absoluteString == "http://192.168.1.20:1234/v1")
        var apple = LocalAISettings.default
        apple.selectBackend(.apple)
        #expect(ServerAddressDraft.commitOnDone("192.168.1.50:1234", into: &apple) == .unchanged)
        #expect(apple.backend == .apple)
    }

    /// FIX (astra-633): choosing another engine for a moment replaced the server's address with localhost.
    @Test func theServersAddressComesBackWithIt() throws {
        var s = custom("http://192.168.1.20:1234/v1")
        s.automaticChecks = true
        s.selectBackend(.apple)
        #expect(s.baseURL == LocalAISettings.Backend.apple.defaultBaseURL)
        s = try JSONDecoder().decode(LocalAISettings.self, from: JSONEncoder().encode(s))
        s.selectBackend(.ollama)
        #expect(s.baseURL.absoluteString == "http://localhost:11434/v1")
        s.selectBackend(.custom)
        #expect(s.baseURL.absoluteString == "http://192.168.1.20:1234/v1")
        #expect(!s.automaticChecks, "asked again before anything is sent on its own")
    }

    /// The Mac's address field shows the other engine's address while that one is chosen; it isn't Custom's.
    @Test func theAddressFieldLeftAloneDoesNotReplaceIt() {
        var s = custom("http://192.168.1.20:1234/v1")
        s.selectBackend(.lmStudio)
        func pick(_ field: String) -> LocalAISettings.ControlRead {
            s.readControls(.init(enabled: true, backend: .custom, addressText: field, model: nil, minInterval: s.minInterval,
                                 automaticChecks: false, loadModelAtLaunch: false))
        }
        guard case .apply(let next) = pick(s.baseURL.absoluteString) else { Issue.record("not applied"); return }
        #expect(next.baseURL.absoluteString == "http://192.168.1.20:1234/v1")
        guard case .apply(let typed) = pick("192.168.1.30:1234") else { Issue.record("not applied"); return }
        #expect(typed.baseURL.absoluteString == "http://192.168.1.30:1234/v1", "a typed one counts")
    }

    /// astra-576: another engine kept the old one's model, which it doesn't have. The Model menu still shows it.
    @Test func anotherEngineForgetsTheOldOnesModel() {
        var s = LocalAISettings(backend: .lmStudio)
        s.model = "qwen"
        func read(_ backend: LocalAISettings.Backend, model: String?) -> LocalAISettings? {
            guard case .apply(let next) = s.readControls(.init(enabled: true, backend: backend, addressText: "", model: model,
                                                               minInterval: s.minInterval, automaticChecks: false)) else { return nil }
            return next
        }
        for b in LocalAISettings.Backend.allCases where b != .lmStudio && b != .custom { #expect(read(b, model: "qwen")?.model == nil, "\(b)") }
        // GUARD: the same engine keeps it, and a model picked now counts.
        #expect(read(.lmStudio, model: "qwen")?.model == "qwen")
        #expect(read(.ollama, model: "llama")?.model == "llama")
    }

    /// astra-47: the Mac's settings kept the old server's model for a new address.
    @Test func aNewAddressForgetsTheOldServersModel() {
        var s = custom("http://192.168.1.20:1234/v1")
        s.model = "qwen"
        func read(_ field: String, model: String?) -> LocalAISettings? {
            guard case .apply(let next) = s.readControls(.init(enabled: true, backend: .custom, addressText: field, model: model,
                                                               minInterval: s.minInterval, automaticChecks: false)) else { return nil }
            return next
        }
        #expect(read("192.168.1.30:1234", model: "qwen")?.model == nil)
        #expect(read("192.168.1.30:1234", model: "qwen")?.baseURL.absoluteString == "http://192.168.1.30:1234/v1")
        // GUARD: the same server keeps it, and a model picked now counts.
        #expect(read("192.168.1.20:1234", model: "qwen")?.model == "qwen")
        #expect(read("192.168.1.20:1234", model: "llama")?.model == "llama")
        #expect(read("192.168.1.30:1234", model: "llama")?.model == "llama")
    }

    /// GUARD: settings saved before this one existed still load.
    @Test func olderSettingsStillLoad() throws {
        let s = custom("http://192.168.1.20:1234/v1")
        var json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(s)) as? [String: Any])
        json["customURL"] = nil
        let old = try JSONDecoder().decode(LocalAISettings.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(old == s)
    }
}
