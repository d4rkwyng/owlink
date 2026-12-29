import Foundation
import Testing
@testable import CedricCore

/// Where the text goes, said honestly for each engine and grammar setting.
@Suite struct AIPrivacyWordingTests {
    @Test func localEngine() {
        let w = AIPrivacyWording(engine: .local, autoGrammar: false)
        #expect(w.introSentence == "It stays on this Mac.")
        #expect(w.settingsSentence.contains("nothing leaves it") && w.settingsSentence.contains("until you ask"))
        let auto = AIPrivacyWording(engine: .local, autoGrammar: true)
        #expect(auto.settingsSentence.contains("automatic AI grammar") && !auto.settingsSentence.contains("until you ask"))
    }

    @Test func serverEngineNamesTheServer() {
        let w = AIPrivacyWording(engine: .server(host: "studio.local"), autoGrammar: false)
        #expect(w.introSentence == "What you ask goes to the AI server you set up (studio.local), nowhere else.")
        #expect(!w.introSentence.contains("this Mac"))
        #expect(w.settingsSentence == "Text is sent to the AI server you set up (studio.local) only when you ask: what you ask about, which can be the whole document.")
        let auto = AIPrivacyWording(engine: .server(host: nil), autoGrammar: true)
        #expect(auto.settingsSentence.hasPrefix("Text is sent to the AI server you set up when you ask"))
        #expect(auto.settingsSentence.contains("without asking"))
        #expect(!auto.settingsSentence.contains("only when you ask"))
    }

    @Test func noEngine() {
        let w = AIPrivacyWording(engine: .none, autoGrammar: true)
        #expect(w.settingsSentence.contains("Nothing is sent until an engine is set up"))
    }

    @Test func everyCombinationIsDistinct() {
        let all = [AIPrivacyWording.Engine.local, .server(host: "h")].flatMap { e in
            [false, true].flatMap { checks in
                [false, true].map { AIPrivacyWording(engine: e, autoChecks: checks, autoGrammar: $0).settingsSentence }
            }
        }
        #expect(Set(all).count == 8)
    }

    /// astra-711: a question can send all of the document, and the setting didn't say so.
    @Test func everyServerWordingSaysThatAQuestionCanSendTheWholeDocument() {
        for (checks, grammar) in [(false, false), (false, true), (true, false), (true, true)] {
            let s = AIPrivacyWording(engine: .server(host: "h"), autoChecks: checks, autoGrammar: grammar).settingsSentence
            #expect(s.contains("which can be the whole document"), "\(s)")
        }
    }

    // Automatic CHECKS send text whether or not automatic grammar is on.
    private let around = "the text around what you're looking at (up to 8 KB; a short document is sent whole) and the file's name"

    @Test func serverChecksOnGrammarOffSaysSoAndNotOnlyWhenYouAsk() {
        let w = AIPrivacyWording(engine: .server(host: "studio.local"), autoChecks: true, autoGrammar: false)
        let s = w.settingsSentence
        #expect(!s.contains("only when you ask"), "\(s)")
        #expect(s.contains(around) && s.contains("While automatic checks are on") && s.contains("for automatic checks"), "\(s)")
        #expect(s.contains("Owlink only sends to a private address (your local network or your Tailscale network), never to a public one; a Tailscale address can be a computer outside your home."), "\(s)")
        #expect(!s.contains("automatic AI grammar"), "grammar is off: \(s)")
        #expect(s.contains("the AI server you set up (studio.local)"))
    }

    @Test func serverChecksOnGrammarOnSaysBoth() {
        let s = AIPrivacyWording(engine: .server(host: "h"), autoChecks: true, autoGrammar: true).settingsSentence
        #expect(!s.contains("only when you ask"), "\(s)")
        #expect(s.contains(around) && s.contains("for automatic checks and automatic AI grammar"), "\(s)")
    }

    @Test func serverChecksOffKeepsOnlyWhenYouAskExactlyWhenNothingIsAutomatic() {
        #expect(AIPrivacyWording(engine: .server(host: "h"), autoChecks: false, autoGrammar: false)
            .settingsSentence == "Text is sent to the AI server you set up (h) only when you ask: what you ask about, which can be the whole document.")
        let grammarOnly = AIPrivacyWording(engine: .server(host: "h"), autoChecks: false, autoGrammar: true).settingsSentence
        #expect(!grammarOnly.contains("only when you ask") && grammarOnly.contains("automatic AI grammar"))
    }

    @Test func localChecksOnGrammarOffIsNotReadOnlyWhenYouAsk() {
        let s = AIPrivacyWording(engine: .local, autoChecks: true, autoGrammar: false).settingsSentence
        #expect(s.contains("nothing leaves it") && s.contains("While automatic checks are on") && s.contains("for automatic checks"), "\(s)")
        #expect(!s.contains("until you ask"), "\(s)")
        #expect(!s.contains("automatic AI grammar"), "\(s)")
        let both = AIPrivacyWording(engine: .local, autoChecks: true, autoGrammar: true).settingsSentence
        #expect(both.contains("for automatic checks and automatic AI grammar"), "\(both)")
    }

    @Test func noEngineIgnoresAutomaticFlags() {
        for c in [false, true] { for g in [false, true] {
            #expect(AIPrivacyWording(engine: .none, autoChecks: c, autoGrammar: g).settingsSentence
                    == "Nothing is sent until an engine is set up and you ask.")
        } }
    }

    @Test func anOnlineServiceIsNamedAsOne() {
        for checks in [false, true] {
            let w = AIPrivacyWording(engine: .online(company: "Acme"), autoChecks: checks, autoGrammar: checks)
            #expect(w.settingsSentence.contains("Acme, an online service, only when you ask"))
            #expect(!w.settingsSentence.contains("private address") && w.introSentence.contains("online service"))
        }
    }
}
