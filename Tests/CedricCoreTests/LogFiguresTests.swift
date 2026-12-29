import Foundation
import Testing
@testable import CedricCore

/// "Are there any warnings?" about a long log got "No warnings are present": the model saw its first 300 lines.
@Suite struct LogFiguresTests {
    static func log(_ n: Int = 4_000, _ special: [Int: String] = [:]) -> String {
        (1...n).map { special[$0] ?? "2026-03-01 04:\(String(format: "%02d", $0 % 60)):12 INFO worker-\($0 % 7) job \(10_000 + $0) done in \($0 % 90) ms" }.joined(separator: "\n") + "\n"
    }
    static func figures(_ q: String, _ text: String) -> LogFigures.Figures? {
        LogFigures.figures(for: q, in: text as NSString, lines: LineIndex(text as NSString))
    }

    @Test func countsEveryLevelOverTheWholeLog() throws {
        let text = Self.log(4_000, [2_711: "2026-03-03 04:20:12 ERROR worker-3 job 12711 failed: disk quota exceeded on /srv/data",
                                    3_306: "2026-03-04 05:15:12 WARN worker-5 job 13306 retried after 3 timeouts",
                                    3_400: "2026-03-04 05:16:12 WARN worker-5 job 13400 retried after 2 timeouts",
                                    3_500: "2026-03-04 05:17:12 INFO worker-1 backup failed, will try again"])
        let f = try #require(Self.figures("Are there any warnings?", text))
        #expect(f.text.hasPrefix("In all 4,000 lines: FATAL or CRITICAL: 0; ERROR: 1; WARNING: 2; other lines that say something failed: 1."))
        #expect(f.text.contains("\n2711| 2026-03-03 04:20:12 ERROR worker-3 job 12711 failed: disk quota exceeded on /srv/data"))
        #expect(f.text.contains("job 13306 retried after 3 timeouts (and 1 more like it, the last on line 3400)"))
        #expect(f.lines == IndexSet([2_711, 3_306, 3_500]))
        #expect(Self.figures("Which jobs ran on worker-3?", text) == nil)
    }

    @Test func aLogWithNoneSaysSo() throws {
        let f = try #require(Self.figures("How many errors are in this log?", Self.log(300)))
        #expect(f.text == "None of the 300 lines has the level ERROR, WARNING or worse, or says that something failed." && f.lines.isEmpty)
    }

    @Test func onlyLogs() {
        let prose = (1...80).map { "The error in chapter \($0) was found by the editor." }.joined(separator: "\n")
        #expect(Self.figures("Are there any errors?", prose) == nil)
        #expect(Self.figures("Are there any errors?", "func a() {\n    throw Error.failed\n}\n") == nil)
        #expect(Self.figures("Are there any errors?", "") == nil)
    }

    @Test func theLevelWhereItStands() {
        func level(_ s: String) -> LogFigures.Level? { let u = Array(s.utf16); return LogFigures.classify(u, u.count)?.0 }
        for (s, l) in [("2026-01-01 10:00:00 [error] upstream timed out", LogFigures.Level.error), ("time=1 level=warn msg=slow", .warning),
                       (#"{"level":"error","msg":"x"}"#, .error), ("Nov 20 08:14:01 host sshd[12]: error: PAM", .error),
                       ("2026-01-01 08:14:01.1-0700 0x1f3  Fault       0x0  app: x", .fatal), ("[CRITICAL] disk", .fatal),
                       ("2026-01-01 10:00:00 worker crashed", .says), ("java.lang.NullPointerException: x", .says), ("ValueError: bad", .says)] {
            #expect(level(s) == l, "\(s)")
        }
        for s in ["2026-01-01 10:00:00 INFO no errors, 0 failed", "10 passed, 0 failed", "errors=0 done", "failures: 0", "INFO all good",
                  "the WARNINGS_ENABLED flag", "0xERR", ""] { #expect(level(s) == nil, "\(s)") }
        // INFO decides, and it still says something failed.
        #expect(level("INFO retry after error") == .says)
        #expect(level("20 failed, 3 passed") == .says)
    }

    @Test func manyKindsStayWithinTheRoom() throws {
        let text = Self.log(3_000, Dictionary(uniqueKeysWithValues: (100...900).map { ($0, "2026-03-03 04:20:12 ERROR \(String(repeating: "abc", count: 1 + $0 % 60)) broke \($0)") }))
        let f = try #require(Self.figures("What went wrong?", text))
        #expect(f.text.utf16.count < LogFigures.maxText + 200 && f.text.contains("ERROR: 801") && f.text.contains("more kinds of line, not shown"))
    }

    /// 8 million characters: in a debug build too, well under what a question may wait.
    @Test func aBigLogIsQuick() {
        let text = Self.log(100_000)
        let t = Date()
        #expect(Self.figures("Any errors?", text) != nil)
        #expect(Date().timeIntervalSince(t) < 20)
        print("log figures: \(text.utf16.count) units in \(Date().timeIntervalSince(t)) s")
    }
}
