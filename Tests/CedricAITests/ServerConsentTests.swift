import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// astra-465: consent to automatic checks is for one server. Switching the Custom address to another
/// server asks again; until it is allowed, automatic sends to it are dropped (not queued), and the
/// owl's status line says why. A check the user asks for is not held.
@MainActor
@Suite(.serialized) struct ServerConsentTests {
    @Test func destinationKeyIsSchemeLowercasedHostAndPortWithDefaults() {
        let k = LocalEndpointPolicy.destinationKey
        #expect(k(URL(string: "http://Studio.local:1234/v1")!) == "http://studio.local:1234")
        #expect(k(URL(string: "http://studio.local/v1")!) == "http://studio.local:80")
        #expect(k(URL(string: "HTTPS://studio.local/v1/x?y=1")!) == "https://studio.local:443")
        #expect(k(URL(string: "http://studio.local:1234/other")!) == k(URL(string: "http://STUDIO.local:1234/v1")!))
        #expect(k(URL(string: "http://studio.local:1235/v1")!) != k(URL(string: "http://studio.local:1234/v1")!))
        #expect(k(URL(string: "https://studio.local:1234/v1")!) != k(URL(string: "http://studio.local:1234/v1")!))
    }

    @MainActor final class Rig {
        let clock = FakeClock()
        let power = FakePower()
        let send = AutomaticSend()
        let a = StubServer()
        let b = StubServer()
        let suite: String
        let defaults: UserDefaults
        let bridge: LocalAIOwlBridge
        var asked: [LocalAISettings] = []
        var gen = 0

        func posts(_ s: StubServer) -> Int { s.recorded.filter { $0.path == "/v1/chat/completions" }.count }

        func settings(_ s: StubServer) -> LocalAISettings {
            LocalAISettings(enabled: true, backend: .custom, baseURL: s.baseURL, model: "m", minInterval: 90,
                            pauseDelay: 5, timeout: 30, minIdle: 0, automaticChecks: true)
        }

