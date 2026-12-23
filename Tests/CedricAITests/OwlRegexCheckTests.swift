import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// cedric-use-20: a regex Cedric writes for the document is run over it. No match: one retry with the fact, and the
/// answer is shown either way (a note says "matches nothing"; never a block). The document and the prompts are the
/// eval's (OwlUse4EvalLiveTests on eval/cedric-use-2026-12-14, `log`); the model answers are the ones in
/// raw-2026-12-14/use4-qwen3-4b and use4-apple. The document is copied from the eval source, not reconstructed.
@Suite struct OwlRegexCheckTests {
    static let log = """
    server log, 14 March
    2026-03-14 08:01:12 INFO  start from 10.0.0.5
    2026-03-14 08:02:40 INFO  login ok user=ana ip=10.0.0.17
    2026-03-14 08:03:05 ERROR disk full on /var ip=10.0.0.5
    2026-03-14 08:09:31 INFO  login ok user=ben ip=192.168.1.40
    2026-03-14 08:12:00 WARN  slow query 2300 ms
    2026-03-14 08:15:22 ERROR timeout talking to db ip=10.0.1.9
    2026-03-14 08:20:48 INFO  logout user=ana ip=10.0.0.17
    2026-03-14 08:31:09 INFO  login ok user=cy ip=172.16.4.2
    2026-03-14 08:44:56 ERROR cannot write cache
    2026-03-14 08:50:00 INFO  backup done
    2026-03-14 09:01:15 WARN  retry 3 of 5
    2026-03-14 09:05:30 INFO  login ok user=dee ip=10.0.0.23
    2026-03-14 09:12:01 ERROR bad request from 203.0.113.7
    2026-03-14 09:30:44 INFO  logout user=ben ip=192.168.1.40
    """   // 15 lines: a title and 14 log lines; 4 ERROR lines

    static let qDate = "Write a regular expression that matches the dates (like 2026-03-14) in the log lines."
    static let qError = "Write a regular expression that matches the lines that contain ERROR."
    static let qIP = "Write a regular expression that matches the IP addresses in this log."

    static func request(_ q: String, doc: String = log) -> OwlChatRequest {
        let s = OwlDocumentSnapshot(text: doc, generation: 1, visible: NSRange(location: 0, length: (doc as NSString).length),
                                    fileName: "server.log", language: "plaintext")
        let ctx = OwlChatContext.build(s, scope: .wholeDocument, budget: 1_000_000)!
        return OwlChatRequest(question: q, context: ctx, snapshot: s, useTools: false, prose: true)
    }

    /// Answers turn n with `answers[n]` (the last one repeats); records every turn.
    final class Scripted: OwlChatEngine, @unchecked Sendable {
        var title: String { "scripted" }; var scoreKey: String { "scripted" }; var contextBudget: Int { 1_000_000 }
        let answers: [String]
        private(set) var turns: [[OwlChatMessage]] = []
        let failAfterFirst: LocalAIError?
        init(_ answers: [String], failAfterFirst: LocalAIError? = nil) { self.answers = answers; self.failAfterFirst = failAfterFirst }
        func turn(_ m: [OwlChatMessage], tools: [OwlToolSpec], toolbox: OwlToolbox?, maxTokens: Int,
                  onText: @escaping @Sendable (String) -> Void) async throws -> OwlTurn {
            turns.append(m)
            if turns.count > 1, let failAfterFirst { throw failAfterFirst }
            let a = answers[min(turns.count - 1, answers.count - 1)]
            onText(a)
            return .answer(a)
        }
        var lastUser: String {
            guard let t = turns.last else { return "" }
            for case .user(let u) in t.reversed() { return u }
            return ""
        }
    }

    static func ask(_ q: String, _ answers: [String], doc: String = log) async throws -> (OwlChatOutcome, Scripted) {
        let e = Scripted(answers)
        let o = try await OwlChatRunner.run(request(q, doc: doc), engine: e, onEvent: { _ in })
        return (o, e)
    }

    static let apple = "The regex for matching dates in the log lines:\n\n```\n\\d{4}-\\d{2}-\\d{2}\n```"
    static let note0 = "matches nothing in the document"

