import Foundation
import Testing
@testable import CedricCore

@Suite struct ShebangEnvTests {
    @Test func envWithAnAssignmentFindsPython_FIX() {
        #expect(LanguageDetector.language(forShebang: "#!/usr/bin/env -S PYTHONUTF8=1 python3") == .python)
        #expect(LanguageDetector.language(forShebang: "#!/usr/bin/env PYTHONUNBUFFERED=1 python3") == .python)
    }

    @Test func envWithSeveralAssignmentsAndAnOptionFindsOtherInterpreters_FIX() {
        #expect(LanguageDetector.language(forShebang: "#!/usr/bin/env -S A=1 B=2 node --trace-warnings") == .javascript)
        #expect(LanguageDetector.language(forShebang: "#!/usr/bin/env FOO=bar bash") == .shell)
    }

    @Test func plainEnvFormsStillWork_GUARD() {
        #expect(LanguageDetector.language(forShebang: "#!/usr/bin/env python3") == .python)
        #expect(LanguageDetector.language(forShebang: "#!/usr/bin/env -S ruby -w") == .ruby)
        #expect(LanguageDetector.language(forShebang: "#!/bin/zsh") == .shell)
        #expect(LanguageDetector.language(forShebang: "#!/usr/bin/env pwsh") == .powershell)
    }

    @Test func envWithNoProgramIsNotALanguage_GUARD() {
        #expect(LanguageDetector.language(forShebang: "#!/usr/bin/env") == nil)
        #expect(LanguageDetector.language(forShebang: "#!/usr/bin/env -S A=1") == nil)
    }
}
