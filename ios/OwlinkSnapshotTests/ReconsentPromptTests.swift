import XCTest
import CedricCore
import CedricAI

/// The one-time prompt for automatic checks that were on under the old
/// notice: EditorOwl asks its editor for it once, and only when due. (The
/// alert itself is not driven here.)
@MainActor
final class ReconsentPromptTests: XCTestCase {
    private func suite() -> (UserDefaults, String) {
        let name = "owlink-reconsent-test-\(UUID().uuidString)"
        return (UserDefaults(suiteName: name)!, name)
    }

    func testAnUpgradedInstallIsAskedOnceAndNotAgainAfterNotNow() {
        let (d, name) = suite()
        defer { d.removePersistentDomain(forName: name) }
        d.set(true, forKey: LocalAISettings.serverAutomaticChecksAcknowledgedKey)
        LocalAISettings(enabled: true, backend: .ollama, model: "m", automaticChecks: true).save(to: d)
        let owl = EditorOwl()
        owl.defaults = d
        var prompts = 0
        owl.onReconsentNeeded = { prompts += 1 }
        XCTAssertTrue(owl.askReconsentIfNeeded(capped: false))
        XCTAssertFalse(owl.askReconsentIfNeeded(capped: false), "one alert at a time")
        XCTAssertEqual(prompts, 1)
        LocalAISettings.declineReconsent(in: d)   // Not now
        owl.reconsentAnswered()
        XCTAssertFalse(owl.askReconsentIfNeeded(capped: false))
        XCTAssertEqual(prompts, 1)
    }

    func testConfirmStopsThePrompt() {
        let (d, name) = suite()
        defer { d.removePersistentDomain(forName: name) }
        d.set(true, forKey: LocalAISettings.serverAutomaticChecksAcknowledgedKey)
        LocalAISettings(enabled: true, backend: .lmStudio, model: "m", automaticChecks: true).save(to: d)
        let owl = EditorOwl()
        owl.defaults = d
        XCTAssertTrue(owl.askReconsentIfNeeded(capped: false))
        LocalAISettings.recordServerConsent(in: d)   // Confirm
        owl.reconsentAnswered()
        XCTAssertFalse(owl.askReconsentIfNeeded(capped: false))
    }

    func testFreshInstallAndCappedDocumentsAreNeverAsked() {
        let (d, name) = suite()
        defer { d.removePersistentDomain(forName: name) }
        let owl = EditorOwl()
        owl.defaults = d
        XCTAssertFalse(owl.askReconsentIfNeeded(capped: false), "nothing saved")
        d.set(true, forKey: LocalAISettings.serverAutomaticChecksAcknowledgedKey)
        LocalAISettings(enabled: true, backend: .ollama, model: "m", automaticChecks: true).save(to: d)
        XCTAssertFalse(owl.askReconsentIfNeeded(capped: true), "a document over the cap would not be sent")
    }
}
