import XCTest
import CedricCore
import CedricAI

/// G70-1 on iPhone and iPad: an AUTOMATIC hint asks the consent record for the server it is about to POST to (the same
/// rule as the Mac), not only `EditorOwl.automaticAllowed`, which reads the SAVED server. Here the saved server (A) is
/// confirmed so that gate says yes, while the provider's own server (B) was never confirmed. A request the user asked
/// for is not held.
@MainActor
final class AutomaticConsentTests: XCTestCase {
    private func suite() -> (UserDefaults, String) {
        let name = "cedric-tests-owl-auto-consent-\(UUID().uuidString)"
        return (UserDefaults(suiteName: name)!, name)
    }

    private func snapshot(_ text: String) -> EditorOwl.Snapshot {
        let ns = text as NSString
        return EditorOwl.Snapshot(text: ns, visible: NSRange(location: 0, length: ns.length), selection: NSRange(location: 0, length: 0),
                                  fileName: nil, language: .plain, generation: 1, facts: OwlDocumentFacts())
    }

    private final class Probe: @unchecked Sendable {
        private let lock = NSLock()
        private var _ran = false, _gate: Bool?, _toA: Bool?, _toB: Bool?
        var ran: Bool { lock.withLock { _ran } }
        var gate: Bool? { lock.withLock { _gate } }
        var toA: Bool? { lock.withLock { _toA } }
        var toB: Bool? { lock.withLock { _toB } }
        func record(gate: Bool, a: Bool, b: Bool) { lock.withLock { _gate = gate; _toA = a; _toB = b; _ran = true } }
    }

    private let a = URL(string: "http://127.0.0.1:1234/v1")!
    private let b = URL(string: "http://127.0.0.1:4321/v1")!

    /// What the client asks right before a POST: the gate, then the consent for the address it is about to POST to.
    private struct AskingProvider: OwlHintProvider {
        let probe: Probe
        let a: URL, b: URL
        var name: String { "asking" }
        func hints(for context: OwlContext) async -> [OwlHint] {
            probe.record(gate: SendGate.allowed(), a: SendGate.mayPost(to: a), b: SendGate.mayPost(to: b))
            return []
        }
    }

    private let longText = String(repeating: "This is a sentence the user wrote for the owl to read. ", count: 6)

    private func run(quiet: Bool) async -> Probe {
        let (d, name) = suite()
        defer { d.removePersistentDomain(forName: name) }
        LocalAISettings(enabled: true, backend: .custom, baseURL: a, model: "m", automaticChecks: true).save(to: d)
        LocalAISettings.recordServerConsent(in: d, for: a)   // A confirmed the notice; B never was
        let owl = EditorOwl(); owl.defaults = d
        let probe = Probe()
        let (ua, ub) = (a, b)
        owl.providerOverride = { _ in AskingProvider(probe: probe, a: ua, b: ub) }
        owl.askAI({ self.snapshot(self.longText) }, quiet: quiet)
        for _ in 0..<200 where !probe.ran { try? await Task.sleep(nanoseconds: 25_000_000) }
        owl.cancel()
        return probe
    }

    func testAnAutomaticHintToAServerNobodyConfirmedIsNotAllowedToPost() async {
        let p = await run(quiet: true)
        XCTAssertTrue(p.ran, "the provider ran")
        XCTAssertEqual(p.gate, true, "guard: the saved server A is confirmed, so the editor's own gate says yes")
        XCTAssertEqual(p.toB, false, "an automatic POST to B, which was never confirmed, was allowed")
    }

    func testGuardAnAutomaticHintToTheConfirmedServerIsAllowedToPost() async {
        let p = await run(quiet: true)
        XCTAssertEqual(p.toA, true, "the confirmed server still gets its automatic hint")
    }

    func testGuardARequestTheUserAskedForIsNotHeld() async {
        let p = await run(quiet: false)
        XCTAssertEqual(p.toB, true, "Check with Cedric is not held")
    }
}
