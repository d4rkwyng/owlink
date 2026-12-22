import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// G70-1: every AUTOMATIC send asks for consent to the server it is about to POST to, at the last moment and from the
/// consent record itself, not from a flag some other part of the app keeps (a flag can be stale while the address moves).
/// A send the user asked for is never held.
@MainActor
@Suite(.serialized) struct AutomaticConsentLiveTests {
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        func hit() { lock.withLock { n += 1 } }
        var count: Int { lock.withLock { n } }
    }

    private func server() -> StubServer {
        let s = StubServer()
        s.route("/v1/chat/completions") { _, _ in
            .init(body: try! JSONSerialization.data(withJSONObject: chatCompletion(#"{"issues":[]}"#)))
        }
        return s
    }
    private func posts(_ s: StubServer) -> Int { s.recorded.filter { $0.path == "/v1/chat/completions" }.count }
    private func engine(_ s: StubServer) -> ServerChatEngine {
        ServerChatEngine(client: LocalModelClient(baseURL: s.baseURL, session: s.session).withoutRealDeadline(), model: "m", kind: .lmStudio)
    }
    private let prose = "This are a sentence with a mistake in it."

    // (a) grammar: the pass's own gate still says yes (stale), the server it would POST to is not confirmed.
    @Test(.timeLimit(.minutes(1))) func anAutomaticGrammarPassToAnUnconfirmedServerSendsNothing() async throws {
        let b = server()
        let r = try await AIGrammar.check(prose, engine: engine(b), sendAllowed: { true }, consent: SendGate.Consent { _ in false })
        #expect(r.isEmpty)
        #expect(posts(b) == 0, "\(posts(b)) POST(s) reached an unconfirmed server")
    }

    // (c) guard: the same pass to a confirmed server goes out.
    @Test(.timeLimit(.minutes(1))) func anAutomaticGrammarPassToAConfirmedServerStillSends() async throws {
        let a = server()
        _ = try await AIGrammar.check(prose, engine: engine(a), sendAllowed: { true }, consent: SendGate.Consent { _ in true })
        #expect(posts(a) == 1, "\(posts(a)) POST(s)")
    }

    // The client's own look, right before the POST (any automatic request, hints included).
    @Test(.timeLimit(.minutes(1))) func theClientDoesNotPostAnAutomaticRequestToAnUnconfirmedServer() async throws {
        let b = server()
        let client = LocalModelClient(baseURL: b.baseURL, session: b.session).withoutRealDeadline()
        do {
            _ = try await SendGate.$consent.withValue(SendGate.Consent { _ in false }) {
                try await client.chat(model: "m", messages: [ChatMessage(role: "user", content: "hi")], maxTokens: 10)
            }
            Issue.record("the request was sent")
        } catch LocalAIError.cancelled {}
        #expect(posts(b) == 0, "\(posts(b)) POST(s) reached an unconfirmed server")
    }

    @Test(.timeLimit(.minutes(1)), .userAsked) func aRequestTheUserAskedForIsNotHeld() async throws {
        let b = server()
        let client = LocalModelClient(baseURL: b.baseURL, session: b.session).withoutRealDeadline()
        _ = try await client.chat(model: "m", messages: [ChatMessage(role: "user", content: "hi")], maxTokens: 10)
        #expect(posts(b) == 1)
    }

    // (b) hints: the bridge's consent flag is true (stale: the record was cleared with no event), the hint to the server must not go.
    @MainActor final class Rig {
        let clock = FakeClock(), power = FakePower(), send = AutomaticSend()
        let a = StubServer()
        let suite: String
        let defaults: UserDefaults
        let bridge: LocalAIOwlBridge
        var gen = 0
        /// Seconds the client's consent look takes off the main thread (a loaded runner); 0 = none.
        let consentDelay = Box(0.0)
        init() {
            (defaults, suite) = TestDefaults.make("cedric-tests-")
            a.route("/v1/chat/completions") { _, _ in
                .init(body: try! JSONSerialization.data(withJSONObject: chatCompletion(#"{"hints":[]}"#)))
            }
            let (a, clock, suite, delay) = (self.a, self.clock, self.suite, self.consentDelay)
            bridge = LocalAIOwlBridge(
                registry: OwlProviderRegistry(), automaticSend: send, clock: clock, power: power,
                makeProvider: { _ in
                    LocalModelHintProvider(client: LocalModelClient(baseURL: a.baseURL, session: a.session).withoutRealDeadline(), model: "m", clock: clock)
                },
                serverConsent: {
                    if !Thread.isMainThread, delay.value > 0 { Thread.sleep(forTimeInterval: delay.value) }
                    return LocalAISettings.hasServerConsent(for: $0.baseURL, in: TestDefaults.defaults(suite))
                })
            let send = self.send, bridge = self.bridge
            bridge.onStateChange = { send.setAutomaticOn(bridge.sendsAutomatically) }
        }
        var settings: LocalAISettings {
            LocalAISettings(enabled: true, backend: .custom, baseURL: a.baseURL, model: "m", minInterval: 90,
                            pauseDelay: 5, timeout: 30, minIdle: 0, automaticChecks: true)
        }
        func posts() -> Int { a.recorded.filter { $0.path == "/v1/chat/completions" }.count }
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

    @Test(.timeLimit(.minutes(2))) func aHintToAServerWhoseConsentWasClearedSendsNothingEvenWithAStaleFlag() async {
        let rig = Rig()
        defer { rig.finish() }
        rig.settings.save(to: rig.defaults)
        LocalAISettings.recordServerConsent(in: rig.defaults, for: rig.a.baseURL)
        await rig.bridge.apply(rig.settings)
        await rig.edit()
        let before = rig.posts()
        #expect(before >= 1, "guard: with consent, the automatic hint goes to the server (\(before))")
        // That check's outcome is recorded, so a later change of `lastCheck` is the next check's.
        let bridge = rig.bridge
        _ = await eventually(seconds: 30, observed: { "the guard's check never recorded an outcome" }) {
            await MainActor.run { bridge.lastCheck != nil }
        }
        let guardCheck = rig.bridge.lastCheck?.date
        // The record is cleared with no event: the bridge's own flag still says yes.
        rig.defaults.set([String](), forKey: LocalAISettings.serverConsentDestinationsKey)
        // The stale flag lets the bridge pass the edit on; the client's last look at the record must stop the POST.
        let decision = await rig.editExpectingNoSend()
        #expect(decision == .forwarded, "the stale flag passes the edit on to the scheduler: got \(String(describing: decision))")
        #expect(rig.posts() == before, "a hint was sent to a server the record no longer confirms: \(rig.posts() - before) more POST(s)")
        await rig.holdOneMoreDebounce()
        #expect(rig.posts() == before, "after one more debounce, a hint was sent to a server the record no longer confirms: \(rig.posts() - before) more POST(s)")
        // Not vacuous: the stale flag's request ran to its end without a POST (the client's consent look threw, so no
        // hints), it did not merely time out on the test clock before reaching that look (r1213-09, Grok).
        _ = await eventually(seconds: 30, observed: { "the stale flag's check never recorded an outcome" }) {
            await MainActor.run { bridge.lastCheck?.date != guardCheck }
        }
        #expect(rig.bridge.lastCheck?.outcome == .delivered(count: 0),
                "the stale flag's request must end at the client's consent look, got \(String(describing: rig.bridge.lastCheck?.outcome))")
    }

    /// flake-30 / flake-consent-01 (:142 `.timedOut`): the client's consent look can be slow on a loaded runner (held 2 s here).
    /// The rig's clock must wait for the request to settle, not fire its 30 s timeout over it: the stale flag's request must
    /// end AT the consent look (`.delivered(count: 0)`), never `.timedOut`, and nothing is sent.
    @Test(.timeLimit(.minutes(2))) func aSlowConsentLookEndsTheRequestNotTheClock_FIX() async {
        let rig = Rig()
        defer { rig.finish() }
        rig.settings.save(to: rig.defaults)
        LocalAISettings.recordServerConsent(in: rig.defaults, for: rig.a.baseURL)
        await rig.bridge.apply(rig.settings)
        rig.defaults.set([String](), forKey: LocalAISettings.serverConsentDestinationsKey)
        rig.consentDelay.mutate { $0 = 2 }
        let decision = await rig.editExpectingNoSend()
        #expect(decision == .forwarded, "the stale flag passes the edit on: got \(String(describing: decision))")
        let bridge = rig.bridge
        let recorded = await eventually(seconds: 30, observed: { "the stale flag's check never recorded an outcome" }) {
            await MainActor.run { bridge.lastCheck != nil }
        }
        #expect(recorded)
        #expect(rig.bridge.lastCheck?.outcome == .delivered(count: 0),
                "the request must end at the consent look, got \(String(describing: rig.bridge.lastCheck?.outcome))")
        #expect(rig.posts() == 0, "a hint was sent to a server the record no longer confirms")
    }

    // A host move while an engine for the OLD server is still being made (its model discovery is held). The held engine
    // must never send, and the new, unconfirmed server must not be sent to either.
    /// Holds one caller until `open()`; no sleeping, the test decides when the held step may go on.
    private final class Hold: @unchecked Sendable {
        private let lock = NSLock()
        private var entered = false, opened = false
        private var waiter: CheckedContinuation<Void, Never>?
        var isHeld: Bool { lock.withLock { entered && !opened } }
        func wait() async {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                lock.lock()
                entered = true
                if opened { lock.unlock(); c.resume() } else { waiter = c; lock.unlock() }
            }
        }
        func open() {
            lock.lock(); opened = true
            let w = waiter; waiter = nil
            lock.unlock()
            w?.resume()
        }
    }

    /// Server A (confirmed) and B (not). `holdA`: making A's engine waits on `hold`, as its model discovery would.
    private func moveRig(holdA: Bool) -> (bridge: LocalAIOwlBridge, a: StubServer, b: StubServer, hold: Hold, defaults: UserDefaults, suite: String, clock: FakeClock) {
        let (defaults, suite) = TestDefaults.make("cedric-tests-")
        let a = StubServer(), b = StubServer(), hold = Hold(), clock = FakeClock()
        for s in [a, b] {
            s.route("/v1/chat/completions") { _, _ in
                .init(body: try! JSONSerialization.data(withJSONObject: chatCompletion(#"{"hints":[]}"#)))
            }
        }
        let aURL = a.baseURL
        let bridge = LocalAIOwlBridge(
            registry: OwlProviderRegistry(), automaticSend: AutomaticSend(), clock: clock, power: FakePower(),
            makeProvider: { s in
                if holdA, s.baseURL == aURL { await hold.wait() }
                let (url, session) = s.baseURL == aURL ? (a.baseURL, a.session) : (b.baseURL, b.session)
                return LocalModelHintProvider(client: LocalModelClient(baseURL: url, session: session).withoutRealDeadline(), model: "m", clock: clock)
            },
            serverConsent: { LocalAISettings.hasServerConsent(for: $0.baseURL, in: TestDefaults.defaults(suite)) })
        return (bridge, a, b, hold, defaults, suite, clock)
    }
    private func settings(_ url: URL) -> LocalAISettings {
        LocalAISettings(enabled: true, backend: .custom, baseURL: url, model: "m", minInterval: 90,
                        pauseDelay: 5, timeout: 30, minIdle: 0, automaticChecks: true)
    }
    private func edit(_ r: (bridge: LocalAIOwlBridge, a: StubServer, b: StubServer, hold: Hold, defaults: UserDefaults, suite: String, clock: FakeClock)) async {
        await r.bridge.contextChanged(context(gen: 1, doc: UUID()))
        let clock = r.clock
        // Positive signals, one clock step at a time (see advanceTheEditToSettled): never a fixed sleep.
        await advanceTheEditToSettled(r.bridge, clock: clock)
    }

    @Test(.timeLimit(.minutes(2))) func aHostMoveDuringAnAutomaticPassSendsToNeitherHost() async {
        let r = moveRig(holdA: true)
        defer { TestDefaults.remove(r.suite) }
        LocalAISettings.recordServerConsent(in: r.defaults, for: r.a.baseURL)   // A confirmed, B not
        let sa = settings(r.a.baseURL), sb = settings(r.b.baseURL)
        let hold = r.hold, bridge = r.bridge
        let applyA = Task { @MainActor in await bridge.apply(sa) }               // held while A's engine is made
        #expect(await eventually { hold.isHeld }, "A's engine was never made")
        // The settings move to B the way the app commits them: save, note, queue the engine switch.
        let runner = LatestOnlyRunner<LocalAISettings> { await bridge.apply($0) }
        bridge.commitSettings(sb, save: { $0.save(to: r.defaults) }, runner: runner)
        await runner.idle()
        hold.open()                                                              // A's step ends; B's engine is the newest
        await applyA.value
        let decision = await noSendEdit(bridge) { await edit(r) }
        #expect(decision == .forwarded, "the edit must reach B's scheduler, whose gate holds it: got \(String(describing: decision))")
        #expect(r.b.recorded.filter { $0.path == "/v1/chat/completions" }.isEmpty, "\(posts(r.b)) POST(s) reached the unconfirmed server B")
        #expect(posts(r.a) == 0, "\(posts(r.a)) POST(s) reached A after the settings moved to B")
        await noSendHold(bridge, clock: r.clock)
        #expect(r.b.recorded.filter { $0.path == "/v1/chat/completions" }.isEmpty, "after one more debounce: \(posts(r.b)) POST(s) reached the unconfirmed server B")
        #expect(posts(r.a) == 0, "after one more debounce: \(posts(r.a)) POST(s) reached A after the settings moved to B")
    }

    @Test(.timeLimit(.minutes(1))) func guardWithoutAHostMoveTheSamePassSendsToA() async {
        let r = moveRig(holdA: true)
        defer { TestDefaults.remove(r.suite) }
        LocalAISettings.recordServerConsent(in: r.defaults, for: r.a.baseURL)
        let sa = settings(r.a.baseURL)
        let hold = r.hold, bridge = r.bridge
        let applyA = Task { @MainActor in await bridge.apply(sa) }
        #expect(await eventually { hold.isHeld }, "A's engine was never made")
        hold.open()
        await applyA.value
        await edit(r)
        #expect(posts(r.a) >= 1, "guard: with no move the automatic hint goes to the confirmed server A (\(posts(r.a)))")
        #expect(posts(r.b) == 0)
    }
}

/// G70-2: the Ask gate's starting settings are read BEFORE the engine is built (building waits on the server's model
/// list); a server saved during that wait must be seen by the gate, not become its baseline.
@Suite struct AskGateStartedBeforeEngineTests {
    private func settings(_ port: Int) -> LocalAISettings {
        LocalAISettings(enabled: true, backend: .custom, baseURL: URL(string: "http://studio.local:\(port)/v1")!, model: "m")
    }

    @Test func theTurnStartsWithTheSettingsReadBeforeTheEngineWasMade() async {
        let saved = Box<LocalAISettings?>(settings(1234))
        let (engine, started) = await OwlAskTurnGate.makeEngine(settings: { saved.value }) {
            saved.mutate { $0 = settings(4321) }   // the user saves another server while the engine is made
            return "engine"
        }
        #expect(engine == "engine")
        #expect(started?.baseURL.port == 1234, "the baseline was read after the engine: \(String(describing: started?.baseURL.port))")
        let gate = OwlAskTurnGate.forAsk(started: started!, askAllowed: { true }, current: { saved.value }, hasConsent: { _ in false })
        #expect(gate.stopReason() != nil, "the gate did not see the server move during the engine's creation")
    }

    @Test func withoutAMoveTheGateAllowsTheTurn() async {
        let saved = Box<LocalAISettings?>(settings(1234))
        let (_, started) = await OwlAskTurnGate.makeEngine(settings: { saved.value }) { "engine" }
        let gate = OwlAskTurnGate.forAsk(started: started!, askAllowed: { true }, current: { saved.value }, hasConsent: { _ in false })
        #expect(gate.stopReason() == nil)
    }
}
