import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// 0.7.2 privacy batch: astra-571 (grammar send gate reads "Check grammar in prose"),
/// astra-572 (the HTTP 400 retry asks the gate again), astra-573 (Quiet drops the
/// scheduler's pre-Quiet context and timer, so Resume never sends text from before Quiet).
@Suite struct PrivacySendTests {
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        func hit() { lock.withLock { n += 1 } }
        var count: Int { lock.withLock { n } }
        final class Flag: @unchecked Sendable {
            private let lock = NSLock()
            private var v: Bool
            init(_ v: Bool) { self.v = v }
            var value: Bool { get { lock.withLock { v } } set { lock.withLock { v = newValue } } }
        }
    }

    private struct CountingEngine: OwlChatEngine {
        let counter: Counter
        var contextBudget: Int { 100_000 }
        var title: String { "Counting" }
        var scoreKey: String { "counting" }
        func turn(_ messages: [OwlChatMessage], tools: [OwlToolSpec], toolbox: OwlToolbox?, maxTokens: Int,
                  onText: @escaping @Sendable (String) -> Void) async throws -> OwlTurn {
            counter.hit()
            return .answer(#"{"issues":[]}"#)
        }
    }

    // MARK: astra-571

    /// FIX: the switch is turned off after the gate was built (the pass is awaiting model
    /// discovery), before the request goes out.
    @Test func turningGrammarOffWhileThePassIsPreparedSendsNothing() async throws {
        let send = AutomaticSend()
        let proseOn = Counter.Flag(true)
        send.setGrammarProseOn { proseOn.value }
        let doc = UUID()
        let gate = send.sendGate(userAsked: false, document: doc)
        #expect(send.mayStart(userAsked: false, document: doc))
        proseOn.value = false
        let c = Counter()
        _ = try await AIGrammar.check("This are a sentence with a mistake.", engine: CountingEngine(counter: c), sendAllowed: gate)
        #expect(c.count == 0, "Check grammar in prose is off: the engine was called \(c.count) time(s)")
        #expect(!send.grammarAllowed(for: doc))
        #expect(!send.mayStart(userAsked: false, document: doc))
    }

    /// GUARD: with the switch on (the default) an automatic pass sends; a pass the user asked for
    /// sends even with it off; turning it back on lets the automatic pass send again.
    @Test func grammarSwitchOnSendsAndAskedForAlwaysSends() async throws {
        let send = AutomaticSend()
        let proseOn = Counter.Flag(true)
        send.setGrammarProseOn { proseOn.value }
        let doc = UUID()
        let c = Counter()
        _ = try await AIGrammar.check("This are a sentence with a mistake.", engine: CountingEngine(counter: c),
                                      sendAllowed: send.sendGate(userAsked: false, document: doc))
        #expect(c.count == 1, "switch on (default): an automatic pass sends")
        proseOn.value = false
        #expect(send.sendGate(userAsked: true, document: doc) == nil)
        _ = try await AIGrammar.check("This are a sentence with a mistake.", engine: CountingEngine(counter: c),
                                      sendAllowed: send.sendGate(userAsked: true, document: doc))
        #expect(c.count == 2, "asked for: sends with the switch off")
        proseOn.value = true
        _ = try await AIGrammar.check("This are a sentence with a mistake.", engine: CountingEngine(counter: c),
                                      sendAllowed: send.sendGate(userAsked: false, document: doc))
        #expect(c.count == 3)
        #expect(send.allowed(for: doc), "the scheduler's gate is not affected by the grammar switch")
        proseOn.value = false
        #expect(send.allowed(for: doc), "the scheduler's hints don't depend on the grammar switch")
    }

    /// GUARD: the closure is read live, so a value changed behind the app's back (the
    /// UserDefaults key written directly, not through the setter) is honoured by the gate.
    @Test func theGateHonoursTheDefaultsKeyChangedDirectlyNotThroughASetter() async throws {
        let (defaults, suite) = TestDefaults.make("cedric-tests-")
        defer { TestDefaults.remove(suite) }
        let key = "checkGrammarInProse"
        let send = AutomaticSend()
        // The same shape the app wires: read the saved switch, on when never set.
        let box = UncheckedRef(defaults)
        send.setGrammarProseOn { box.value.object(forKey: key) as? Bool ?? true }
        let doc = UUID()
        #expect(send.grammarAllowed(for: doc), "never set: on by default")
        defaults.set(false, forKey: key)
        #expect(!send.grammarAllowed(for: doc), "key written to false directly: the gate must see it")
        let c = Counter()
        _ = try await AIGrammar.check("This are a sentence with a mistake.", engine: CountingEngine(counter: c),
                                      sendAllowed: send.sendGate(userAsked: false, document: doc))
        #expect(c.count == 0)
        defaults.set(true, forKey: key)
        #expect(send.grammarAllowed(for: doc), "key written back to true directly")
    }

    /// GUARD (HK-47 2026-12-06): an AutomaticSend nobody wired refuses grammar (fail-closed) and
    /// still allows a non-grammar hint: the default touches the grammar pass alone.
    @Test func anUnwiredAutomaticSendRefusesGrammar() {
        let send = AutomaticSend()
        let doc = UUID()
        #expect(send.allowed(for: doc), "automatic on, no Quiet, no exclusions: a non-grammar hint is allowed")
        #expect(!send.grammarAllowed(for: doc) && !send.grammarAllowed())
        #expect(!send.mayStart(userAsked: false, document: doc))
        #expect(send.sendGate(userAsked: false, document: doc)?() == false)
        #expect(send.mayStart(userAsked: true, document: doc), "asked for: never gated")
        #expect(send.sendGate(userAsked: true, document: doc) == nil)
    }

    // MARK: astra-572

    /// Wraps the real provider and keeps what `requestHints` threw (the plain `hints(for:)` swallows it).
    private final class ErrorRecordingProvider: OwlHintProvider, @unchecked Sendable {
        let inner: LocalModelHintProvider
        private let lock = NSLock()
        private var seen: [Error] = []
        init(_ inner: LocalModelHintProvider) { self.inner = inner }
        var name: String { inner.name }
        var errors: [Error] { lock.withLock { seen } }
        func hints(for context: OwlContext) async -> [OwlHint] {
            do { return try await inner.requestHints(for: context) }
            catch { lock.withLock { seen.append(error) }; return [] }
        }
    }

    private final class Rig: @unchecked Sendable {
        let clock = FakeClock()
        let power = FakePower()
        let send = AutomaticSend()
        let server = StubServer()
        let scheduler: OwlScheduler
        let recorder: ErrorRecordingProvider
        enum DuringFirstPost { case nothing, quietBegins, quietBeginsAndEnds, automaticOff, hintsOffInThisFile }
        let doc = UUID()

        /// `firstPostDelay`: how long the server holds the schema POST before answering 400, so a test cannot count
        /// POSTs before the retry decision has been made (astra-702).
        init(_ during: DuringFirstPost, firstPostDelay: TimeInterval = 0) {
            let send = self.send, doc = self.doc
            server.route("/v1/chat/completions") { _, body in
                let obj = (try? JSONSerialization.jsonObject(with: body ?? Data())) as? [String: Any]
                if obj?["response_format"] != nil {
                    switch during {
                    case .nothing: break
                    case .quietBegins: send.setQuiet(until: Date().addingTimeInterval(3600))
                    case .quietBeginsAndEnds:
                        send.setQuiet(until: Date().addingTimeInterval(3600))
                        send.setQuiet(until: nil)   // Resume Hints
                    case .automaticOff: send.setAutomaticOn(false)          // the Quiet epoch does not move
                    case .hintsOffInThisFile: send.setHintsOff(doc, true)   // "Not in This File": nor here
                    }
                    return .init(status: 400, body: Data(), delay: firstPostDelay)
                }
                return .init(body: try! JSONSerialization.data(withJSONObject: chatCompletion(#"{"hints":[]}"#)))
            }
            let client = LocalModelClient(baseURL: server.baseURL, session: server.session).withoutRealDeadline()
            recorder = ErrorRecordingProvider(LocalModelHintProvider(client: client, model: "m", clock: clock))
            scheduler = OwlScheduler(provider: recorder, config: .init(), clock: clock, power: power,
                                     sendAllowed: { send.allowed(for: $0) }, quietEpoch: { send.quietEpoch },
                                     consent: SendGate.Consent { _ in true }, deliver: { _, _ in })
        }
    }

    /// GUARD (existing behaviour): Quiet begins while the first POST is in flight; that POST gets a 400. The retry
    /// without the schema must not go out.
    @Test(.timeLimit(.minutes(1))) func quietBeginningDuringTheFirstPostStopsThe400Retry() async throws {
        let rig = Rig(.quietBegins)
        await rig.scheduler.contextChanged(context(gen: 1))
        _ = await eventually { rig.clock.pendingSleepers >= 1 }
        rig.clock.advance(5)
        _ = await eventually { rig.server.recorded.count >= 1 }
        try? await Task.sleep(nanoseconds: 150_000_000)
        let posts = rig.server.recorded.filter { $0.path == "/v1/chat/completions" }.count
        #expect(posts == 1, "Quiet began after the first POST: \(posts) POSTs reached the server")
    }

    /// FIX (astra-625): Quiet begins AND ends (Resume Hints) while the first POST is in flight; the
    /// gate says yes again by retry time, but the text may have been deleted during Quiet. The retry
    /// must not go out, and the original 400 is what surfaces (nothing is delivered).
    @Test(.timeLimit(.minutes(1))) func quietBeginningAndEndingDuringTheFirstPostStopsThe400Retry() async throws {
        let rig = Rig(.quietBeginsAndEnds)
        await rig.scheduler.contextChanged(context(gen: 1))
        _ = await eventually { rig.clock.pendingSleepers >= 1 }
        rig.clock.advance(5)
        _ = await eventually { rig.server.recorded.count >= 1 }
        try? await Task.sleep(nanoseconds: 150_000_000)
        let posts = rig.server.recorded.filter { $0.path == "/v1/chat/completions" }.count
        #expect(posts == 1, "Quiet began and ended during the first POST: \(posts) POSTs reached the server")
        // The original 400 surfaces: the request failed with it, and nothing else.
        _ = await eventually { !rig.recorder.errors.isEmpty }
        let errs = rig.recorder.errors
        #expect(errs.count == 1, "thrown errors: \(errs)")
        if case LocalAIError.http(let code)? = errs.first { #expect(code == 400) }
        else { Issue.record("expected LocalAIError.http(400), got \(errs)") }
        #expect(rig.send.allowed(), "Resume Hints: the plain gate says yes again")
        #expect(rig.send.quietEpoch == 1)
    }

    /// FIX (r40 RB-4): automatic checks turned off, or "Not in This File" chosen, while the first
    /// POST is in flight: the Quiet epoch does not move, so only the gate half of `mayRetry` can
    /// refuse the retry. A `mayRetry` that asked only `sameQuiet` passed every test above.
    @Test(.timeLimit(.minutes(1))) func automaticOffDuringTheFirstPostStopsThe400Retry() async throws {
        await expectNoRetry(.automaticOff)
    }

    @Test(.timeLimit(.minutes(1))) func notInThisFileDuringTheFirstPostStopsThe400Retry() async throws {
        await expectNoRetry(.hintsOffInThisFile)
    }

    private func expectNoRetry(_ during: Rig.DuringFirstPost) async {
        // A delayed 400: counting right after the first record would pass even if the retry went out afterwards.
        let rig = Rig(during, firstPostDelay: 0.4)
        await rig.scheduler.contextChanged(context(gen: 1, doc: rig.doc))
        _ = await eventually { rig.clock.pendingSleepers >= 1 }
        rig.clock.advance(5)
        _ = await eventually { rig.server.recorded.count >= 1 }
        // The recorded 400 (as in the Quiet test above), then room for a wrong retry to arrive.
        #expect(await eventually { !rig.recorder.errors.isEmpty }, "the first POST's 400 never surfaced")
        try? await Task.sleep(nanoseconds: 150_000_000)
        let posts = rig.server.recorded.filter { $0.path == "/v1/chat/completions" }.count
        #expect(posts == 1, "\(during) during the first POST: \(posts) POSTs reached the server")
        let errs = rig.recorder.errors
        #expect(errs.count == 1, "thrown errors: \(errs)")
        if case LocalAIError.http(let code)? = errs.first { #expect(code == 400) }
        else { Issue.record("expected LocalAIError.http(400), got \(errs)") }
        #expect(rig.send.quietEpoch == 0, "the Quiet epoch must not have moved, or this test proves nothing")
    }

    /// GUARD: with Quiet still off the 400 retry still goes out (the schema fallback works).
    @Test(.timeLimit(.minutes(1))) func the400RetryStillGoesOutWhenNothingSaysNo() async throws {
        let rig = Rig(.nothing)
        await rig.scheduler.contextChanged(context(gen: 1))
        _ = await eventually { rig.clock.pendingSleepers >= 1 }
        rig.clock.advance(5)
        #expect(await eventually { rig.server.recorded.count >= 2 })
        try? await Task.sleep(nanoseconds: 100_000_000)
        #expect(rig.server.recorded.filter { $0.path == "/v1/chat/completions" }.count == 2)
    }

    // MARK: astra-573

    private struct SchedRig {
        let clock = FakeClock()
        let power = FakePower()
        let provider: FakeProvider
        let send = AutomaticSend()
        let scheduler: OwlScheduler
        init(hang: Bool = false) {
            provider = FakeProvider(hang: hang)
            let send = self.send
            scheduler = OwlScheduler(provider: provider, config: .init(), clock: clock, power: power,
                                     sendAllowed: { send.allowed(for: $0) }, deliver: { _, _ in })
        }
        func quietHour() { send.setQuiet(until: Date().addingTimeInterval(3600)) }
        /// Advance the fake clock once a timer is waiting on it.
        func advance(_ dt: TimeInterval) async {
            // Best-effort: some tests (Quiet) never get a timer, so a timeout here is a normal outcome. Window kept at its old 8 s.
            _ = await eventually(seconds: 8, record: false) { clock.pendingSleepers >= 1 }
            clock.advance(dt)
            await Task.yield()
        }
    }

    /// FIX: a hint timer is pending with the pre-Quiet text, Quiet starts (the text is then
    /// deleted, which the hub never feeds), Quiet ends. The timer must not send the old text.
    @Test func aTimerPendingBeforeQuietNeverSendsThePreQuietTextAfterResume() async {
        let rig = SchedRig()
        let doc = UUID()
        await rig.scheduler.contextChanged(context("let value = items.count + 1", gen: 1, doc: doc))
        #expect(await eventually { rig.clock.pendingSleepers == 1 }, "queued: the timer is waiting")
        rig.quietHour()
        await rig.scheduler.quietBegan()
        rig.send.setQuiet(until: nil)   // Resume Hints
        rig.clock.advance(5)
        await Task.yield()
        try? await Task.sleep(nanoseconds: 80_000_000)
        #expect(rig.provider.calls.isEmpty, "the pre-Quiet context was sent after Resume: \(rig.provider.calls)")
        #expect(await rig.scheduler.requestCount == 0)
    }

    /// FIX (same root): even a gate that is open must not fire a stale document.
    @Test func aStaleDocumentIsNotFireableUntilFedAgain() async {
        let rig = SchedRig()
        let doc = UUID()
        await rig.scheduler.contextChanged(context("let value = items.count + 1", gen: 1, doc: doc))
        await rig.scheduler.quietBegan()
        rig.clock.advance(10)
        #expect(await rig.scheduler.gate(for: doc) != .fire)
        let r = await rig.scheduler.timerFired(doc)
        #expect(r != .fire)
        #expect(rig.provider.calls.isEmpty)
    }

    /// GUARD: after Resume the re-fed current context is what gets sent, and only it.
    @Test func afterResumeTheRefedCurrentContextIsTheOneSent() async {
        let rig = SchedRig()
        let doc = UUID()
        await rig.scheduler.contextChanged(context("let value = items.count + 1", gen: 1, doc: doc))
        rig.quietHour()
        await rig.scheduler.quietBegan()
        rig.send.setQuiet(until: nil)
        await rig.scheduler.contextChanged(context("let other = items.count + 2", gen: 2, doc: doc))
        await rig.advance(5)
        #expect(await eventually { rig.provider.calls == [2] }, "after Resume: \(rig.provider.calls)")
        // r40 RB-3: the generation alone passed with the deleted text under a new number.
        #expect(rig.provider.texts == ["let other = items.count + 2"], "sent after Resume: \(rig.provider.texts)")
    }

    /// FIX (astra-691, r40 RB-1): Ask AI Now during Quiet stored its snapshot as a fresh
    /// context. Switching to Rules interrupted it (askedGeneration cleared), the text was
    /// deleted, Resume Hints fed nothing (AI hints paused), and switching back to Rules + AI
    /// re-armed the kept snapshot: the deleted text went out as an automatic hint.
    @Test func anAskDuringQuietIsNeverResentAutomaticallyAfterResume() async {
        let rig = SchedRig(hang: true)
        let doc = UUID()
        rig.quietHour()
        await rig.scheduler.quietBegan()
        #expect(await rig.scheduler.checkNow(context("let projectName = \"Juniper acquisition\"", gen: 2, doc: doc)))
        #expect(await eventually { rig.provider.calls == [2] }, "the asked-for check went out: \(rig.provider.calls)")
        await rig.scheduler.setAppActive(false)   // Hints: Rules (AI paused): the check is interrupted
        rig.send.setQuiet(until: nil)              // Resume Hints while paused: nothing is fed
        await rig.scheduler.setAppActive(true)    // back to Rules + AI
        for _ in 0..<3 { await rig.advance(400) }
        try? await Task.sleep(nanoseconds: 80_000_000)
        #expect(rig.provider.calls == [2], "the Quiet-time snapshot was sent again automatically: \(rig.provider.calls)")
        #expect(rig.provider.texts.filter { $0.contains("Juniper acquisition") }.count == 1,
                "the deleted line went out more than once: \(rig.provider.texts)")
    }

    /// GUARD: Quiet that never happened leaves a pending timer alone.
    @Test func withoutQuietAPendingTimerStillSends() async {
        let rig = SchedRig()
        await rig.scheduler.contextChanged(context(gen: 1))
        #expect(await eventually { rig.clock.pendingSleepers == 1 })
        rig.clock.advance(5)
        #expect(await eventually { rig.provider.calls == [1] })
    }

    /// GUARD: re-feeding the same, unchanged generation after Resume does not resend text already asked.
    @Test func resumeWithUnchangedTextDoesNotAskAgain() async {
        let rig = SchedRig()
        let doc = UUID()
        await rig.scheduler.contextChanged(context(gen: 1, doc: doc))
        await rig.advance(5)
        #expect(await eventually { rig.provider.calls == [1] })
        rig.quietHour()
        await rig.scheduler.quietBegan()
        rig.send.setQuiet(until: nil)
        await rig.scheduler.contextChanged(context(gen: 1, doc: doc))
        await rig.advance(200)
        try? await Task.sleep(nanoseconds: 80_000_000)
        #expect(rig.provider.calls == [1])
    }
}
