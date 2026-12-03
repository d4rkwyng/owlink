import Foundation
import Testing
@testable import CedricCore

/// First-launch question about automatic update checks (UpdateCheckPolicy).
/// Own defaults suite per test; no Sparkle, no network.
struct UpdateCheckPolicyTests {
    private func suite(_ name: String = #function) -> UserDefaults {
        let id = "owlink.test.updatepolicy.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: id)!
        d.removePersistentDomain(forName: id)
        return d
    }

    @Test func freshInstallAsks() {
        #expect(UpdateCheckPolicy.decide(stored: nil, hadUpdaterBefore: false) == .ask)
        #expect(UpdateCheckPolicy.decide(defaults: suite()) == .ask)
    }

    @Test func aStoredChoiceIsKeptWithoutAsking() {
        for prior in [false, true] {
            #expect(UpdateCheckPolicy.decide(stored: true, hadUpdaterBefore: prior) == .use(true))
            #expect(UpdateCheckPolicy.decide(stored: false, hadUpdaterBefore: prior) == .use(false))
        }
        let d = suite()
        d.set(false, forKey: UpdateConfig.automaticChecksKey)
        #expect(UpdateCheckPolicy.decide(defaults: d) == .use(false))
        d.set(true, forKey: UpdateConfig.automaticChecksKey)
        #expect(UpdateCheckPolicy.decide(defaults: d) == .use(true))
    }

    @Test func anExistingUserWithoutAChoiceKeepsCheckingWithoutAPrompt() {
        #expect(UpdateCheckPolicy.decide(stored: nil, hadUpdaterBefore: true) == .keepChecking)
        // Literal names, not UpdateCheckPolicy.priorUseKeys: these are Sparkle's
        // own keys, so dropping one from the list must fail here.
        for key in ["SUHasLaunchedBefore", "SULastCheckTime"] {
            let d = suite()
            d.set(true, forKey: key)
            #expect(UpdateCheckPolicy.decide(defaults: d) == .keepChecking, "\(key)")
        }
    }

    @Test func aNonBooleanStoredValueIsNotAChoice() {
        let d = suite()
        d.set("yes", forKey: UpdateConfig.automaticChecksKey)
        #expect(UpdateCheckPolicy.decide(defaults: d) == .ask)
    }
}
