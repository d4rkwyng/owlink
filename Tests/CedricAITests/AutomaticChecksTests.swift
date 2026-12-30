import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// "Editor first" on Intel: automatic AI checks are off by default there,
/// and with them off nothing asks the model unless the user does.
@Suite struct AutomaticChecksSettingsTests {
    @Test func offByDefaultOnIntelOnElsewhere() {
        #if arch(x86_64)
        #expect(LocalAISettings.defaultAutomaticChecks == false)
        #else
        #expect(LocalAISettings.defaultAutomaticChecks == true)
        #endif
        #expect(LocalAISettings.default.automaticChecks == LocalAISettings.defaultAutomaticChecks)
    }

    @Test func savedChoiceWinsAndOldSettingsGetTheDefault() throws {
        var s = LocalAISettings(enabled: true, automaticChecks: !LocalAISettings.defaultAutomaticChecks)
        let data = try JSONEncoder().encode(s)
        #expect(try JSONDecoder().decode(LocalAISettings.self, from: data).automaticChecks == !LocalAISettings.defaultAutomaticChecks)
        // Settings saved before the option existed.
        var dict = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        dict["automaticChecks"] = nil
        let old = try JSONSerialization.data(withJSONObject: dict)
        s = try JSONDecoder().decode(LocalAISettings.self, from: old)
        #expect(s.automaticChecks == LocalAISettings.defaultAutomaticChecks)
    }

