import Foundation
import Testing
@testable import CedricCore

/// Next / Previous in the find bar: past the match cap, in quick repeats,
/// and the Replace All message for too many matches.
@Suite struct FindStepTests {
    /// "a " 400 times: a one-letter match at every even offset (0, 2, ... 798).
    let spaced = String(repeating: "a ", count: 400)

    func capped() throws -> (NSRegularExpression, FindEngine.Found) {
        let re = try FindEngine.regex("a", FindOptions())
        let found = try FindEngine.boundedFind(re, in: spaced, timeLimit: 30, cap: 100)
        return (re, found)
    }

    // MARK: Past the cap

    /// FIX: the list stops at match 100 (offset 198); the caret is past it.
    @Test func nextPastTheCapGoesToTheTrueNextMatch() throws {
        let (re, found) = try capped()
        #expect(found.capped && found.ranges.last == NSRange(location: 198, length: 1))
        let r = try FindEngine.boundedStep(re, in: spaced, found: found, from: 301, backwards: false, timeLimit: 30)
        #expect(r == NSRange(location: 302, length: 1), "the next match after the caret, not the top of the file")
    }

    /// FIX: Previous past the cap goes to the true previous match.
    @Test func previousPastTheCapGoesToTheTrueMatchBefore() throws {
        let (re, found) = try capped()
        let r = try FindEngine.boundedStep(re, in: spaced, found: found, from: 301, backwards: true, timeLimit: 30)
        #expect(r == NSRange(location: 300, length: 1))
    }

    /// FIX: Previous from the top wraps to the file's true last match.
    @Test func previousFromTheTopWrapsToTheTrueLastMatch() throws {
        let (re, found) = try capped()
        let r = try FindEngine.boundedStep(re, in: spaced, found: found, from: 0, backwards: true, timeLimit: 30)
        #expect(r == NSRange(location: 798, length: 1))
    }

    /// GUARD: after the last match in the file, Next wraps to the first.
    @Test func nextAfterTheLastMatchWraps() throws {
        let (re, found) = try capped()
        let r = try FindEngine.boundedStep(re, in: spaced, found: found, from: 799, backwards: false, timeLimit: 30)
        #expect(r == NSRange(location: 0, length: 1))
    }

