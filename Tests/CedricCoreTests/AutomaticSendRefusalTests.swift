import Foundation
import Testing
@testable import CedricCore

/// astra-662: the automatic grammar send gate records why it refused (a counter and a debug log line holding only the
/// reason), so a VM gate can show "no POST" was the gate and not something else.
@Suite struct AutomaticSendRefusalTests {
    private func rig() -> (send: AutomaticSend, doc: UUID) {
        let send = AutomaticSend()
        send.setGrammarProseOn { true }
        return (send, UUID())
    }

    private func total(_ send: AutomaticSend) -> Int { AutomaticSend.Refusal.allCases.reduce(0) { $0 + send.refusalCount($1) } }

    @Test func eachReasonIsCountedOnceWhenTheGateRefuses() throws {
        let (send, doc) = rig()
        let gate = try #require(send.sendGate(userAsked: false, document: doc))
        #expect(gate() && total(send) == 0, "an allowed send counts nothing")

        send.setAutomaticOn(false)
        #expect(!gate() && send.refusalCount(.automaticOff) == 1)
        send.setAutomaticOn(true)

        send.setHintsOff(doc, true)
        #expect(!gate() && send.refusalCount(.notInThisFile) == 1)
        send.setHintsOff(doc, false)

        send.setGrammarNever(true)
        #expect(!gate() && send.refusalCount(.grammarNever) == 1)
        send.setGrammarNever(false)

        send.setGrammarProseOn { false }
        #expect(!gate() && send.refusalCount(.grammarOff) == 1)
        send.setGrammarProseOn { true }

        send.setQuiet(until: Date().addingTimeInterval(3600))
        #expect(!gate() && send.refusalCount(.quietBeganSinceStart) == 1, "the epoch moved since the gate was built")
        let later = try #require(send.sendGate(userAsked: false, document: doc))
        #expect(!later() && send.refusalCount(.quiet) == 1)
        send.setQuiet(until: nil)

        let never: @Sendable () -> Bool = { false }
        let file = try #require(send.sendGate(userAsked: false, document: doc, fileAllows: never))
        #expect(!file() && send.refusalCount(.fileNotChecked) == 1)
        #expect(total(send) == 7)
    }

    @Test func theStartGateCountsToo() {
        let (send, doc) = rig()
        send.setAutomaticOn(false)
        #expect(!send.mayStart(userAsked: false, document: doc))
        #expect(send.refusalCount(.automaticOff) == 1)
        #expect(send.mayStart(userAsked: true, document: doc), "asked for: never gated, never counted")
        #expect(total(send) == 1)
    }

    @Test func askingTheGateQuestionsDoesNotCount() {
        let (send, doc) = rig()
        send.setAutomaticOn(false)
        #expect(!send.allowed(for: doc) && !send.grammarAllowed(for: doc))
        #expect(total(send) == 0)
    }
}