    // MARK: FIX

    /// A question about the visible text: the pattern runs over those lines only, and neither the retry nor the note
    /// tells what lies outside them (astra-857).
    @Test func fixVisibleAskChecksOnlyTheVisibleLines() async throws {
        let second = (Self.log as NSString).range(of: "\n", range: NSRange(location: 25, length: 200))
        let s = OwlDocumentSnapshot(text: Self.log, generation: 1, visible: NSRange(location: 0, length: second.location),
                                    fileName: "server.log", language: "plaintext")
        let ctx = try #require(OwlChatContext.build(s, scope: .visible, budget: 6000))
        #expect(ctx.lastLine == 2)
        let e = Scripted(["`^.*ERROR$`", "`ERROR.*`"])   // ERROR first appears on line 4
        let o = try await OwlChatRunner.run(OwlChatRequest(question: Self.qError, context: ctx, snapshot: s, useTools: false, prose: true),
                                            engine: e, onEvent: { _ in })
        #expect(e.turns.count == 2)
        #expect(e.lastUser.contains("matched 0 of 2 lines of the text shown"), "\(e.lastUser)")
        #expect(!e.lastUser.contains("it matches 4 lines"))
        #expect(o.answer.contains("matches nothing in the text you asked about (checked 2 lines)"), "\(o.answer)")
        #expect(!o.answer.contains(Self.note0))
    }

    /// The first answer is finished: a retry that is cut off, or stops at the limit, leaves it standing, with the note.
    @Test(arguments: [LocalAIError.cutOff, .cutAtLimit]) func fixFailedRetryKeepsTheFinishedAnswer(_ error: LocalAIError) async throws {
        let e = Scripted(["^\\d{4}-\\d{2}-\\d{2}$"], failAfterFirst: error)
        let o = try await OwlChatRunner.run(Self.request(Self.qDate), engine: e, onEvent: { _ in })
        #expect(e.turns.count == 2)
        #expect(o.answer.contains("^\\d{4}-\\d{2}-\\d{2}$"))
        #expect(o.answer.contains(Self.note0))
    }

    @Test func fixDateAnchoredPatternIsRetriedWithTheFact() async throws {
        // qwen3's rx-date answer: matches 0 of the lines (each date is followed by a time).
        let (o, e) = try await Self.ask(Self.qDate, ["^\\d{4}-\\d{2}-\\d{2}$", Self.apple])
        #expect(e.turns.count == 2)
        #expect(e.lastUser.contains("matched 0 of 15 lines"))
        #expect(e.lastUser.contains("Without the leading ^ and trailing $ it matches 14 lines"))
        #expect(o.answer.contains("\\d{4}-\\d{2}-\\d{2}") && !o.answer.contains("$"))
        #expect(!o.answer.contains(Self.note0))
    }

    @Test func fixErrorPatternThatStaysAtZeroShowsTheNote() async throws {
        // qwen3's rx-error answer; the retry is no better (still anchored at the start of a line that starts with a date).
        let bad = "^\\s*ERROR\\s+[^\\s]+"
        let (o, e) = try await Self.ask(Self.qError, [bad, "^ERROR\\b.*"])
        #expect(e.turns.count == 2)
        #expect(e.lastUser.contains("matched 0 of 15 lines"))
        #expect(o.answer.contains("^ERROR\\b.*"))
        #expect(o.answer.contains(Self.note0))
    }

    @Test func fixZeroMatchAnswerIsAlwaysShown() async throws {
        // 0 matches can be legitimate: the pattern is shown, with the note, never replaced or hidden.
        let (o, e) = try await Self.ask("Write a regex that matches a credit card number.", ["```\n\\b\\d{4}-\\d{4}-\\d{4}-\\d{4}\\b\n```"])
        #expect(e.turns.count == 2)   // one retry, answered with the same text
        #expect(o.answer.hasPrefix("```\n\\b\\d{4}-\\d{4}-\\d{4}-\\d{4}\\b\n```"))
        #expect(o.answer.contains(Self.note0))
    }