    @Test func serverDefaultsAndBackendSwitchesKeepAutomaticOff() throws {
        for backend in LocalAISettings.Backend.allCases {
            #expect(LocalAISettings.defaultAutomaticChecks(for: backend) == (backend.usesServer ? false : LocalAISettings.defaultAutomaticChecks))
        }
        var server = LocalAISettings(backend: .ollama)
        #expect(!server.automaticChecks)
        var saved = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(server)) as? [String: Any])
        saved["automaticChecks"] = nil
        let oldServer = try JSONDecoder().decode(LocalAISettings.self, from: JSONSerialization.data(withJSONObject: saved))
        #expect(!oldServer.automaticChecks)

        server = LocalAISettings(automaticChecks: true)
        server.selectBackend(.lmStudio)
        #expect(!server.automaticChecks)
        server.selectBackend(.builtIn)
        #expect(!server.automaticChecks)
    }

    @Test func settingsControlsDoNotCarryTheCheckedBoxOntoAServer() {
        let onDevice = LocalAISettings(automaticChecks: true)
        let switchToServer = LocalAISettings.ControlDraft(enabled: false, backend: .ollama, addressText: "",
                                                          model: nil, minInterval: 90, automaticChecks: true)
        guard case .apply(let server) = onDevice.readControls(switchToServer) else {
            Issue.record("switching to a server should apply")
            return
        }
        #expect(!server.automaticChecks)

        let serverChoice = LocalAISettings(backend: .ollama)
        let deliberateChoice = LocalAISettings.ControlDraft(enabled: false, backend: .ollama, addressText: "",
                                                            model: nil, minInterval: 90, automaticChecks: true)
        guard case .apply(let enabled) = serverChoice.readControls(deliberateChoice) else {
            Issue.record("the unchanged server controls should apply")
            return
        }
        #expect(enabled.automaticChecks)
    }

    @Test func firstUseNoticeRequiresAnUnacknowledgedServerWithAutomaticChecksOn() {
        #expect(LocalAISettings.shouldShowAutomaticServerNotice(backend: .ollama, automaticChecks: true, acknowledged: false))
        #expect(!LocalAISettings.shouldShowAutomaticServerNotice(backend: .builtIn, automaticChecks: true, acknowledged: false))
        #expect(!LocalAISettings.shouldShowAutomaticServerNotice(backend: .custom, automaticChecks: false, acknowledged: false))
        #expect(!LocalAISettings.shouldShowAutomaticServerNotice(backend: .lmStudio, automaticChecks: true, acknowledged: true))
    }

    @Test func unacknowledgedAutomaticServerChecksAreGatedWithoutChangingOtherSettings() {
        for backend in LocalAISettings.Backend.allCases {
            for automatic in [false, true] {
                for acknowledged in [false, true] {
                    let original = LocalAISettings(enabled: true, backend: backend, model: "model",
                                                   automaticChecks: automatic)
                    var expected = original
                    if backend.usesServer && automatic && !acknowledged {
                        expected.automaticChecks = false
                    }
                    #expect(original.applyingServerAutomaticAcknowledgement(acknowledged) == expected)
                    #expect(original.automaticChecks == (automatic && backend != .online))   // never automatic online
                }
            }
        }
    }

    // MARK: Notice version (the wording changed: old approvals no longer count)

    @Test func freshInstallHasNoConsent() {
        let (d, suite) = TestDefaults.make("cedric-ai-test-")
        defer { TestDefaults.remove(suite) }
        #expect(!LocalAISettings.hasCurrentServerConsent(in: d))
    }

    @Test func approvalUnderTheOldBoolIsNotApproval() {
        let (d, suite) = TestDefaults.make("cedric-ai-test-")
        defer { TestDefaults.remove(suite) }
        d.set(true, forKey: LocalAISettings.serverAutomaticChecksAcknowledgedKey)
        #expect(!LocalAISettings.hasCurrentServerConsent(in: d))
        // Gated: automatic checks on a server load as off, other settings kept.
        let saved = LocalAISettings(enabled: true, backend: .ollama, model: "m", automaticChecks: true)
        let loaded = saved.applyingServerAutomaticAcknowledgement(LocalAISettings.hasCurrentServerConsent(in: d))
        #expect(!loaded.automaticChecks)
        #expect(loaded.model == "m" && loaded.enabled)
        #expect(LocalAISettings.shouldShowAutomaticServerNotice(
            backend: .ollama, automaticChecks: true,
            acknowledged: LocalAISettings.hasCurrentServerConsent(in: d)))
    }

    @Test func anOlderStoredVersionIsNotApproval() {
        let (d, suite) = TestDefaults.make("cedric-ai-test-")
        defer { TestDefaults.remove(suite) }
        d.set(LocalAISettings.currentServerConsentVersion - 1, forKey: LocalAISettings.serverConsentVersionKey)
        #expect(!LocalAISettings.hasCurrentServerConsent(in: d))
        d.set("garbage", forKey: LocalAISettings.serverConsentVersionKey)
        #expect(!LocalAISettings.hasCurrentServerConsent(in: d))
    }

    @Test func approvalOfTheCurrentVersionCountsAndRoundTrips() {
        let (d, suite) = TestDefaults.make("cedric-ai-test-")
        defer { TestDefaults.remove(suite) }
        LocalAISettings.recordServerConsent(in: d)
        #expect(d.integer(forKey: LocalAISettings.serverConsentVersionKey) == LocalAISettings.currentServerConsentVersion)
        #expect(LocalAISettings.hasCurrentServerConsent(in: d))
        // A new launch (the same store again) still sees it.
        #expect(LocalAISettings.hasCurrentServerConsent(in: TestDefaults.defaults(suite)))
        let saved = LocalAISettings(enabled: true, backend: .lmStudio, model: "m", automaticChecks: true)
        #expect(saved.applyingServerAutomaticAcknowledgement(true).automaticChecks)
    }

    @Test func theCurrentVersionIsPastTheFirstNotice() {
        #expect(LocalAISettings.currentServerConsentVersion >= 2)
    }

    // MARK: One-time re-consent prompt

    /// An upgraded install: automatic checks on for a server under the old
    /// notice (the old Bool true, the setting on).
    private func upgradedDefaults(backend: LocalAISettings.Backend = .ollama, enabled: Bool = true,
                                  automatic: Bool = true) -> (UserDefaults, String) {
        let (d, suite) = TestDefaults.make("cedric-ai-test-")
        d.set(true, forKey: LocalAISettings.serverAutomaticChecksAcknowledgedKey)
        LocalAISettings(enabled: enabled, backend: backend, model: "m", automaticChecks: automatic).save(to: d)
        return (d, suite)
    }

    @Test func oldBoolWithWouldBeSendsGivesExactlyOnePromptThenNoneAfterNotNow() {
        let (d, suite) = upgradedDefaults()
        defer { TestDefaults.remove(suite) }
        var prompts = 0
        for send in 1...5 {
            if LocalAISettings.reconsentPromptNeeded(in: d) {
                prompts += 1
                #expect(send == 1)
                LocalAISettings.declineReconsent(in: d)   // Not now
            }
        }
        #expect(prompts == 1)
        // Not now: automatic checks are off, the notice is not approved, and
        // the Settings notice still shows on a later explicit toggle.
        #expect(!LocalAISettings.load(from: d).automaticChecks)
        #expect(d.integer(forKey: LocalAISettings.reconsentPromptShownVersionKey) == LocalAISettings.currentServerConsentVersion)
        #expect(!LocalAISettings.hasCurrentServerConsent(in: d))
        #expect(LocalAISettings.shouldShowAutomaticServerNotice(
            backend: .ollama, automaticChecks: true, acknowledged: LocalAISettings.hasCurrentServerConsent(in: d)))
    }

    @Test func promptKeepsAskingUntilAnswered() {
        let (d, suite) = upgradedDefaults()
        defer { TestDefaults.remove(suite) }
        #expect(LocalAISettings.reconsentPromptNeeded(in: d))
        #expect(LocalAISettings.reconsentPromptNeeded(in: d), "no answer recorded yet: still due")
    }

    @Test func afterConfirmNoPromptAndTheSendProceeds() {
        let (d, suite) = upgradedDefaults(backend: .lmStudio)
        defer { TestDefaults.remove(suite) }
        #expect(LocalAISettings.reconsentPromptNeeded(in: d))
        LocalAISettings.recordServerConsent(in: d)   // Confirm
        #expect(!LocalAISettings.reconsentPromptNeeded(in: d))
        let loaded = LocalAISettings.load(from: d)
            .applyingServerAutomaticAcknowledgement(LocalAISettings.hasCurrentServerConsent(in: d))
        #expect(loaded.automaticChecks, "the check is no longer held off")
    }

    /// FIX (astra-577): another setting saved while the notice waits doesn't turn the checks off for good.
    @Test func aSettingSavedWhileTheNoticeWaitsKeepsTheChecks() {
        let (d, suite) = upgradedDefaults()
        defer { TestDefaults.remove(suite) }
        func shown() -> LocalAISettings {
            let s = LocalAISettings.load(from: d)
            return s.applyingServerAutomaticAcknowledgement(LocalAISettings.hasServerConsent(for: s.baseURL, in: d))
        }
        // iPhone and iPad.
        var window = shown()
        LocalAISettings.change(&window, in: d, load: { _ in shown() }) { $0.minInterval = 300 }
        #expect(!window.automaticChecks, "still shown as off")
        #expect(LocalAISettings.reconsentPromptNeeded(in: d), "the notice is still due")
        // The Mac.
        var mac = shown()
        mac.model = "other"
        mac.saveKeepingHeldChecks(to: d)
        #expect(!shown().automaticChecks, "nothing is sent before Confirm")
        LocalAISettings.recordServerConsent(in: d)   // Confirm
        #expect(shown().automaticChecks && shown().minInterval == 300 && shown().model == "other")
        // Once allowed, off is off.
        mac = shown()
        mac.automaticChecks = false
        mac.saveKeepingHeldChecks(to: d)
        #expect(!LocalAISettings.load(from: d).automaticChecks)
    }

    /// GUARD: checks shown as on for a server not confirmed yet (its address was just changed) can be turned off.
    @Test func checksTurnedOffByTheUserStayOff() {
        for mac in [true, false] {
            let (d, suite) = upgradedDefaults()
            defer { TestDefaults.remove(suite) }
            var s = LocalAISettings.load(from: d)
            if mac {
                s.automaticChecks = false
                s.saveKeepingHeldChecks(to: d, turnedOff: true)
            } else {
                LocalAISettings.change(&s, in: d, load: { LocalAISettings.load(from: $0) }) { $0.automaticChecks = false }
            }
            #expect(!LocalAISettings.load(from: d).automaticChecks)
        }
    }

    /// GUARD: Not now stays, and another server doesn't take the setting over.
    @Test func heldChecksStayWithTheirServerAndEndWithNotNow() {
        let (d, suite) = upgradedDefaults()
        defer { TestDefaults.remove(suite) }
        var other = LocalAISettings.load(from: d)
        other.automaticChecks = false
        other.selectBackend(.lmStudio)
        other.saveKeepingHeldChecks(to: d)
        #expect(!LocalAISettings.load(from: d).automaticChecks)
        let (d2, suite2) = upgradedDefaults()
        defer { TestDefaults.remove(suite2) }
        LocalAISettings.declineReconsent(in: d2)
        var s = LocalAISettings.load(from: d2)
        s.minInterval = 300
        s.saveKeepingHeldChecks(to: d2)
        #expect(!LocalAISettings.load(from: d2).automaticChecks)
    }

    @Test func freshInstallNeverSeesThePrompt() {
        let (d, suite) = TestDefaults.make("cedric-ai-test-")
        defer { TestDefaults.remove(suite) }
        #expect(!LocalAISettings.reconsentPromptNeeded(in: d), "nothing saved")
        // A server picked and enabled: automatic checks default off for servers.
        LocalAISettings(enabled: true, backend: .ollama, model: "m").save(to: d)
        #expect(!LocalAISettings.load(from: d).automaticChecks)
        #expect(!LocalAISettings.reconsentPromptNeeded(in: d))
    }

    @Test func noPromptWhenVersionTwoIsStoredOrTheSettingsDontQualify() {
        let (v2, s1) = upgradedDefaults()
        defer { TestDefaults.remove(s1) }
        LocalAISettings.recordServerConsent(in: v2)
        #expect(!LocalAISettings.reconsentPromptNeeded(in: v2))
        let (autoOff, s2) = upgradedDefaults(automatic: false)
        defer { TestDefaults.remove(s2) }
        #expect(!LocalAISettings.reconsentPromptNeeded(in: autoOff), "automatic checks off: nothing would send")
        let (aiOff, s3) = upgradedDefaults(enabled: false)
        defer { TestDefaults.remove(s3) }
        #expect(!LocalAISettings.reconsentPromptNeeded(in: aiOff))
        for backend in [LocalAISettings.Backend.builtIn, .apple] {
            let (d, s) = upgradedDefaults(backend: backend)
            defer { TestDefaults.remove(s) }
            #expect(!LocalAISettings.reconsentPromptNeeded(in: d), "\(backend): not a server")
        }
    }

    @Test func promptShownForAnOlderVersionDoesNotSuppressTheCurrentOne() {
        let (d, suite) = upgradedDefaults()
        defer { TestDefaults.remove(suite) }
        d.set(1, forKey: LocalAISettings.reconsentPromptShownVersionKey)
        #expect(LocalAISettings.reconsentPromptNeeded(in: d))
    }

    @Test func theSharedNoticeWordingIsExactAndThePromptNamesTheSettingsPath() {
        let server = "Ollama at 192.168.1.20"
        #expect(LocalAISettings.consentTitle(server: server) == "Allow automatic checks to send text to Ollama at 192.168.1.20?")
        #expect(LocalAISettings.consentMessage(server: server) == "While automatic checks are on, Cedric will send the text around what you're looking at (up to 8 KB; a short document is sent whole) and the file's name to Ollama at 192.168.1.20 for automatic checks and automatic AI grammar. Such a server must be at a private address (your local network or your Tailscale network), not a public one; a Tailscale address can be a computer outside your home.")
        #expect(LocalAISettings.reconsentNote(settingsPath: "Settings › Cedric").contains("Settings › Cedric"))
        #expect(LocalAISettings.reconsentNote(settingsPath: "Settings › Cedric").contains("under “Check automatically”."))
        let s = LocalAISettings(enabled: true, backend: .custom, baseURL: URL(string: "http://10.0.0.5:1234/v1"))
        #expect(s.consentServerName == "the server at 10.0.0.5")
        #expect(LocalAISettings(backend: .builtIn).consentServerName == nil)
    }
}

