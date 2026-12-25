import XCTest
import CedricCore
import CedricAI

/// astra-293 on iPhone and iPad: turning automatic checks off must stop an automatic AI request
/// already under way (EditorOwl.cancelAutomaticIfNotAllowed, run on every settings change), and an
/// automatic request carries a gate that reads the live setting, so a retry asks again. A request
/// the user asked for (Check with Cedric) is neither cancelled nor gated.
@MainActor
final class AutomaticAICancelTests: XCTestCase {
    private func suite() -> (UserDefaults, String) {
        let name = "cedric-tests-owl-auto-cancel-\(UUID().uuidString)"
        return (UserDefaults(suiteName: name)!, name)
    }

    private func snapshot(_ text: String) -> EditorOwl.Snapshot {
        let ns = text as NSString
        return EditorOwl.Snapshot(text: ns, visible: NSRange(location: 0, length: ns.length), selection: NSRange(location: 0, length: 0),
                                  fileName: nil, language: .plain, generation: 1, facts: OwlDocumentFacts())
    }

    private final class Probe: @unchecked Sendable {
        private let lock = NSLock()
        private var _started = false, _cancelled = false, _gate: Bool?
        var started: Bool { lock.withLock { _started } }
        var cancelled: Bool { lock.withLock { _cancelled } }
        var gate: Bool? { lock.withLock { _gate } }
        func start() { lock.withLock { _started = true } }
        func cancel() { lock.withLock { _cancelled = true } }
        func gate(_ g: Bool) { lock.withLock { _gate = g } }
    }

    /// A provider that sits in flight until cancelled, then reports what the gate says.
    private struct WaitingProvider: OwlHintProvider {
        let probe: Probe
        var name: String { "waiting" }
        func hints(for context: OwlContext) async -> [OwlHint] {
            probe.start()
            await withTaskCancellationHandler {
                while !Task.isCancelled { try? await Task.sleep(nanoseconds: 20_000_000) }
            } onCancel: { probe.cancel() }
            return []
        }
    }

    private struct GateProvider: OwlHintProvider {
        let probe: Probe
        var beforeAsk: @Sendable () -> Void = {}
        var name: String { "gate" }
        func hints(for context: OwlContext) async -> [OwlHint] {
            beforeAsk()   // the gap between the last look and the POST
            probe.gate(SendGate.allowed())
            probe.start()
            return []
        }
    }

    private func settings(automatic: Bool, in d: UserDefaults) {
        LocalAISettings(enabled: true, backend: .ollama, model: "m", automaticChecks: automatic).save(to: d)
        LocalAISettings.recordServerConsent(in: d)   // the server notice was confirmed
    }

    private func wait(_ what: String, _ cond: () -> Bool) async {
        for _ in 0..<200 where !cond() { try? await Task.sleep(nanoseconds: 25_000_000) }
        XCTAssertTrue(cond(), what)
    }

    private let longText = String(repeating: "This is a sentence the user wrote for the owl to read. ", count: 6)

    /// astra-727: as on the Mac. A check the user asks for always runs.
    func testNoAutomaticCheckInLowPowerModeOrOnALowBattery() async {
        let (d, name) = suite(); defer { d.removePersistentDomain(forName: name) }
        settings(automatic: true, in: d)
        let snap = snapshot(longText)
        for (power, runs) in [(PowerState(onBattery: true, batteryPercent: 90, lowPowerMode: true), false),
                              (PowerState(onBattery: true, batteryPercent: 19, lowPowerMode: false), false),
                              (PowerState(onBattery: true, batteryPercent: 20, lowPowerMode: false), true),
                              (PowerState(onBattery: false, batteryPercent: 5, lowPowerMode: false), true)] {
            let owl = EditorOwl(); owl.defaults = d
            let probe = Probe()
            owl.providerOverride = { _ in GateProvider(probe: probe) }
            var asked = false
            owl.power = { asked = true; return power }
            owl.schedule { snap }
            await wait("the check is due") { asked }
            if runs {
                await wait("\(power): it runs") { probe.started }
            } else {
                try? await Task.sleep(nanoseconds: 500_000_000)
                XCTAssertFalse(probe.started, "\(power)")
                owl.askAI({ snap })
                await wait("\(power): one that was asked for runs") { probe.started }
            }
        }
    }

