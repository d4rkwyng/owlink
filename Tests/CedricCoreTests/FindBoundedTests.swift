import Foundation
import Testing
@testable import CedricCore

/// What the Mac find bar and Replace All run: off the main thread, within a
/// time limit and a match cap. A catastrophic pattern or a huge match count
/// ends in a clear state (a message in the bar), never a hang, and Replace
/// All never applies a partial result.
@Suite(.offPool) struct FindBoundedTests {
    /// 22 a's and no b: `(a+)+b` backtracks about four million steps, with ICU
    /// reporting progress every few thousand of them. (Kept small so that the
    /// unbounded code, which the test run on main exercises, still finishes.)
    let catastrophic = String(repeating: "a", count: 22)
    let pathological = FindOptions(regex: true)

    /// A clock that advances 1 s per look, so a time limit is reached after a
    /// fixed number of ICU progress callbacks and never by the wall clock.
    final class Ticks: @unchecked Sendable {
        var t = 0.0
        func now() -> TimeInterval { t += 1; return t }
    }

    // MARK: FIX

    @Test func catastrophicFindTimesOut() throws {
        let re = try FindEngine.regex("(a+)+b", pathological)
        let ticks = Ticks()
        #expect(throws: FindEngine.FindError.timedOut) {
            _ = try FindEngine.boundedFind(re, in: catastrophic, timeLimit: 2, now: ticks.now)
        }
    }

    @Test func catastrophicReplaceAllTimesOutAndReplacesNothing() throws {
        let re = try FindEngine.regex("(a+)+b", pathological)
        let ticks = Ticks()
        #expect(throws: FindEngine.FindError.timedOut) {
            _ = try FindEngine.boundedReplaceAll(re, in: catastrophic, template: "x", options: pathological,
                                                 lineBreaks: nil, timeLimit: 2, now: ticks.now)
        }
    }

    @Test func hugeMatchCountFindStopsAtTheCap() throws {
        let re = try FindEngine.regex("a", FindOptions())
        let found = try FindEngine.boundedFind(re, in: String(repeating: "a", count: 5000), timeLimit: 30, cap: 100)
        #expect(found.capped)
        #expect(found.ranges.count == 100)
    }

    @Test func hugeMatchCountReplaceAllRefusesAndReplacesNothing() throws {
        let re = try FindEngine.regex("a", FindOptions())
        #expect(throws: FindEngine.FindError.tooManyMatches) {
            _ = try FindEngine.boundedReplaceAll(re, in: String(repeating: "a", count: 5000), template: "b",
                                                 options: FindOptions(), lineBreaks: nil, timeLimit: 30, cap: 100)
        }
    }

    @Test func aCancelledReplaceAllReplacesNothing() throws {
        let re = try FindEngine.regex("a", FindOptions())
        #expect(throws: FindEngine.FindError.cancelled) {
            _ = try FindEngine.boundedReplaceAll(re, in: "aaa", template: "b", options: FindOptions(),
                                                 lineBreaks: nil, timeLimit: 30, isCancelled: { true })
        }
    }

    @Test func messagesSayWhatHappened() {
        #expect(FindEngine.message(for: FindEngine.FindError.timedOut) == "The search took too long. Try a simpler expression.")
        #expect(FindEngine.message(for: FindEngine.FindError.tooManyMatches) == "Too many matches. Make the expression more specific.")
        #expect(FindEngine.message(for: FindEngine.FindError.invalidPattern("(")) == "Invalid pattern")
        #expect(FindEngine.message(for: FindEngine.FindError.cancelled) == nil)
        #expect(FindEngine.message(for: FindEngine.FindError.emptyPattern) == nil)
    }

    /// The seam the bar runs through: `start` returns before the work is done
    /// (the caller, the main thread in the app, is not held), the work runs on
    /// the queue given and not on the caller's thread, and the result comes
    /// back on the delivery queue.
    @Test func theSearchRunsOffTheCallingThreadAndTheCallerIsNotHeld() {
        let caller = Thread.current
        let work = DispatchQueue(label: "test.find.work")
        let back = DispatchQueue(label: "test.find.back")
        let gate = DispatchSemaphore(value: 0)
        let done = DispatchSemaphore(value: 0)
        let backKey = DispatchSpecificKey<Bool>()
        back.setSpecific(key: backKey, value: true)
        final class Box: @unchecked Sendable { var workThread: Thread?; var sawGate = false; var got: Int?; var deliveredOnBack = false }
        let box = Box()
        FindJob.start(token: FindCancelToken(), on: work, deliverOn: back, work: { () -> Int in
            box.workThread = Thread.current
            // Released only after `start` has returned to the caller.
            box.sawGate = gate.wait(timeout: .now() + 2) == .success
            return 7
        }, deliver: { r in
            box.got = try? r.get()
            box.deliveredOnBack = DispatchQueue.getSpecific(key: backKey) == true
            done.signal()
        })
        gate.signal()
        #expect(done.wait(timeout: .now() + 5) == .success)
        #expect(box.workThread !== caller, "the work ran on the caller's thread")
        #expect(box.sawGate, "start did not return until the work was done")
        #expect(box.got == 7)
        #expect(box.deliveredOnBack)
    }

    /// A search stopped (a new keystroke, the bar closed) delivers nothing.
    @Test func aCancelledSearchDeliversNothing() {
        let token = FindCancelToken()
        let work = DispatchQueue(label: "test.find.work2")
        let back = DispatchQueue(label: "test.find.back2")
        let started = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        final class Box: @unchecked Sendable { var delivered = false }
        let box = Box()
        FindJob.start(token: token, on: work, deliverOn: back, work: { () -> Int in
            started.signal()
            token.cancel()
            finished.signal()
            return 1
        }, deliver: { _ in box.delivered = true })
        _ = started.wait(timeout: .now() + 5)
        _ = finished.wait(timeout: .now() + 5)
        // Whatever was queued behind the work on the delivery queue has run.
        back.sync {}
        #expect(!box.delivered)
    }

    // MARK: GUARD

    @Test func normalFindGivesTheSameMatches() throws {
        let text = "one two\nthree two one\nfour\nTWO two\n"
        for (pattern, opts) in [("two", FindOptions()), ("t\\w+", FindOptions(regex: true)),
                                ("two", FindOptions(caseSensitive: true)), ("^f.*$", FindOptions(regex: true))] {
            let re = try FindEngine.regex(pattern, opts)
            let found = try FindEngine.boundedFind(re, in: text, timeLimit: 5)
            #expect(found.ranges == FindEngine.matches(re, in: text as NSString).map(\.range), "pattern \(pattern)")
            #expect(!found.capped)
        }
    }

    @Test func normalReplaceAllGivesTheSameResult() throws {
        let text = "one two\nthree two one\nfour\nTWO two\n"
        for (pattern, template, opts) in [("two", "2", FindOptions()),
                                         ("(t)(w)o", "$2$1", FindOptions(regex: true)),
                                         ("two", "2", FindOptions(caseSensitive: true)),
                                         ("^f.*$", "", FindOptions(regex: true))] {
            let re = try FindEngine.regex(pattern, opts)
            let (expected, n) = try FindEngine.replaceAll(in: text, pattern: pattern, with: template, options: opts)
            let plan = try #require(try FindEngine.boundedReplaceAll(re, in: text, template: template, options: opts,
                                                                    lineBreaks: nil, timeLimit: 5))
            #expect((text as NSString).replacingCharacters(in: plan.edit.span, with: plan.edit.text) == expected, "pattern \(pattern)")
            #expect(plan.count == n)
        }
        let none = try FindEngine.boundedReplaceAll(try FindEngine.regex("zzz", FindOptions()), in: text, template: "",
                                                    options: FindOptions(), lineBreaks: nil, timeLimit: 5)
        #expect(none == nil)
    }

    /// A mixed file keeps each break kind through Replace All, as before.
    @Test func replaceAllKeepsAMixedFilesBreaks() throws {
        let (text, breaks) = LineBreaks.read("a one\r\nb one\nc one\r\n", dominant: .crlf)
        let re = try FindEngine.regex("one", FindOptions())
        let ns = text as NSString
        let found = FindEngine.matches(re, in: ns).map(\.range)
        let expected = LineBreaks.replaceAllEdit(in: ns, matches: found, replacements: ["1\n2", "1\n2", "1\n2"], breaks: breaks)
        let plan = try #require(try FindEngine.boundedReplaceAll(re, in: text, template: "1\n2", options: FindOptions(),
                                                                lineBreaks: breaks, timeLimit: 5))
        #expect(plan.edit.span == expected.span)
        #expect(plan.edit.text == expected.text)
        #expect(plan.edit.kinds == expected.kinds)
    }

    /// One edit over one span from the first match to the last: one undo step.
    @Test func replaceAllIsOneSpan() throws {
        let text = "xx a yy a zz a ww"
        let re = try FindEngine.regex("a", FindOptions())
        let plan = try #require(try FindEngine.boundedReplaceAll(re, in: text, template: "b", options: FindOptions(),
                                                                lineBreaks: nil, timeLimit: 5))
        #expect(plan.edit.span == NSRange(location: 3, length: 11))
        #expect(plan.edit.text == "b yy b zz b")
        #expect(plan.count == 3)
    }

    @Test func cancelTokenStopsASearch() throws {
        let token = FindCancelToken()
        #expect(!token.isCancelled)
        token.cancel()
        #expect(token.isCancelled)
        #expect(throws: FindEngine.FindError.cancelled) {
            _ = try FindEngine.boundedMatches(try FindEngine.regex("a", FindOptions()), in: "aaa", isCancelled: { token.isCancelled })
        }
    }

    /// `pick` goes where `next` goes, from a list already searched.
    @Test func pickGoesToTheNextAndPreviousMatchAndWraps() throws {
        let text = "ab ab ab" as NSString
        let re = try FindEngine.regex("ab", FindOptions(regex: true))
        let found = FindEngine.matches(re, in: text).map(\.range)
        for from in 0...text.length {
            #expect(FindEngine.pick(from: found, at: from) == FindEngine.next(re, in: text, from: from), "forward \(from)")
            #expect(FindEngine.pick(from: found, at: from, backwards: true) == FindEngine.next(re, in: text, from: from, backwards: true), "backward \(from)")
            #expect(FindEngine.pick(from: found, at: from, wrap: false) == FindEngine.next(re, in: text, from: from, wrap: false), "forward no wrap \(from)")
            #expect(FindEngine.pick(from: found, at: from, backwards: true, wrap: false) == FindEngine.next(re, in: text, from: from, backwards: true, wrap: false), "backward no wrap \(from)")
        }
        #expect(FindEngine.pick(from: [], at: 0) == nil)
    }
}