@Suite struct ManualSchedulerTests {
    @Test func manualNeverFiresOnItsOwnButChecksWhenAsked() async {
        let clock = FakeClock(), provider = FakeProvider()
        let delivered = Box<[Int]>([])
        let s = OwlScheduler(provider: provider, config: .init(automatic: false), clock: clock, power: FakePower(),
                             sendAllowed: { _ in true },
                             deliver: { ctx, _ in delivered.mutate { $0.append(ctx.editGeneration) } })
        let doc = UUID()
        await s.contextChanged(context(gen: 1, doc: doc))
        await s.setAppActive(false)
        await s.setAppActive(true)
        clock.advance(10_000)
        try? await Task.sleep(nanoseconds: 50_000_000)
        #expect(provider.calls.isEmpty)
        #expect(clock.pendingSleepers == 0)            // no timer armed at all
        // Asked: at once, typing pause and interval notwithstanding.
        #expect(await s.checkNow(context(gen: 2, doc: doc)))
        #expect(await eventually { delivered.value == [2] })
        #expect(await s.checkNow(context(gen: 2, doc: doc)))   // asked again: allowed
        #expect(await eventually { provider.calls == [2, 2] })
        // Never for a large document.
        await s.setLargeDocument(doc, true)
        #expect(await s.checkNow(context(gen: 3, doc: doc)) == false)
        try? await Task.sleep(nanoseconds: 30_000_000)
        #expect(provider.calls == [2, 2])
    }