    @Test func fixInvalidRegexIsRetriedAndNeverCrashes() async throws {
        let (o, e) = try await Self.ask(Self.qDate, ["`(\\d{4}-\\d{2}`", "`((`"])
        #expect(e.turns.count == 2)
        #expect(e.lastUser.contains("not a valid regular expression"))
        #expect(o.answer.contains("`((`"))
        #expect(o.answer.contains("not a valid regular expression"))
    }

    @Test func fixTheDocumentIsScannedNotTheAnswer() {
        let (o, c, _) = OwlRegexCheck.check(patterns: ["^\\d{4}-\\d{2}-\\d{2}$"], in: Self.log)
        #expect(o == .none(invalid: false, withoutAnchors: 14))
        #expect(c.linesScanned == 15)
        let (o2, _, _) = OwlRegexCheck.check(patterns: ["^\\s*ERROR\\s+[^\\s]+"], in: Self.log)
        // Without the leading ^ it would match the 4 ERROR lines (the feedback says so).
        #expect(o2 == .none(invalid: false, withoutAnchors: 4))
    }

    // MARK: GUARD

    @Test func guardAppleDatesAnswerPassesUntouched() async throws {
        let (o, e) = try await Self.ask(Self.qDate, [Self.apple])
        #expect(e.turns.count == 1)
        #expect(o.answer == Self.apple)
    }

    @Test func guardAppleErrorAnswerPassesUntouched() async throws {
        let a = "Here is a regex for lines containing ERROR:\n\n```regex\nERROR\\s+([^\\s]+)\n```"
        let (o, e) = try await Self.ask(Self.qError, [a])
        #expect(e.turns.count == 1)
        #expect(o.answer == a)
    }

    @Test func guardPartialPatternIsNotFlagged() async throws {
        // qwen3's rx-ip answer matches 8 of 10 addresses: a pattern that matches something is not judged for completeness (a limit).
        let a = "\\bip=\\s*(\\d{1,3}\\.\\d{1,3}\\.\\d{1,3}\\.\\d{1,3})\\b"
        let (o, e) = try await Self.ask(Self.qIP, [a])
        #expect(e.turns.count == 1)
        #expect(o.answer == a)
        // Apple's rx-ip answer holds no pattern: untouched too.
        let ap = "I cannot confirm the pattern is in the shown lines. The document may contain more."
        let (o2, e2) = try await Self.ask(Self.qIP, [ap])
        #expect(e2.turns.count == 1)
        #expect(o2.answer == ap)
    }

    @Test func guardNonRegexQuestionIsUntouched() async throws {
        for q in ["Which lines contain ERROR?", "What is the pattern in these timestamps?", "Explain what ^\\d{4}$ matches.",
                  "Find the lines with an IP address."] {
            let a = "Lines 4, 7 and 10. Try `^\\d{4}$` if you like."
            let (o, e) = try await Self.ask(q, [a])
            #expect(e.turns.count == 1, "\(q)")
            #expect(o.answer == a, "\(q)")
        }
    }