    func testTurningAutomaticOffCancelsTheRequestUnderWay() async {
        let (d, name) = suite(); defer { d.removePersistentDomain(forName: name) }
        settings(automatic: true, in: d)
        let owl = EditorOwl(); owl.defaults = d
        let probe = Probe()
        owl.providerOverride = { _ in WaitingProvider(probe: probe) }
        owl.askAI({ self.snapshot(self.longText) }, quiet: true)
        await wait("the automatic request started", { probe.started })
        settings(automatic: false, in: d)   // Settings: automatic checks off
        owl.cancelAutomaticIfNotAllowed()   // what EditorOwl.schedule does on the settings change
        await wait("the request under way was cancelled", { probe.cancelled })
        owl.cancel()
    }

    func testGuardAnAskedForRequestIsNotCancelledByTheSwitchBeingOff() async {
        let (d, name) = suite(); defer { d.removePersistentDomain(forName: name) }
        settings(automatic: true, in: d)
        let owl = EditorOwl(); owl.defaults = d
        let probe = Probe()
        owl.providerOverride = { _ in WaitingProvider(probe: probe) }
        owl.askAI({ self.snapshot(self.longText) }, quiet: false)   // Check with Cedric
        await wait("the asked-for request started", { probe.started })
        settings(automatic: false, in: d)
        owl.cancelAutomaticIfNotAllowed()
        try? await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertFalse(probe.cancelled, "a request the user asked for keeps running")
        owl.cancel()
    }

    func testAnAutomaticRequestCarriesAGateThatReadsTheLiveSetting() async {
        let (d, name) = suite(); defer { d.removePersistentDomain(forName: name) }
        settings(automatic: true, in: d)
        let owl = EditorOwl(); owl.defaults = d
        let probe = Probe()
        let off = LocalAISettings(enabled: true, backend: .ollama, model: "m", automaticChecks: false)
        owl.providerOverride = { _ in GateProvider(probe: probe, beforeAsk: { off.save(to: UserDefaults(suiteName: name)!) }) }   // switched off before the POST
        owl.askAI({ self.snapshot(self.longText) }, quiet: true)
        await wait("the provider ran", { probe.started })
        XCTAssertEqual(probe.gate, false, "the gate must read the setting now, not when the request began")
    }

    /// astra-803: closing the window left a request running, with no Stop to reach it.
    func testClosingTheWindowStopsWhatCedricWasAsked() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cedric-tests-\(UUID().uuidString).txt")
        try Data(longText.utf8).write(to: url)
        let doc = TextDocument(fileURL: url)
        let opened = await doc.open()
        XCTAssertTrue(opened)
        let editor = EditorViewController(document: doc, readModeOnOpen: false)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1024, height: 768))
        window.rootViewController = UINavigationController(rootViewController: editor)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        let (d, name) = suite()
        settings(automatic: false, in: d)
        let probe = Probe()
        editor.owl.defaults = d
        editor.owl.providerOverride = { _ in WaitingProvider(probe: probe) }
        editor.owl.askAI({ self.snapshot(self.longText) }, quiet: false)
        await wait("the request started", { probe.started })
        editor.flushForWindowClose()   // what SceneDelegate.windowGone runs
        await wait("the request was cancelled", { probe.cancelled })
        editor.owl.cancel()
        window.isHidden = true
        window.rootViewController = nil
        _ = await doc.close()
        d.removePersistentDomain(forName: name)
        try? FileManager.default.removeItem(at: url)
    }

    func testGuardAnAskedForRequestHasNoGate() async {
        let (d, name) = suite(); defer { d.removePersistentDomain(forName: name) }
        settings(automatic: true, in: d)
        let owl = EditorOwl(); owl.defaults = d
        let probe = Probe()
        owl.providerOverride = { _ in GateProvider(probe: probe) }
        owl.askAI({ self.snapshot(self.longText) }, quiet: false)
        await wait("the provider ran", { probe.started })
        XCTAssertEqual(probe.gate, true)
    }
}