    /// The provider has answered (it ignores cancellation) and the request is interrupted before
    /// `OwlScheduler.race` hands that answer to `finish`: `finish` must drop it. Held open by `HeldClock`
    /// (the request timer), so the interruption cannot come before or after by luck of timing.
    private func interruptedAfterTheAnswer(_ interrupt: (OwlScheduler, UUID) async -> Void) async {
        let provider = LateAnswerProvider(), clock = HeldClock()
        let delivered = Box(0), outcomes = Box<[OwlScheduler.Outcome]>([])
        let s = OwlScheduler(provider: provider, config: .init(automatic: false), clock: clock, power: FakePower(),
                             onOutcome: { _, o in outcomes.mutate { $0.append(o) } },
                             sendAllowed: { _ in true },
                             deliver: { _, _ in delivered.mutate { $0 += 1 } })
        let doc = UUID()
        #expect(await s.checkNow(context(gen: 1, doc: doc)))
        #expect(await eventually { provider.calls == 1 && clock.sleeps == 1 }, "the request is waiting on its provider and its timer")
        provider.answer()
        #expect(await eventually { provider.returned }, "the provider answered")
        await interrupt(s, doc)
        clock.free()
        #expect(await eventually { outcomes.value.count == 1 }, "the request ended")
        #expect(outcomes.value == [.cancelled], "outcomes: \(outcomes.value)")
        #expect(delivered.value == 0, "a late answer was delivered")
        #expect(provider.calls == 1)
    }

