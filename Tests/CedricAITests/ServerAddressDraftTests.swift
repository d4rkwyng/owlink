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
}
