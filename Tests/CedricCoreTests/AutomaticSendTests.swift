import Foundation
import Testing
@testable import CedricCore

/// The one gate for automatic sends (`AutomaticSend`) and what feeds it.
@Suite struct AutomaticSendTests {
    @Test func quietBlocksUntilItRunsOut() {
        let g = AutomaticSend()
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        #expect(g.allowed(now: t0))
        g.setQuiet(until: t0.addingTimeInterval(3600))
        #expect(!g.allowed(now: t0.addingTimeInterval(1)))
        #expect(!g.allowed(now: t0.addingTimeInterval(3599)))
        #expect(g.allowed(now: t0.addingTimeInterval(3601)))
        g.setQuiet(until: nil)
        #expect(g.allowed(now: t0.addingTimeInterval(1)))
    }

    @Test func neverHintsOffHereAndAutomaticOffEachBlock() {
        let g = AutomaticSend()
        g.setGrammarProseOn { true }   // wired explicitly: the default is fail-closed
        let a = UUID(), b = UUID()
        g.setHintsOff(a, true)
        #expect(!g.allowed(for: a))
        #expect(g.allowed(for: b))
        #expect(g.allowed())
        g.setHintsOff(a, false)
        #expect(g.allowed(for: a))
        g.setGrammarNever(true)
        #expect(!g.grammarAllowed(for: b) && !g.grammarAllowed(), "grammar Never closes the grammar pass")
        g.setGrammarNever(false)
        g.setAutomaticOn(false)
        #expect(!g.allowed(for: b))
        g.setAutomaticOn(true)
        #expect(g.allowed(for: b))
    }

    @Test @MainActor func theCoordinatorsQuietNeverAndResetDriveTheGate() {
        let (defaults, suite) = TestDefaults.make("cedric-tests-")
        defer { TestDefaults.remove(suite) }
        final class Now: @unchecked Sendable { var d = Date(timeIntervalSince1970: 2_000_000) }
        let now = Now()
        let c = OwlCoordinator(registry: OwlProviderRegistry(), defaults: defaults, clock: { now.d })
        c.automaticSend.setGrammarProseOn { true }   // wired explicitly: the default is fail-closed
        #expect(c.automaticSend.allowed())
        c.quiet(for: 3600)
        #expect(c.isQuiet && !c.automaticSend.allowed(), "Quiet for 1 Hour must close the automatic-send gate")
        now.d = now.d.addingTimeInterval(3601)
        #expect(!c.isQuiet && c.automaticSend.allowed())
        c.quiet(for: 3600)
        c.endQuiet()
        #expect(c.automaticSend.allowed())
        c.neverShowAgain(GrammarMap.globalID)
        #expect(!c.automaticSend.grammarAllowed(), "Don't show grammar hints again must close the grammar pass")
        c.resetNeverShown()
        #expect(c.automaticSend.allowed())
        // A saved Never is honoured by a coordinator made later.
        c.neverShowAgain(GrammarMap.globalID)
        let later = OwlCoordinator(registry: OwlProviderRegistry(), defaults: defaults)
        later.automaticSend.setGrammarProseOn { true }   // wired explicitly: the default is fail-closed
        #expect(!later.automaticSend.grammarAllowed())
    }
}