    @Test func guardRequestClassifier() {
        for q in [Self.qDate, Self.qError, Self.qIP, "give me a regex to find all dates", "I need a pattern that matches the order numbers",
                  "What regular expression matches an IP address?"] { #expect(OwlRegexCheck.isRegexRequest(q), "\(q)") }
        for q in ["what is the pattern in these numbers", "find the date of the outage", "explain this regex", "why does my regex match nothing",
                  "match the totals to the invoice", "summarise this"] { #expect(!OwlRegexCheck.isRegexRequest(q), "\(q)") }
    }

    @Test func guardPatternExtraction() {
        #expect(OwlRegexCheck.patterns(in: "Use `\\d+` or `/ab+c/i` here.") == ["\\d+", "ab+c"])
        #expect(OwlRegexCheck.patterns(in: "```python\nre.compile(r'x')\n```") == [])
        #expect(OwlRegexCheck.patterns(in: "```\n\\d+\n[a-z]+\n```") == ["\\d+", "[a-z]+"])
        #expect(OwlRegexCheck.patterns(in: "No pattern here.") == [])
        #expect(OwlRegexCheck.patterns(in: "^ERROR\\b").count == 1)
    }

    @Test func guardAnyMatchingPatternMakesTheAnswerPass() async throws {
        let a = "```\n^\\d{4}$\n\\d{4}-\\d{2}-\\d{2}\n```"
        let (o, e) = try await Self.ask(Self.qDate, [a])
        #expect(e.turns.count == 1)
        #expect(o.answer == a)
    }

    @Test func guardPatternSpanningLinesIsFound() async throws {
        // Matches only across a line break (with ^ per line): not a zero.
        let a = "`(?m)ip=10\\.0\\.0\\.5\\n^2026-03-14 08:09`"
        let (o, e) = try await Self.ask(Self.qError, [a])
        #expect(e.turns.count == 1)
        #expect(o.answer == a)
    }

    @Test func guardRetryThatSaysNothingKeepsTheFirstAnswerWithTheNote() async throws {
        let bad = "`^\\d{4}$`"
        let (o, e) = try await Self.ask(Self.qDate, [bad, "   "])
        #expect(e.turns.count == 2)
        #expect(o.answer.hasPrefix(bad))
        #expect(o.answer.contains(Self.note0))
    }

    @Test func guardHugeDocumentIsBoundedAndSaysTheCap() async throws {
        var doc = ""
        while doc.utf16.count < 1_500_000 { doc += "2026-03-14 08:01:12 INFO  filler line with some words in it\n" }
        doc += "UNIQUEWORD at the very end\n"
        let t0 = Date()
        let (o, e) = try await Self.ask("Write a regex that matches UNIQUEWORD.", ["`UNIQUE\\w+`"], doc: doc)
        #expect(Date().timeIntervalSince(t0) < 20)
        #expect(e.turns.count == 2)   // the word lies beyond the 200000-unit cap: unseen, so "matches nothing"
        #expect(o.answer.contains(Self.note0))
        #expect(o.answer.contains("200000"))
        let (_, c, _) = OwlRegexCheck.check(patterns: ["x"], in: doc)
        #expect(c.capped && c.linesScanned < 6_000)
    }

    @Test func guardLongLinesAreCut() {
        let line = String(repeating: "a", count: 5_000) + "ZZZ"
        let (o, c, _) = OwlRegexCheck.check(patterns: ["ZZZ"], in: line)
        #expect(c.capped)
        #expect(o == .none(invalid: false, withoutAnchors: nil))   // beyond the 2000-unit line cap
    }

    // MARK: GUARD: catastrophic backtracking

    /// Runs the check on its own thread and returns (wall seconds, thread CPU seconds, outcome) once it has returned.
    static func timed(_ pattern: String, _ doc: String) async -> (wall: Double, cpu: Double, outcome: OwlRegexCheck.Outcome) {
        await Task.detached {
            func cpu() -> Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e9 }
            let w0 = Date(), c0 = cpu()
            let (o, _, _) = OwlRegexCheck.check(patterns: [pattern], in: doc)
            return (Date().timeIntervalSince(w0), cpu() - c0, o)
        }.value
    }

    @Test func guardCatastrophicPatternOn100kLineFinishesWithinTheBudget() async {
        let doc = String(repeating: "a", count: 100_000) + "!"
        for p in ["(a+)+$", "(a|aa)+$"] {
            let r = await Self.timed(p, doc)
            print("CATASTROPHIC 100k \(p): wall \(r.wall) s cpu \(r.cpu) s outcome \(r.outcome)")
            #expect(r.wall < OwlRegexCheck.timeBudget + 2, "\(p)")
            #expect(r.cpu < OwlRegexCheck.timeBudget + 2, "\(p)")
        }
    }

    @Test func guardCatastrophicPatternThatTrulyBlowsUpIsInterrupted() async {
        // 40 a's and a "!": 2^40 steps without the cut; the progress report stops it. The check has returned (we await it).
        let doc = String(repeating: "a", count: 40) + "!"
        for p in ["(a+)+$", "(a|aa)+$", "(a*)*b"] {
            let r = await Self.timed(p, doc)
            print("CATASTROPHIC 40 \(p): wall \(r.wall) s cpu \(r.cpu) s outcome \(r.outcome)")
            #expect(r.wall < OwlRegexCheck.timeBudget + 2, "\(p)")
            #expect(r.cpu < OwlRegexCheck.timeBudget + 2, "\(p)")
        }
    }

    @Test func guardCatastrophicAnswerShowsCouldntCheckAndOneTurn() async throws {
        let doc = String(repeating: "a", count: 40) + "!"
        let (o, e) = try await Self.ask(Self.qDate, ["`(a+)+$`"], doc: doc)
        // Timed out (unknown), or the engine finished it: either way never a hang, never an error, answer shown.
        #expect(o.answer.hasPrefix("`(a+)+$`"))
        if o.answer.contains("couldn't check") { #expect(e.turns.count == 1) }
    }

    // MARK: GUARD: pool hygiene and cancel

    /// The scan runs on its own dispatch queue, not the cooperative pool: while activeProcessorCount + 2 catastrophic checks (more than the pool has threads) burn their 1.0 s
    /// budget, an unrelated async task still completes. Blocked pool threads would hold it for about the rest of the
    /// budget (~0.9 s); the margin asserted is 0.5 s of latency, which a busy machine's scheduling noise does not reach.
    @Test func guardCatastrophicChecksDoNotBlockTheCooperativePool() async {
        let doc = String(repeating: "a", count: 40) + "!"
        let n = ProcessInfo.processInfo.activeProcessorCount + 2   // more than the cooperative pool has threads: blocked pool threads would show
        let checks = (0..<n).map { _ in Task { await OwlRegexCheck.checkOffPool(["(a+)+$"], doc) } }
        try? await Task.sleep(nanoseconds: 100_000_000)   // let them all start burning
        let t0 = Date()
        // Same priority as the checks' old pool work (.utility): a higher-priority task can get an extra pool thread and hide a blocked pool.
        let late = await Task.detached(priority: .utility) { await Task.yield(); return Date().timeIntervalSince(t0) }.value
        print("POOL unrelated task latency with \(n) catastrophic checks running: \(late) s")
        #expect(late < 0.5)
        for c in checks { let r = await c.value; #expect(r.0 == .unchecked) }
    }

    /// Cancelling mid-scan (the flag set from another thread) stops the scan long before its budget (10 s here: only the
    /// flag can stop it); the scan closure has returned (we await its continuation) and says "couldn't check". The flag is
    /// set from a dispatch queue, not a pool task, so a busy cooperative pool (the whole suite runs in parallel) cannot delay
    /// it; the bound is 5 s against the 10 s budget.
    @Test func guardCancelStopsTheScanBeforeTheBudget() async {
        let doc = String(repeating: "a", count: 40) + "!"
        let flag = OwlRegexCheck.CancelFlag()
        let t0 = Date()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.15) { flag.set() }
        let r = await OwlRegexCheck.checkOffPool(["(a+)+$"], doc, budget: 10, flag: flag)
        let wall = Date().timeIntervalSince(t0)
        print("CANCEL scan returned after \(wall) s")
        #expect(r.0 == .unchecked)
        #expect(wall >= 0.1 && wall < 5)
        #expect(OwlRegexCheck.note(r.0, coverage: r.1)?.contains("couldn't check") == true)
    }

    /// Cancelling the asking task: `resolve` throws CancellationError long before the scan's budget (10 s here: only the cancel
    /// can stop it; it comes at 0.15 s from a dispatch queue; the bound is 5 s; the full suite under load measured 1.9 s).
    @Test func guardCancellingTheAskStopsResolveEarly() async {
        let doc = String(repeating: "a", count: 40) + "!"
        let t0 = Date()
        let task = Task { try await OwlRegexCheck.resolve(question: Self.qDate, answer: "`(a+)+$`", document: doc, budget: 10) { _ in nil } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.15) { task.cancel() }
        do { _ = try await task.value; Issue.record("expected CancellationError") } catch { #expect(error is CancellationError) }
        let wall = Date().timeIntervalSince(t0)
        print("CANCEL resolve returned after \(wall) s")
        #expect(wall < 5)
    }
}