    /// GUARD: inside the listed part, and with a list that is not capped,
    /// the step is the list's pick.
    @Test func stepsInsideTheListAreThePick() throws {
        let (re, found) = try capped()
        for from in [0, 5, 100, 197] {
            #expect(try FindEngine.boundedStep(re, in: spaced, found: found, from: from, backwards: false, timeLimit: 30)
                    == FindEngine.pick(from: found.ranges, at: from), "forward \(from)")
        }
        let all = try FindEngine.boundedFind(re, in: spaced, timeLimit: 30)
        #expect(!all.capped)
        for from in [0, 5, 301, 799] {
            for back in [false, true] {
                #expect(try FindEngine.boundedStep(re, in: spaced, found: all, from: from, backwards: back, timeLimit: 30)
                        == FindEngine.next(re, in: spaced as NSString, from: from, backwards: back), "from \(from) back \(back)")
            }
        }
    }

    /// The step's own search stops at the time limit (Previous scans every match between the list's end and the caret).
    @Test func aStepPastTheCapStopsAtTheTimeLimit() throws {
        let (re, found) = try capped()
        final class Ticks: @unchecked Sendable { var t = 0.0; func now() -> TimeInterval { t += 1; return t } }
        let ticks = Ticks()
        #expect(throws: FindEngine.FindError.timedOut) {
            _ = try FindEngine.boundedStep(re, in: spaced, found: found, from: 301, backwards: true, timeLimit: 2, now: ticks.now)
        }
    }

    // MARK: Caret inside a match (astra-381)

    /// "1234 5678": matches of `\d+` at {0,4} and {5,4}. The step is `boundedStep`, as the editor's Next / Previous.
    func digitsStep(_ from: Int, backwards: Bool) throws -> NSRange? {
        let text = "1234 5678"
        let re = try FindEngine.regex("\\d+", FindOptions(regex: true))
        let found = try FindEngine.boundedFind(re, in: text, timeLimit: 30)
        #expect(found.ranges == [NSRange(location: 0, length: 4), NSRange(location: 5, length: 4)] && !found.capped)
        return try FindEngine.boundedStep(re, in: text, found: found, from: from, backwards: backwards, timeLimit: 30)
    }

    /// FIX (pins today's behaviour): Next from a caret inside `1234` goes to the next whole match, never to `34`.
    @Test func nextFromInsideAMatchGoesToTheNextWholeMatch() throws {
        for from in [1, 2, 3] {
            #expect(try digitsStep(from, backwards: false) == NSRange(location: 5, length: 4), "caret at \(from)")
        }
    }

    /// FIX (pins today's behaviour): Previous from a caret inside the only earlier match skips it (as Next skips the
    /// match the caret is in), so it wraps to the last match; never to `12`. By design (HK-47 2026-12-11).
    @Test func previousFromInsideTheFirstMatchWrapsToTheLastMatch() throws {
        for from in [1, 2, 3] {
            #expect(try digitsStep(from, backwards: true) == NSRange(location: 5, length: 4), "caret at \(from)")
        }
    }

    /// FIX (pins today's behaviour): Previous from inside the second match goes to the first whole match, not `56`.
    @Test func previousFromInsideALaterMatchGoesToTheEarlierWholeMatch() throws {
        for from in [6, 7, 8] {
            #expect(try digitsStep(from, backwards: true) == NSRange(location: 0, length: 4), "caret at \(from)")
        }
    }

    /// FIX (pins today's behaviour): a caret exactly at a match start: Next takes that match (location >= from),
    /// Previous takes the one before it (a match must end at or before the caret).
    @Test func caretAtAMatchStartNextTakesItAndPreviousTakesTheEarlierOne() throws {
        #expect(try digitsStep(5, backwards: false) == NSRange(location: 5, length: 4))
        #expect(try digitsStep(5, backwards: true) == NSRange(location: 0, length: 4))
        #expect(try digitsStep(0, backwards: false) == NSRange(location: 0, length: 4))
    }

    // MARK: FindEngine.next follows the editor's rule (findengine-next-01)

    /// FIX: `FindEngine.next` goes where `boundedStep` goes (a match starts at or after the caret, a whole match
    /// only): from a caret inside `1234` it returns the next whole match {5,4}, never the suffix `34`.
    @Test func findEngineNextFromInsideAMatchGoesToTheNextWholeMatch() throws {
        let text = "1234 5678" as NSString
        let re = try FindEngine.regex("\\d+", FindOptions(regex: true))
        for from in [1, 2, 3] {
            #expect(FindEngine.next(re, in: text, from: from) == NSRange(location: 5, length: 4), "caret at \(from)")
        }
    }

    /// FIX: backwards, FindEngine.next from inside `5678` returns the earlier whole match {0,4}, not a prefix such as `56`;
    /// from inside `1234` it wraps to the last match {5,4} (the match the caret is in is skipped), as `boundedStep` does.
    @Test func findEngineNextBackwardsFromInsideAMatchGoesToTheEarlierWholeMatch() throws {
        let text = "1234 5678" as NSString
        let re = try FindEngine.regex("\\d+", FindOptions(regex: true))
        for from in [6, 7, 8] {
            #expect(FindEngine.next(re, in: text, from: from, backwards: true) == NSRange(location: 0, length: 4), "caret at \(from)")
        }
        for from in [1, 2, 3] {
            #expect(FindEngine.next(re, in: text, from: from, backwards: true) == NSRange(location: 5, length: 4), "caret at \(from)")
        }
    }

    /// GUARD: from every caret position, both directions, with and without wrap, FindEngine.next equals the editor's
    /// boundedStep (wrap off compared with `pick`, which boundedStep uses and has no wrap-off flag of its own).
    @Test func findEngineNextAgreesWithBoundedStepFromEveryCaret() throws {
        let text = "1234 5678 90"
        let ns = text as NSString
        let re = try FindEngine.regex("\\d+", FindOptions(regex: true))
        let found = try FindEngine.boundedFind(re, in: text, timeLimit: 30)
        for from in 0...ns.length {
            for back in [false, true] {
                #expect(FindEngine.next(re, in: ns, from: from, backwards: back)
                        == (try FindEngine.boundedStep(re, in: text, found: found, from: from, backwards: back, timeLimit: 30)), "from \(from) back \(back)")
                #expect(FindEngine.next(re, in: ns, from: from, backwards: back, wrap: false)
                        == FindEngine.pick(from: found.ranges, at: from, backwards: back, wrap: false), "no wrap from \(from) back \(back)")
            }
        }
    }

    // MARK: Quick repeats

    /// The controller's model of the bar: a press that is told to start takes
    /// the caret as it is then (replacing a search still running); a result
    /// selects its match and starts the next queued press from there.
    /// (`sel` is the selection; Next goes from its end, Previous from its start.)
    final class Bar {
        let text = "ab ab ab ab ab" as NSString
        let re: NSRegularExpression
        let found: [NSRange]
        var sel = NSRange(location: 0, length: 0)
        func origin(_ backwards: Bool) -> Int { backwards ? sel.location : NSMaxRange(sel) }
        var stepper = FindStepper()
        var running: (backwards: Bool, from: Int)?
        init() throws {
            re = try FindEngine.regex("ab", FindOptions())
            found = FindEngine.matches(re, in: text).map(\.range)
        }
        func press(backwards: Bool = false) {
            if stepper.press(backwards: backwards) == .start { running = (backwards, origin(backwards)) }
        }
        func arrive() {
            guard let job = running else { return }
            running = nil
            if let r = FindEngine.pick(from: found, at: job.from, backwards: job.backwards) { sel = r }
            if let next = stepper.finished() { running = (next, origin(next)) }
        }
        func drain() { while running != nil { arrive() } }
    }

    /// FIX: two quick presses advance two matches.
    @Test func twoQuickPressesAdvanceTwoMatches() throws {
        let bar = try Bar()
        bar.press(); bar.press()
        bar.drain()
        #expect(bar.sel == NSRange(location: 3, length: 2), "on the second match")
    }

    /// FIX: five quick presses, five matches; a reversal in the middle too.
    @Test func manyQuickPressesAndAReversalEachCountOnce() throws {
        let bar = try Bar()
        for _ in 0..<5 { bar.press() }
        bar.drain()
        #expect(bar.sel == NSRange(location: 12, length: 2), "on the fifth match")
        let back = try Bar()
        back.press(); back.press(); back.press(backwards: true)
        back.drain()
        #expect(back.sel == NSRange(location: 0, length: 2), "forward, forward, back: on the first match")
    }

    /// GUARD: one press advances one match, and a press after the result is a fresh one.
    @Test func aSinglePressAdvancesOnce() throws {
        let bar = try Bar()
        bar.press(); bar.arrive()
        #expect(bar.sel == NSRange(location: 0, length: 2))
        bar.press(); bar.arrive()
        #expect(bar.sel == NSRange(location: 3, length: 2))
    }

    /// GUARD: after a reset (the text changed, a keystroke in the bar) the
    /// queued presses are gone and the next press starts.
    @Test func resetDropsQueuedPresses() {
        var s = FindStepper()
        #expect(s.press(backwards: false) == .start)
        #expect(s.press(backwards: false) == .queued)
        s.reset()
        #expect(s.finished() == nil)
        #expect(s.press(backwards: false) == .start)
    }

    /// FIX: two presses queued behind a running step, then the text changes
    /// (the step searches again): the queued presses are dropped, the step stays running.
    @Test func aTextChangeDropsTheQueuedPresses() {
        var s = FindStepper()
        #expect(s.press(backwards: false) == .start)
        #expect(s.press(backwards: false) == .queued)
        #expect(s.press(backwards: true) == .queued)
        s.textChanged()
        #expect(s.queued.isEmpty)
        #expect(s.running, "the restarted step is still the one running")
        #expect(s.press(backwards: false) == .queued, "a press now waits for it, not a second search")
        #expect(s.finished() == false, "only that press runs after it")
        #expect(s.finished() == nil)
    }

    /// GUARD: with no text change the queued presses all run, in order.
    @Test func withoutATextChangeQueuedPressesStillRun() {
        var s = FindStepper()
        #expect(s.press(backwards: false) == .start)
        #expect(s.press(backwards: false) == .queued)
        #expect(s.press(backwards: true) == .queued)
        #expect(s.finished() == false)
        #expect(s.finished() == true)
        #expect(s.finished() == nil)
        #expect(!s.running)
    }

    // MARK: Replace All

    /// FIX: past the 1,000,000 cap, the bar says nothing was replaced.
    @Test func replaceAllOverTheCapSaysNothingWasReplaced() {
        #expect(FindEngine.replaceAllMessage(for: FindEngine.FindError.tooManyMatches)
                == "Too many matches, so nothing was replaced. Make the expression more specific.")
    }

    /// GUARD: the other outcomes keep their messages.
    @Test func replaceAllKeepsTheOtherMessages() {
        #expect(FindEngine.replaceAllMessage(for: FindEngine.FindError.timedOut) == FindEngine.message(for: FindEngine.FindError.timedOut))
        #expect(FindEngine.replaceAllMessage(for: FindEngine.FindError.cancelled) == nil)
        #expect(FindEngine.message(for: FindEngine.FindError.tooManyMatches) == "Too many matches. Make the expression more specific.")
    }
}