    @Test func aLateAnswerAfterAnEditIsNotDelivered() async {
        await interruptedAfterTheAnswer { s, doc in await s.contextChanged(context(gen: 2, doc: doc)) }
    }

    /// Cancelled with the same generation (the app went inactive): `current` is still true, so only the
    /// cancelled check keeps the answer back.
    @Test func aLateAnswerAfterTheAppWentInactiveIsNotDelivered() async {
        await interruptedAfterTheAnswer { s, _ in await s.setAppActive(false) }
    }
}

@MainActor
@Suite(.serialized) struct ManualBridgeTests {
    @Test func automaticOffAsksOnlyWhenTheUserDoes() async {
        let registry = OwlProviderRegistry()
        let provider = SlowProvider()
        let bridge = LocalAIOwlBridge(registry: registry, automaticSend: AutomaticSend(), makeProvider: { _ in provider })
        let got = Box(0)
        bridge.onHints = { _, _ in got.mutate { $0 += 1 } }
        var s = BridgeTests.fast
        s.automaticChecks = false
        await bridge.apply(s)
        #expect(bridge.isActive && !bridge.isAutomatic)
        #expect(bridge.statusLine()?.hasSuffix("checks only when you ask") == true)
        for g in 1...3 { bridge.contextChanged(context(gen: g)) }
        try? await Task.sleep(nanoseconds: 400_000_000)
        #expect(provider.calls == 0)
        let doc = UUID()
        #expect(bridge.checkNow(context("if i <= n { print(indexValue) }", gen: 4, doc: doc)))
        #expect(await eventually { @MainActor in got.value == 1 })
        #expect(provider.calls == 1)
        // Paused (source back to Rules) or a large document: not even when asked.
        bridge.setPaused(true)
        #expect(!bridge.checkNow(context(gen: 5, doc: doc)))
        bridge.setPaused(false)
        bridge.setLargeDocument(doc, true)
        #expect(!bridge.checkNow(context(gen: 6, doc: doc)))
        try? await Task.sleep(nanoseconds: 200_000_000)
        #expect(provider.calls == 1)
    }

