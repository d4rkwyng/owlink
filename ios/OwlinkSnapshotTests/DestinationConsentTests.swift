import XCTest
import CedricCore
import CedricAI

/// astra-465 on iOS: consent to automatic checks is for one server. The settings the editor reads
/// before every automatic send (`EditorOwl.automaticAllowed`) hold automatic checks off for a
/// server nobody allowed, and the one-time prompt asks for it.
@MainActor
final class DestinationConsentTests: XCTestCase {
    private func suite() -> (UserDefaults, String) {
        let name = "owlink-destination-consent-\(UUID().uuidString)"
        return (UserDefaults(suiteName: name)!, name)
    }

    private func server(_ host: String) -> LocalAISettings {
        LocalAISettings(enabled: true, backend: .custom, baseURL: URL(string: "http://\(host):1234/v1")!, model: "m",
                        automaticChecks: true)
    }

    func testAnotherServerIsNotAllowedAutomaticChecksUntilItIsConfirmed() {
        let (d, name) = suite()
        defer { d.removePersistentDomain(forName: name) }
        let a = server("studio-a.local"), b = server("studio-b.local")
        a.save(to: d)
        LocalAISettings.recordServerConsent(in: d)   // A confirmed the notice
        XCTAssertTrue(EditorOwl.automaticAllowed(defaults: d), "guard: A was confirmed")
        b.save(to: d)   // the address moves to B
        XCTAssertFalse(EditorOwl.automaticAllowed(defaults: d), "B was never confirmed: no automatic send")
        let owl = EditorOwl()
        owl.defaults = d
        var prompts = 0
        owl.onReconsentNeeded = { prompts += 1 }
        XCTAssertTrue(owl.askReconsentIfNeeded(capped: false), "the re-ask appears")
        XCTAssertEqual(prompts, 1)
        LocalAISettings.recordServerConsent(in: d, for: b.baseURL)   // Confirm
        owl.reconsentAnswered()
        XCTAssertTrue(EditorOwl.automaticAllowed(defaults: d), "B allowed")
        XCTAssertFalse(owl.askReconsentIfNeeded(capped: false))
    }

    func testTheOldGlobalConsentCarriesOverOnlyToTheServerSavedAtUpgrade() {
        let (d, name) = suite()
        defer { d.removePersistentDomain(forName: name) }
        let a = server("studio-a.local"), b = server("studio-b.local")
        a.save(to: d)
        d.set(LocalAISettings.currentServerConsentVersion, forKey: LocalAISettings.serverConsentVersionKey)
        LocalAISettings.migrateServerConsent(in: d)
        XCTAssertTrue(EditorOwl.automaticAllowed(defaults: d), "the saved server keeps its consent")
        b.save(to: d)
        XCTAssertFalse(EditorOwl.automaticAllowed(defaults: d), "a different saved server re-asks")
    }
}