        init() {
            (defaults, suite) = TestDefaults.make("cedric-tests-")
            for s in [a, b] {
                s.route("/v1/chat/completions") { _, _ in
                    .init(body: try! JSONSerialization.data(withJSONObject: chatCompletion(#"{"hints":[]}"#)))
                }
            }
            let (a, b, clock, suite) = (self.a, self.b, self.clock, self.suite)
            bridge = LocalAIOwlBridge(
                registry: OwlProviderRegistry(), automaticSend: send, clock: clock, power: power,
                makeProvider: { s in
                    let server = s.baseURL.port == b.port ? b : a
                    let client = LocalModelClient(baseURL: server.baseURL, session: server.session).withoutRealDeadline()
                    return LocalModelHintProvider(client: client, model: "m", clock: clock)
                },
                serverConsent: { LocalAISettings.hasServerConsent(for: $0.baseURL, in: TestDefaults.defaults(suite)) })
            let send = self.send, bridge = self.bridge
            bridge.onStateChange = { send.setAutomaticOn(bridge.sendsAutomatically) }
            bridge.onConsentNeeded = { [unowned self] s in asked.append(s) }
        }

        /// The Settings pane's address edit: read the controls, save, apply.
        func switchAddress(to s: StubServer, from old: LocalAISettings) async -> LocalAISettings {
            let d = LocalAISettings.ControlDraft(enabled: true, backend: .custom, addressText: "localhost:\(s.port)",
                                                 model: "m", minInterval: 90, automaticChecks: true)
            guard case .apply(let next) = old.readControls(d) else { Issue.record("a local address applies"); return old }
            next.save(to: defaults)
            await bridge.apply(next)
            return next
        }

        /// The next automatic trigger: an edit in a new document, the pause and the interval pass.
        func edit() async {
            gen += 1
            await bridge.contextChanged(context(gen: gen, doc: UUID()))
            let clock = self.clock
            // Positive signals, one clock step at a time (see advanceTheEditToSettled): never a fixed sleep.
            await advanceTheEditToSettled(bridge, clock: clock)
        }

        /// `edit()` for a test that asserts NOTHING was sent: returns the bridge's recorded decision for it (r1213-09).
        func editExpectingNoSend(fileID: String = #fileID, line: Int = #line) async -> LocalAIOwlBridge.DebugContextDecision? {
            await noSendEdit(bridge, fileID: fileID, line: line) { await self.edit() }
        }

        /// One more full debounce interval, settled on the positive nothing-pending signal (r1213-09).
        func holdOneMoreDebounce(fileID: String = #fileID, line: Int = #line) async {
            await noSendHold(bridge, clock: clock, fileID: fileID, line: line)
        }

        func finish() { TestDefaults.remove(suite) }
    }

    /// Consent for A (the upgrade carried it over), then the address moves to B.
    @Test(.timeLimit(.minutes(2))) func switchingTheAddressToAnotherServerAsksAgainAndSendsNothingUntilAllowed() async {
        let rig = Rig()
        defer { rig.finish() }
        let sA = rig.settings(rig.a)
        sA.save(to: rig.defaults)
        LocalAISettings.recordServerConsent(in: rig.defaults)   // A confirmed the notice
        await rig.bridge.apply(sA)
        await rig.edit()
        _ = await eventually { @MainActor in rig.posts(rig.a) >= 1 }   // bounded: a loaded runner can take longer than edit()'s fixed sleeps; the #expect below fails clearly after 10 s
        #expect(rig.posts(rig.a) >= 1, "guard: consent for A, so A gets the automatic check")
        #expect(rig.asked.isEmpty, "guard: nothing to ask while A is the server")

        let sB = await rig.switchAddress(to: rig.b, from: sA)
        // The bridge passes the edit on (consent is enforced at send time, by the scheduler's gate and the client),
        // so the zero below is read after the send path had the edit, not before it was even handed over.
        let decision = await rig.editExpectingNoSend()
        #expect(decision == .forwarded, "the edit for B must reach the scheduler, whose gate holds it: got \(String(describing: decision))")
        #expect(rig.posts(rig.b) == 0, "B was never allowed: \(rig.posts(rig.b)) POST(s) reached it")
        #expect(rig.asked.count == 1, "the re-ask appears once: \(rig.asked.count)")
        #expect(rig.asked.first?.baseURL == sB.baseURL)
        #expect(rig.bridge.statusLine()?.contains("waiting for you to allow") == true, "\(rig.bridge.statusLine() ?? "nil")")
        // A document too large for automatic checks isn't waiting for that (astra-891).
        #expect(rig.bridge.statusLine(autoReviewCapped: true)?.contains("waiting for you to allow") == false, "\(rig.bridge.statusLine(autoReviewCapped: true) ?? "nil")")
        await rig.holdOneMoreDebounce()
        #expect(rig.posts(rig.b) == 0, "B was never allowed, after one more debounce: \(rig.posts(rig.b)) POST(s) reached it")

        // Dropped, not queued: allowing B does not send the earlier edit.
        LocalAISettings.recordServerConsent(in: rig.defaults, for: sB.baseURL)
        rig.bridge.consentChanged()
        try? await Task.sleep(nanoseconds: 150_000_000)
        #expect(rig.posts(rig.b) == 0, "nothing held earlier is sent on approval")
        await rig.edit()
        _ = await eventually { @MainActor in rig.posts(rig.b) >= 1 }
        try? await Task.sleep(nanoseconds: 150_000_000)   // room for a second POST, which must not come
        #expect(rig.posts(rig.b) == 1, "approved: exactly one POST for the next edit, got \(rig.posts(rig.b))")
        #expect(rig.asked.count == 1)
    }

    /// GUARD: a check the user asks for is not held for want of consent.
    @Test(.timeLimit(.minutes(1))) func anAskedForCheckIsNotHeld() async {
        let rig = Rig()
        defer { rig.finish() }
        let sB = rig.settings(rig.b)
        sB.save(to: rig.defaults)
        await rig.bridge.apply(sB)
        #expect(await rig.bridge.checkNow(context(gen: 1)))
        _ = await eventually { @MainActor in rig.posts(rig.b) >= 1 }
        #expect(rig.posts(rig.b) >= 1)
    }

    /// Migration: the old global consent counts only for the server saved at the upgrade.
    @Test(.timeLimit(.minutes(2))) func theOldGlobalConsentCarriesOverOnlyToTheServerSavedAtUpgrade() async {
        let rig = Rig()
        defer { rig.finish() }
        let sA = rig.settings(rig.a)
        sA.save(to: rig.defaults)
        rig.defaults.set(LocalAISettings.currentServerConsentVersion, forKey: LocalAISettings.serverConsentVersionKey)
        LocalAISettings.migrateServerConsent(in: rig.defaults)
        #expect(LocalAISettings.hasServerConsent(for: rig.a.baseURL, in: rig.defaults), "the saved server keeps its consent")
        #expect(!LocalAISettings.hasServerConsent(for: rig.b.baseURL, in: rig.defaults), "another server was never confirmed")
        let sB = await rig.switchAddress(to: rig.b, from: sA)
        let decision = await rig.editExpectingNoSend()
        #expect(decision == .forwarded, "the edit for B must reach the scheduler, whose gate holds it: got \(String(describing: decision))")
        #expect(rig.posts(rig.b) == 0, "\(rig.posts(rig.b)) POST(s) reached a server nobody confirmed")
        #expect(rig.asked.count == 1)
        await rig.holdOneMoreDebounce()
        #expect(rig.posts(rig.b) == 0, "after one more debounce: \(rig.posts(rig.b)) POST(s) reached a server nobody confirmed")
        #expect(sB.baseURL == rig.b.baseURL)
    }

    /// The saved address at upgrade and the later one differ only by case or the default port: same
    /// server, so the carried-over consent holds with no re-ask.
    @Test func migrationNormalizesCaseAndDefaultPortOfTheSavedAddress() {
        let (defaults, suite) = TestDefaults.make("cedric-tests-")
        defer { TestDefaults.remove(suite) }
        let legacy = LocalAISettings(enabled: true, backend: .custom, baseURL: URL(string: "https://Host")!, model: "m",
                                     minInterval: 90, pauseDelay: 5, timeout: 30, minIdle: 0, automaticChecks: true)
        legacy.save(to: defaults)
        defaults.set(LocalAISettings.currentServerConsentVersion, forKey: LocalAISettings.serverConsentVersionKey)
        LocalAISettings.migrateServerConsent(in: defaults)
        #expect(LocalAISettings.hasServerConsent(for: URL(string: "https://host:443/v1")!, in: defaults))
        #expect(LocalAISettings.hasServerConsent(for: URL(string: "HTTPS://HOST/v1/x")!, in: defaults))
        #expect(!LocalAISettings.hasServerConsent(for: URL(string: "https://host:8443/v1")!, in: defaults), "another port is another server")
        #expect(!LocalAISettings.hasServerConsent(for: URL(string: "http://host/v1")!, in: defaults), "another scheme is another server")
    }

    /// The same, through the bridge: consent saved for `http://LOCALHOST:port`, the address later reads
    /// `http://localhost:port/v1`; no re-ask and the automatic check is sent.
    @Test(.timeLimit(.minutes(1))) func aCarriedOverConsentHoldsWhenTheAddressDiffersOnlyByCase() async {
        let rig = Rig()
        defer { rig.finish() }
        let port = rig.a.port
        let atUpgrade = LocalAISettings(enabled: true, backend: .custom, baseURL: URL(string: "http://LOCALHOST:\(port)")!,
                                        model: "m", minInterval: 90, pauseDelay: 5, timeout: 30, minIdle: 0, automaticChecks: true)
        atUpgrade.save(to: rig.defaults)
        rig.defaults.set(LocalAISettings.currentServerConsentVersion, forKey: LocalAISettings.serverConsentVersionKey)
        let later = LocalAISettings(enabled: true, backend: .custom, baseURL: URL(string: "http://localhost:\(port)/v1")!,
                                    model: "m", minInterval: 90, pauseDelay: 5, timeout: 30, minIdle: 0, automaticChecks: true)
        LocalAISettings.migrateServerConsent(in: rig.defaults)   // the upgrade runs while the old address is saved
        later.save(to: rig.defaults)
        await rig.bridge.apply(later)
        await rig.edit()
        #expect(rig.asked.isEmpty, "no re-ask for the same server: \(rig.asked.count)")
        _ = await eventually { @MainActor in rig.posts(rig.a) >= 1 }
        #expect(rig.posts(rig.a) >= 1, "the automatic check is allowed: \(rig.posts(rig.a)) POST(s)")
    }

    /// GUARD: engines without a server need no consent.
    @Test func anOnDeviceEngineNeedsNoConsent() async {
        let rig = Rig()
        defer { rig.finish() }
        var s = rig.settings(rig.a)
        s.backend = .apple
        await rig.bridge.apply(s)
        #expect(rig.asked.isEmpty)
    }
}