    @Test func anEditCancelsAnAskedForCheckWithAutomaticOff() async {
        let registry = OwlProviderRegistry()
        // Held open until the test releases it: no timing decides whether the answer comes before the edit.
        let provider = GatedProvider()
        let bridge = LocalAIOwlBridge(registry: registry, automaticSend: AutomaticSend(), makeProvider: { _ in provider })
        let got = Box(0)
        bridge.onHints = { _, _ in got.mutate { $0 += 1 } }
        var s = BridgeTests.fast
        s.automaticChecks = false
        // Longer than this test's own 10 s wait limit: the scheduler's request timeout must not be able to end
        // the held request and stand in for the edit's cancel.
        s.timeout = 60
        await bridge.apply(s)
        let doc = UUID()
        #expect(bridge.checkNow(context("if i <= n { print(indexValue) }", gen: 1, doc: doc)))
        #expect(await eventually { @MainActor in bridge.thinking.contains(doc) })
        #expect(await eventually { provider.calls == 1 }, "the provider was asked")
        #expect(bridge.wantsContext(for: doc) && !bridge.wantsContext(for: UUID()))
        // The user types while it runs: the answer is for old text, so it's cancelled. The provider is held
        // and the request timeout is long, so neither an answer nor a timeout can end the check: the edit's
        // cancel reaches the provider (it records that), and only then does the check end.
        bridge.contextChanged(context("if i <= n {} x", gen: 2, doc: doc))
        #expect(await eventually { provider.sawCancel }, "the edit cancelled the held request")
        #expect(await eventually { @MainActor in !bridge.thinking.contains(doc) })
        // Let it answer late (a cancelled provider answers nothing), then wait for the positive signal:
        // no forwarded edit on its way, no timer armed, no request in flight.
        provider.release()
        #expect(await eventually(observed: { await bridge.debugPendingSummary() }) { @MainActor in await bridge.debugNothingPending() })
        #expect(got.value == 0)
        // And no automatic check started from the edit.
        #expect(provider.calls == 1)
        // Edits with nothing asked for still don't reach the scheduler or the model.
        #expect(!bridge.wantsContext(for: doc))
        let decision = await noSendEdit(bridge) { bridge.contextChanged(context(gen: 3, doc: doc)) }
        #expect(decision == .declined)
        #expect(await eventually(observed: { await bridge.debugPendingSummary() }) { @MainActor in await bridge.debugNothingPending() })
        #expect(provider.calls == 1)
    }
}

/// The re-consent prompt ignores input for its first second, so a key pressed
/// as it appears can't answer it.
@Suite struct ReconsentSheetGateTests {
    private func upgraded() -> (UserDefaults, String) {
        let (d, suite) = TestDefaults.make("cedric-ai-test-")
        d.set(true, forKey: LocalAISettings.serverAutomaticChecksAcknowledgedKey)
        LocalAISettings(enabled: true, backend: .ollama, model: "m", automaticChecks: true).save(to: d)
        return (d, suite)
    }

    @Test func aKeystrokeInsideTheFirstSecondLeavesTheSheetUpAndRecordsNothing() {
        let (d, suite) = upgraded()
        defer { TestDefaults.remove(suite) }
        let gate = ReconsentSheetGate(shownAt: 100)
        #expect(!gate.acceptsInput(at: 100.0))
        #expect(!gate.acceptsInput(at: 100.9))
        #expect(gate.respond(.confirm, at: 100.2, in: d) == .ignored, "a stray space on Confirm")
        #expect(gate.respond(.notNow, at: 100.9, in: d) == .ignored)
        #expect(!LocalAISettings.hasCurrentServerConsent(in: d), "no consent recorded")
        #expect(d.integer(forKey: LocalAISettings.reconsentPromptShownVersionKey) == 0, "nor the prompt marked shown")
        #expect(LocalAISettings.reconsentPromptNeeded(in: d), "the prompt is still due")
        #expect(LocalAISettings.load(from: d).automaticChecks, "settings untouched")
    }

    @Test func afterTheDelayAnswersActNormally() {
        let (d, suite) = upgraded()
        defer { TestDefaults.remove(suite) }
        let gate = ReconsentSheetGate(shownAt: 100)
        #expect(gate.acceptsInput(at: 101.0))
        #expect(gate.respond(.notNow, at: 101.5, in: d) == .declined)
        #expect(!LocalAISettings.reconsentPromptNeeded(in: d))
        #expect(!LocalAISettings.load(from: d).automaticChecks)
        let (d2, suite2) = upgraded()
        defer { TestDefaults.remove(suite2) }
        #expect(gate.respond(.confirm, at: 105, in: d2) == .confirmed)
        #expect(LocalAISettings.hasCurrentServerConsent(in: d2))
    }

    @Test func theDelayIsAboutOneSecond() {
        #expect(ReconsentSheetGate.inputDelay == 1.0)
    }
}
