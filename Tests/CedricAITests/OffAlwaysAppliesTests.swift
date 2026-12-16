import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// astra-298 (privacy): "off" always works. With text in the Custom address field that does not
/// parse, every change that only REDUCES sending (AI off, Check automatically off, a longer
/// interval) is applied and saved, and the saved address stays. A change that turns sending on or
/// changes the target (backend, address, model) still needs a valid address and is rejected.
@MainActor
@Suite(.serialized) struct OffAlwaysAppliesTests {
    static let bad = "https://api.openai.com/v1"

    @MainActor final class Rig {
        let clock = FakeClock()
        let power = FakePower()
        let send = AutomaticSend()
        let server = StubServer()
        let bridge: LocalAIOwlBridge
        /// What is saved (what `AIStore` would hold).
        var saved: LocalAISettings

        var posts: Int { server.recorded.filter { $0.path == "/v1/chat/completions" }.count }

        /// `sleepGate`: the scheduler's timers register on the test clock only once it opens (an event held back).
        init(sleepGate: SleepGate? = nil) {
            let clock = self.clock
            server.route("/v1/chat/completions") { _, _ in
                .init(body: try! JSONSerialization.data(withJSONObject: chatCompletion(#"{"hints":[]}"#)))
            }
            let client = LocalModelClient(baseURL: server.baseURL, session: server.session).withoutRealDeadline()
            let provider = LocalModelHintProvider(client: client, model: "m", clock: clock)
            let bridgeClock: any OwlClock = sleepGate.map { GatedSleepClock(inner: clock, gate: $0) } ?? clock
            bridge = LocalAIOwlBridge(registry: OwlProviderRegistry(), automaticSend: send, clock: bridgeClock, power: power,
                                      makeProvider: { _ in provider },
                                      serverConsent: { _ in true })
            let send = self.send, bridge = self.bridge
            bridge.onStateChange = { send.setAutomaticOn(bridge.sendsAutomatically) }
            saved = LocalAISettings(enabled: true, backend: .custom, baseURL: server.baseURL, model: "m",
                                    minInterval: 90, pauseDelay: 5, timeout: 30, minIdle: 0, automaticChecks: true)
        }

        func start() async { await bridge.apply(saved) }

        /// The Settings pane's `changed`: read the controls, adopt and apply what the result says.
        func change(_ edit: (inout LocalAISettings.ControlDraft) -> Void, address: String = OffAlwaysAppliesTests.bad)
            async -> LocalAISettings.ControlRead {
            var d = LocalAISettings.ControlDraft(enabled: saved.enabled, backend: saved.backend, addressText: address,
                                                 model: saved.model, minInterval: saved.minInterval,
                                                 automaticChecks: saved.automaticChecks)
            edit(&d)
            let r = saved.readControls(d)
            switch r {
            case .apply(let next), .reduce(let next):
                let before = saved
                saved = next
                if saved != before { await bridge.apply(saved) }
            case .invalidAddress: break
            }
            return r
        }

        /// The next automatic trigger: the document is edited, the pause passes, the minimum interval passes.
        func edit() async {
            await bridge.contextChanged(context(gen: 1))
            let clock = self.clock
            // Positive signals, one clock step at a time (see advanceTheEditToSettled): never a fixed sleep.
            await advanceTheEditToSettled(bridge, clock: clock)
        }

        /// `edit()` for a test that asserts NOTHING was sent. It first waits (recorded, bounded) until the
        /// bridge has decided this edit, and returns that decision, so "0 posts" can only be read after the
        /// bridge declined it: a send task that has not run yet cannot make the assertion pass (r1213-04).
        func editExpectingNoSend() async -> LocalAIOwlBridge.DebugContextDecision? {
            let before = bridge.debugContextDecisions.count
            await edit()
            let bridge = self.bridge
            let decided = await eventually(seconds: 30, observed: { "the bridge never decided the edit" }) {
                await MainActor.run { bridge.debugContextDecisions.count > before }
            }
            return decided ? bridge.debugContextDecisions[before] : nil
        }

        /// An edit that stays pending: wait (recorded, bounded) until the bridge FORWARDED it and the scheduler's
        /// timer is armed on the test clock, without moving the clock.
        func editAndArm(gen: Int, doc: UUID) async {
            let bridge = self.bridge, clock = self.clock
            let before = bridge.debugContextDecisions.count
            await bridge.contextChanged(context(gen: gen, doc: doc))
            _ = await eventually(seconds: 30, observed: { "the edit was not forwarded and armed" }) {
                await MainActor.run { bridge.debugContextDecisions.count > before && bridge.debugContextDecisions[before] == .forwarded }
                    && clock.pendingSleepers >= 1
            }
        }

        /// After the bridge declined an edit: hold the rig for one more full debounce interval (the test clock
        /// moves past pauseDelay and minInterval), so a send scheduled AFTER the decision still reaches the
        /// server before the caller re-asserts 0 posts. After each step it waits for the positive signal
        /// `debugNothingPending` (no timer armed and no request in flight in the running scheduler or any torn-down
        /// one still alive), not a fixed sleep: a timer that fires is still "armed" until it reaches the gate, and
        /// a request it starts is "in flight" until it finished (its POST already recorded). A timeout records an
        /// issue, so a send that never settles FAILS the test (r1213-06, Copilot on r1213-04).
        func holdOneMoreDebounce(fileID: String = #fileID, line: Int = #line) async {
            let bridge = self.bridge
            for step in 1...3 {
                clock.advance(100)
                _ = await eventually(seconds: 30, observed: { "hold step \(step) from \(fileID):\(line): \(await bridge.debugPendingSummary())" }) {
                    await bridge.debugNothingPending()
                }
            }
        }
    }

    /// GUARD: the rig sends when nothing was turned off (a rig that never sends proves nothing).
    @Test(.timeLimit(.minutes(2))) func theRigSendsAutomaticallyWhenNothingIsTurnedOff() async {
        let rig = Rig()
        await rig.start()
        await rig.edit()
        let sent = await eventually(seconds: 30, observed: { "posts \(await rig.posts)" }) { await rig.posts >= 1 }
        #expect(sent, "automatic checks on, valid saved address: the edit must reach the server")
    }

    /// flake-30 / flake-consent-01 / flake-offalways-01: the rig's clock must not move while the request is in flight.
    /// A slow answer (2 s real time, as on a loaded runner) used to be cut off by the request's own 30 s timeout
    /// sleeper, which the old `edit()` fired by advancing the fake clock 3 x 100 s after 60 ms pauses. The request must
    /// run to its end: `.delivered`, never `.timedOut`.
    @Test(.timeLimit(.minutes(2))) func aSlowRequestIsNotTimedOutByTheRigsClock_FIX() async {
        let rig = Rig()
        rig.server.json("/v1/chat/completions", chatCompletion(#"{"hints":[]}"#), delay: 2)
        await rig.start()
        await rig.edit()
        let bridge = rig.bridge
        let recorded = await eventually(seconds: 30, observed: { "the check never recorded an outcome" }) {
            await MainActor.run { bridge.lastCheck != nil }
        }
        #expect(recorded)
        #expect(rig.bridge.lastCheck?.outcome == .delivered(count: 0),
                "the slow request must run to its end on the test clock, got \(String(describing: rig.bridge.lastCheck?.outcome))")
        #expect(rig.posts == 1, "posts \(rig.posts)")
    }

    /// flake-offalways-01 (lost wakeup): the scheduler's debounce timer has not gone to sleep on the test clock yet (here held
    /// back until the gate opens, 4 s in, long after the old `edit()` had moved the clock three times and returned). A clock
    /// step before the sleeper exists wakes nothing and the send never starts: "eventually timed out after 30 s: posts 0".
    /// `edit()` must wait for the sleeper (a positive signal), then move the clock.
    @Test(.timeLimit(.minutes(2))) func aTimerThatSleepsLateStillSends_FIX() async {
        let gate = SleepGate()
        let rig = Rig(sleepGate: gate)
        await rig.start()
        let opener = Task { try? await Task.sleep(nanoseconds: 4_000_000_000); gate.open() }
        defer { gate.open(); opener.cancel() }
        await rig.edit()
        let sent = await eventually(seconds: 30, observed: { "posts \(await rig.posts)" }) { await rig.posts >= 1 }
        #expect(sent, "the sleeper registered late; the edit must still reach the server")
    }

    /// FIX: Check automatically turned off with an unparsable address typed in.
    @Test(.timeLimit(.minutes(2))) func automaticChecksOffAppliesWithAnInvalidAddress() async {
        let rig = Rig()
        await rig.start()
        let url = rig.saved.baseURL
        _ = await rig.change { $0.automaticChecks = false }
        #expect(rig.saved.automaticChecks == false, "the saved setting must read off")
        #expect(rig.saved.enabled && rig.saved.backend == .custom && rig.saved.baseURL == url, "the saved address stays")
        #expect(rig.bridge.isAutomatic == false)
        let decision = await rig.editExpectingNoSend()
        #expect(decision == .declined, "automatic checks off: the bridge must decline the edit, got \(String(describing: decision))")
        #expect(rig.posts == 0, "automatic checks off: \(rig.posts) POST(s) reached the server")
        await rig.holdOneMoreDebounce()
        #expect(rig.posts == 0, "automatic checks off, after one more debounce: \(rig.posts) POST(s) reached the server")
    }

    /// GUARD: the master switch off already applied with an invalid address (kept).
    @Test(.timeLimit(.minutes(2))) func aiOffAppliesWithAnInvalidAddress() async {
        let rig = Rig()
        await rig.start()
        let url = rig.saved.baseURL
        _ = await rig.change { $0.enabled = false }
        #expect(rig.saved.enabled == false)
        #expect(rig.saved.backend == .custom && rig.saved.baseURL == url, "the saved address stays")
        #expect(rig.bridge.isActive == false)
        let decision = await rig.editExpectingNoSend()
        #expect(decision == .declined, "AI off: the bridge must decline the edit, got \(String(describing: decision))")
        #expect(rig.posts == 0, "AI off: \(rig.posts) POST(s) reached the server")
        await rig.holdOneMoreDebounce()
        #expect(rig.posts == 0, "AI off, after one more debounce: \(rig.posts) POST(s) reached the server")
    }

    /// FIX: a longer interval only reduces sending; it applies with an invalid address.
    @Test(.timeLimit(.minutes(1))) func aLongerIntervalAppliesWithAnInvalidAddress() async {
        let rig = Rig()
        await rig.start()
        let url = rig.saved.baseURL
        _ = await rig.change { $0.minInterval = 300 }
        #expect(rig.saved.minInterval == 300, "the saved interval must read 300")
        #expect(rig.saved.baseURL == url && rig.saved.enabled && rig.saved.automaticChecks)
    }

    /// FIX: AI off and automatic off together (a stale draft) both apply.
    @Test(.timeLimit(.minutes(2))) func bothOffSwitchesApplyTogetherWithAnInvalidAddress() async {
        let rig = Rig()
        await rig.start()
        _ = await rig.change { $0.enabled = false; $0.automaticChecks = false }
        #expect(rig.saved.enabled == false && rig.saved.automaticChecks == false)
        let decision = await rig.editExpectingNoSend()
        #expect(decision == .declined, "both off: the bridge must decline the edit, got \(String(describing: decision))")
        #expect(rig.posts == 0)
        await rig.holdOneMoreDebounce()
        #expect(rig.posts == 0, "both off, after one more debounce: \(rig.posts) POST(s) reached the server")
    }

    /// An armed send must not survive turning the setting off: arm a send with everything on, turn `off`, let the
    /// whole debounce and minimum interval pass, expect nothing sent; then the control on the same rig: turn it back on,
    /// edit again, and require a send (so the zero above was not a rig that never sends).
    private func offStopsAnArmedSend(off: (inout LocalAISettings.ControlDraft) -> Void,
                                     on: (inout LocalAISettings.ControlDraft) -> Void) async {
        let rig = Rig()
        await rig.start()
        let doc = UUID()
        await rig.editAndArm(gen: 1, doc: doc)
        _ = await rig.change(off)
        await rig.holdOneMoreDebounce()
        #expect(rig.posts == 0, "turned off while a send was armed: \(rig.posts) POST(s) reached the server")
        _ = await rig.change(on, address: rig.saved.baseURL.absoluteString)
        await rig.editAndArm(gen: 2, doc: doc)
        await advanceTheEditToSettled(rig.bridge, clock: rig.clock)
        let sent = await eventually(seconds: 30, observed: { "posts \(await rig.posts)" }) { await rig.posts >= 1 }
        #expect(sent, "control: turned back on, the next edit must reach the server")
    }

    /// GUARD: Check automatically turned off while a send is armed.
    @Test(.timeLimit(.minutes(2))) func automaticChecksOffCancelsAnArmedSend() async {
        await offStopsAnArmedSend(off: { $0.automaticChecks = false }, on: { $0.automaticChecks = true })
    }

    /// GUARD: AI turned off while a send is armed.
    @Test(.timeLimit(.minutes(2))) func aiOffCancelsAnArmedSend() async {
        await offStopsAnArmedSend(off: { $0.enabled = false }, on: { $0.enabled = true })
    }

    /// GUARD: both turned off while a send is armed.
    @Test(.timeLimit(.minutes(2))) func bothOffCancelAnArmedSend() async {
        await offStopsAnArmedSend(off: { $0.enabled = false; $0.automaticChecks = false },
                                  on: { $0.enabled = true; $0.automaticChecks = true })
    }

    /// GUARD: turning sending ON still needs a valid address.
    @Test(.timeLimit(.minutes(1))) func turningSendingOnWithAnInvalidAddressIsRejected() async {
        var off = LocalAISettings(enabled: true, backend: .custom, baseURL: URL(string: "http://192.168.1.20:1234/v1")!,
                                  model: "m", minInterval: 90, automaticChecks: false)
        let draftOn = LocalAISettings.ControlDraft(enabled: true, backend: .custom, addressText: Self.bad, model: "m",
                                                   minInterval: 90, automaticChecks: true)
        #expect(off.readControls(draftOn) == .invalidAddress, "automatic checks on")
        off.enabled = false
        let draftEnable = LocalAISettings.ControlDraft(enabled: true, backend: .custom, addressText: Self.bad, model: "m",
                                                       minInterval: 90, automaticChecks: false)
        #expect(off.readControls(draftEnable) == .invalidAddress, "AI on")
        let shorter = LocalAISettings.ControlDraft(enabled: false, backend: .custom, addressText: Self.bad, model: "m",
                                                   minInterval: 30, automaticChecks: false)
        #expect(off.readControls(shorter) == .invalidAddress, "a shorter interval")
    }

    /// GUARD: a backend, model or address change with an invalid address is rejected, and the saved
    /// settings are untouched, even while the same draft turns something off.
    @Test(.timeLimit(.minutes(1))) func aTargetChangeWithAnInvalidAddressIsRejected() async {
        let rig = Rig()
        await rig.start()
        let before = rig.saved
        let backend = await rig.change { $0.backend = .ollama; $0.addressText = "x" }
        // Leaving Custom: the address field is the preset's, so this one is valid by design (unchanged rule).
        if case .apply(let n) = backend { #expect(n.backend == .ollama) } else { Issue.record("leaving Custom applies") }
        rig.saved = before
        let model = await rig.change { $0.model = "other" }
        #expect(model == .invalidAddress)
        let other = LocalAISettings(enabled: true, backend: .lmStudio, model: "m", minInterval: 90, automaticChecks: true)
        let toCustom = LocalAISettings.ControlDraft(enabled: true, backend: .custom, addressText: Self.bad, model: "m",
                                                    minInterval: 90, automaticChecks: true)
        #expect(other.readControls(toCustom) == .invalidAddress, "backend change to Custom")
        let toCustomAndOff = LocalAISettings.ControlDraft(enabled: true, backend: .custom, addressText: Self.bad, model: "m",
                                                          minInterval: 90, automaticChecks: false)
        // The same draft also turns automatic checks off: that reduction applies, the backend does not move.
        guard case .reduce(let kept) = other.readControls(toCustomAndOff) else {
            Issue.record("the off in a draft that also changes the backend still applies")
            return
        }
        #expect(kept.backend == .lmStudio && kept.automaticChecks == false && kept.baseURL == other.baseURL)
    }

    /// GUARD: an off with a bad address leaves the saved address, model and backend as they were.
    @Test(.timeLimit(.minutes(1))) func anOffKeepsTheSavedAddressModelAndBackend() async {
        let rig = Rig()
        await rig.start()
        let before = rig.saved
        _ = await rig.change { $0.automaticChecks = false; $0.model = "other" }
        #expect(rig.saved.baseURL == before.baseURL && rig.saved.model == before.model && rig.saved.backend == before.backend)
        #expect(rig.saved.pauseDelay == before.pauseDelay && rig.saved.timeout == before.timeout)
    }
}
