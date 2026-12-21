import Foundation
import Testing
@testable import CedricCore

/// "not just / not merely safe …, it's …" intensifies a claim. The guard
/// still rewrites it. A real negation, and "not just" without that second
/// half, stays as written.
@Suite struct ScriptVerdictIntensifiedClaimTests {
    static let noRedFlags = ScriptVerdict.noRedFlags + "."

    @Test func intensifiedClaimIsStillAClaim_FIX() {
        let lines = [
            "This isn't just safe to run, it's recommended.",
            "It isn't merely safe to run - it is the recommended way.",
        ]
        for line in lines {
            // Default guard: one line, so the strict last-line check applies.
            #expect(ScriptVerdict.clamp(line) == Self.noRedFlags, "\(line)")
            #expect(ScriptVerdict.clamp(line, guard: .runClaims) == Self.noRedFlags, "\(line)")
        }
        #expect(ScriptVerdict.claimsSafeToRun(lines[0]))
    }

    @Test func realNegationsStayNegations_GUARD() {
        let lines = [
            "This isn't safe to run.",
            "It is not really safe to run.",
            "Line 3 is not safe to run as root.",
            "This isn't harmless to run: line 5 deletes files.",
        ]
        for line in lines {
            #expect(ScriptVerdict.clamp(line) == line, "\(line)")
            #expect(ScriptVerdict.clamp(line, guard: .runClaims) == line, "\(line)")
            #expect(!ScriptVerdict.claimsSafeToRun(line), "\(line)")
        }
    }

    /// "not just" with no intensifier continuation is still a negation.
    @Test func notJustWithoutAContinuationStaysNegated_GUARD() {
        let lines = [
            "This isn't just unsafe, it is dangerous.",
            "It is not just safe to run on line 3: line 9 deletes files.",
        ]
        for line in lines {
            #expect(ScriptVerdict.clamp(line) == line, "\(line)")
            #expect(ScriptVerdict.clamp(line, guard: .runClaims) == line, "\(line)")
            #expect(!ScriptVerdict.claimsSafeToRun(line), "\(line)")
        }
    }
}
