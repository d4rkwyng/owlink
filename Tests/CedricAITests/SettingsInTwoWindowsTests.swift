import Foundation
import Testing
@testable import CedricAI

/// AI settings changed in one place are not undone, or ignored, by another that read them earlier.
@Suite struct SettingsInTwoWindowsTests {
    private func server(_ host: String) -> LocalAISettings {
        LocalAISettings(enabled: true, backend: .custom, baseURL: URL(string: "http://\(host):1234/v1")!, model: "m",
                        automaticChecks: true)
    }

    /// FIX: Test Connection in a window opened earlier (it applies the address in the field) turned Cedric AI and
    /// automatic checks on again.
    @Test func aStaleWindowKeepsWhatTheOtherOneTurnedOff() {
        let (d, suite) = TestDefaults.make("cedric-tests-")
        defer { TestDefaults.remove(suite) }
        let load: (UserDefaults) -> LocalAISettings = { LocalAISettings.load(from: $0) }
        server("a.local").save(to: d)
        var first = load(d), second = load(d)
        LocalAISettings.change(&second, in: d, load: load) { $0.enabled = false; $0.automaticChecks = false }
        let outcome = LocalAISettings.change(&first, in: d, load: load) { ServerAddressDraft.commit("http://a.local:1234/v1", into: &$0) }
        #expect(outcome == .applied(URL(string: "http://a.local:1234/v1")!))
        #expect(!load(d).enabled && !load(d).automaticChecks, "still off")
        #expect(first == load(d), "the window shows what is saved")
    }

    /// GUARD: the window's own change is saved.
    @Test func aChangeIsSaved() {
        let (d, suite) = TestDefaults.make("cedric-tests-")
        defer { TestDefaults.remove(suite) }
        let load: (UserDefaults) -> LocalAISettings = { LocalAISettings.load(from: $0) }
        server("a.local").save(to: d)
        var shown = load(d)
        _ = LocalAISettings.change(&shown, in: d, load: load) { ServerAddressDraft.commit("http://b.local:1234/v1", into: &$0) }
        #expect(load(d).baseURL.host == "b.local")
    }

    /// FIX: an automatic request begun before the server changed was still sent to the old one, which the user had
    /// confirmed at some time.
    @Test func anAutomaticRequestGoesOnlyToTheServerSavedNow() {
        let (d, suite) = TestDefaults.make("cedric-tests-")
        defer { TestDefaults.remove(suite) }
        let a = server("a.local"), b = server("b.local")
        a.save(to: d)
        LocalAISettings.recordServerConsent(in: d, for: a.baseURL)
        #expect(LocalAISettings.mayPostAutomatically(to: a.baseURL, in: d))
        b.save(to: d)
        LocalAISettings.recordServerConsent(in: d, for: b.baseURL)
        #expect(!LocalAISettings.mayPostAutomatically(to: a.baseURL, in: d), "no longer the server")
        #expect(LocalAISettings.mayPostAutomatically(to: b.baseURL, in: d))
        var apple = b
        apple.selectBackend(.apple)
        apple.save(to: d)
        #expect(!LocalAISettings.mayPostAutomatically(to: b.baseURL, in: d), "no server is used now")
        #expect(LocalAISettings.mayPostAutomatically(to: b.baseURL, in: d, address: b.baseURL), "a check run's own address")
        #expect(!LocalAISettings.mayPostAutomatically(to: URL(string: "http://c.local:1234/v1")!, in: d,
                                                      address: URL(string: "http://c.local:1234/v1")!), "never confirmed")
    }
}
