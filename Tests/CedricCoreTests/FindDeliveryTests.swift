import Foundation
import Testing
@testable import CedricCore

/// The Mac find bar's searches run off the main thread (FindJob), so their
/// results arrive after the user asked. These are the 0.7.3 regressions of
/// that move (astra-741, 744, 745, 746) and Bookmark All Matches' unbounded
/// search (astra-732): what a late result may still do. The controller
/// (Sources/CedricApp, not linkable from tests) is checked in two ways:
/// its decisions are made by the core functions tested here, and the
/// `wired` tests read its source to see that it calls them.
@Suite struct FindDeliveryTests {
    // MARK: Source of the app (not linkable from tests)

    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private static func source(_ path: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    /// The body of the function whose declaration contains `signature`,
    /// from its first `{` to the matching `}` (nil if not found).
    static func body(of signature: String, in source: String) -> String? {
        guard let start = source.range(of: signature) else { return nil }
        guard let open = source[start.upperBound...].firstIndex(of: "{") else { return nil }
        var depth = 0
        var i = open
        while i < source.endIndex {
            let c = source[i]
            if c == "{" { depth += 1 }
            if c == "}" {
                depth -= 1
                if depth == 0 { return String(source[open...i]) }
            }
            i = source.index(after: i)
        }
        return nil
    }

    static let controller = "Sources/CedricApp/EditorWindowController.swift"
    static let editing = "Sources/CedricApp/EditingFeatures.swift"

    // MARK: astra-741: incremental find selects with the caret as it is at delivery

    /// "one cat two cat": "cat" at 4 and 12.
    let catText = "one cat two cat"
    let cats = [NSRange(location: 4, length: 3), NSRange(location: 12, length: 3)]

    /// FIX: the user clicked at the end of the text before the search came back: no selection.
    @Test func incrementalAfterTheCaretMovedSelectsNothing_FIX741() {
        let started = FindOrigin(selection: NSRange(location: 0, length: 0), revision: 7)
        let now = FindOrigin(selection: NSRange(location: 15, length: 0), revision: 7)
        #expect(FindDelivery.incrementalSelection(from: cats, started: started, now: now) == nil,
                "the selection moved after the search started: only the count changes")
    }

    /// FIX: the user typed in the text (the caret is back where it was, the text is not).
    @Test func incrementalAfterTypingSelectsNothing_FIX741() {
        let started = FindOrigin(selection: NSRange(location: 0, length: 0), revision: 7)
        let now = FindOrigin(selection: NSRange(location: 0, length: 0), revision: 8)
        #expect(FindDelivery.incrementalSelection(from: cats, started: started, now: now) == nil,
                "the text changed after the search started: only the count changes")
    }

    /// FIX: the controller asks this before it selects, and captures the
    /// origin when the user types in the bar (before the typing pause), not
    /// when the search starts or arrives.
    @Test func incrementalFindIsWired_FIX741() throws {
        let src = try Self.source(Self.controller)
        let finish = try #require(Self.body(of: "func finishFind(", in: src))
        #expect(finish.contains("FindDelivery.incrementalSelection("), "finishFind selects through FindDelivery.incrementalSelection")
        let changed = try #require(Self.body(of: "func findChanged(", in: src))
        #expect(changed.contains("findOrigin()"), "findChanged captures the origin at the keystroke")
    }

    /// GUARD: nothing changed: the first match at or after the selection is selected, as before.
    @Test func incrementalWithNothingChangedSelectsTheNextMatch_GUARD741() {
        let at5 = FindOrigin(selection: NSRange(location: 5, length: 0), revision: 3)
        #expect(FindDelivery.incrementalSelection(from: cats, started: at5, now: at5) == cats[1])
        let at0 = FindOrigin(selection: NSRange(location: 0, length: 0), revision: 3)
        #expect(FindDelivery.incrementalSelection(from: cats, started: at0, now: at0) == cats[0])
        let atEnd = FindOrigin(selection: NSRange(location: 15, length: 0), revision: 3)
        #expect(FindDelivery.incrementalSelection(from: cats, started: atEnd, now: atEnd) == cats[0], "wraps, as pick does")
        #expect(FindDelivery.incrementalSelection(from: [], started: at0, now: at0) == nil)
    }

    // MARK: astra-744: closing the window leaves its search running

    /// FIX: windowWillClose cancels the find bar's search (its token).
    @Test func closingTheWindowCancelsTheFind_FIX744() throws {
        let src = try Self.source(Self.controller)
        let close = try #require(Self.body(of: "func windowWillClose(", in: src))
        #expect(close.contains("cancelFind()"), "windowWillClose calls cancelFind()")
        let cancel = try #require(Self.body(of: "private func cancelSearchJobs(", in: src))
        #expect(cancel.contains("findToken?.cancel()"), "cancelFind cancels the running search's token")
    }

    // MARK: astra-745: Replace All over a reload that changed only the break kinds

    /// A tab, as far as Replace All touches it: the text, its mixed breaks,
    /// and what a save writes (LineBreaks.output). `apply` is what
    /// replaceAsOneStep and trackLineBreaks do with a plan.
    struct Tab {
        var text: String
        var breaks: LineBreaks
        var written: String { breaks.output(text) }
        mutating func apply(_ edit: LineBreaks.ReplaceAllEdit) {
            let ns = NSMutableString(string: text)
            ns.replaceCharacters(in: edit.span, with: edit.text)
            text = ns as String
            let now = NSRange(location: edit.span.location, length: (edit.text as NSString).length)
            _ = breaks.replace(edit.span, newLength: now.length)
            if let kinds = edit.kinds { breaks.place(kinds, newlinesIn: now, of: ns) }
        }
    }

    let mixedA = "a one\r\nb one\nc one\r\n"
    /// The same lines, another program changed only which break is LF.
    let mixedB = "a one\nb one\r\nc one\r\n"

    func plan(_ text: String, _ breaks: LineBreaks) throws -> FindEngine.ReplacePlan {
        let re = try FindEngine.regex("one", FindOptions())
        return try #require(try FindEngine.boundedReplaceAll(re, in: text, template: "1", options: FindOptions(),
                                                             lineBreaks: breaks, timeLimit: 5))
    }

    /// FIX: the reload changed only the break kinds (the text is equal):
    /// nothing is applied and the reloaded breaks stay as the file has them.
    @Test func replaceAllAfterABreaksOnlyReloadAppliesNothing_FIX745() throws {
        let (text, before) = LineBreaks.read(mixedA, dominant: .crlf)
        let plan = try plan(text, before)
        let (reloaded, after) = LineBreaks.read(mixedB, dominant: .crlf)
        #expect(reloaded == text, "the reload left the text equal")
        #expect(after != before, "only the break kinds changed")
        let applies = FindDelivery.replaceAllApplies(startText: text, startBreaks: before,
                                                     nowText: reloaded as NSString, nowBreaks: after)
        #expect(!applies, "a plan made for other breaks is refused")
        var tab = Tab(text: reloaded, breaks: after)
        if applies { tab.apply(plan.edit) }
        #expect(tab.written == mixedB, "the tab still writes the reloaded file's breaks")
    }

    /// FIX: the controller refuses through this check.
    @Test func replaceAllChecksTheBreaksIsWired_FIX745() throws {
        let src = try Self.source(Self.controller)
        let finish = try #require(Self.body(of: "func finishReplaceAll(", in: src))
        #expect(finish.contains("FindDelivery.replaceAllApplies("), "finishReplaceAll asks FindDelivery.replaceAllApplies")
    }

    /// GUARD: no reload: Replace All applies and keeps each break as it was.
    @Test func replaceAllWithoutAReloadAppliesAndKeepsTheBreaks_GUARD745() throws {
        let (text, breaks) = LineBreaks.read(mixedA, dominant: .crlf)
        let plan = try plan(text, breaks)
        #expect(FindDelivery.replaceAllApplies(startText: text, startBreaks: breaks, nowText: text as NSString, nowBreaks: breaks))
        var tab = Tab(text: text, breaks: breaks)
        tab.apply(plan.edit)
        #expect(tab.written == "a 1\r\nb 1\nc 1\r\n")
        #expect(FindDelivery.replaceAllApplies(startText: "x\n", startBreaks: nil, nowText: "x\n", nowBreaks: nil), "a file with one kind of break")
        #expect(!FindDelivery.replaceAllApplies(startText: text, startBreaks: breaks, nowText: "other" as NSString, nowBreaks: breaks),
                "a changed text is still refused")
    }

    // MARK: astra-746: a second Replace press before the step returns replaces nothing

    /// The controller's model of Replace: a press replaces the selection if
    /// it is exactly a match, then starts a step (Next) from the caret; a
    /// press while a step runs waits for it (FindStepper). A step's result
    /// selects its match; the next waiting press runs from there.
    final class ReplaceBar {
        let text: NSMutableString
        let re: NSRegularExpression
        let template = "dog"
        var sel: NSRange
        /// Every change to the text moves it (EditorDocument.textRevision).
        var revision = 0
        var stepper = FindStepper()
        /// The running step: its direction, where it searches from, and the
        /// selection and revision it started with.
        var running: (backwards: Bool, from: Int, origin: FindOrigin)?
        var replacedAt: [Int] = []
        /// What the bar last said about a step (nil: the count only).
        var status: String?
        init(_ text: String, sel: NSRange) throws {
            self.text = NSMutableString(string: text)
            self.sel = sel
            re = try FindEngine.regex("cat", FindOptions())
        }
        func origin(_ backwards: Bool) -> Int { backwards ? sel.location : NSMaxRange(sel) }
        var findOrigin: FindOrigin { FindOrigin(selection: sel, revision: revision) }
        func startStep(_ backwards: Bool) { running = (backwards, origin(backwards), findOrigin) }
        func pressNext(backwards: Bool = false) {
            if stepper.press(backwards: backwards) == .start { startStep(backwards) }
        }
        /// The user clicks in the text (not a selection the bar made).
        func click(_ r: NSRange) { sel = r }
        func pressReplace() {
            if stepper.pressReplace() == .start { replaceAndStep() }
        }
        func replaceAndStep() {
            if FindEngine.match(re, in: text, exactly: sel) != nil {
                text.replaceCharacters(in: sel, with: template)
                revision += 1
                replacedAt.append(sel.location)
                sel = NSRange(location: sel.location + (template as NSString).length, length: 0)
            }
            startStep(false)
        }
        func arrive() {
            guard let job = running else { return }
            running = nil
            // As the result arrives, before the bar selects its match.
            let now = findOrigin
            let found = FindEngine.matches(re, in: text).map(\.range)
            let target = FindEngine.pick(from: found, at: job.from, backwards: job.backwards)
            switch FindDelivery.stepOutcome(target: target, started: job.origin, now: now) {
            case .select(let r): sel = r
            case .notFound: break
            case .moved(let why): status = why
            }
            switch stepper.finishedStep(started: job.origin, now: now) {
            case .replace?: replaceAndStep()
            case .next?: startStep(false)
            case .previous?: startStep(true)
            case nil: break
            }
        }
        func drain() { var n = 0; while running != nil, n < 100 { arrive(); n += 1 } }
    }

    /// FIX: two Replace presses before the first step returns: two matches
    /// replaced, each once, in order; the third is selected.
    @Test func twoQuickReplacePressesReplaceTwoMatches_FIX746() throws {
        let bar = try ReplaceBar("cat cat cat", sel: NSRange(location: 0, length: 3))
        bar.pressReplace(); bar.pressReplace()
        bar.drain()
        #expect(bar.text as String == "dog dog cat")
        #expect(bar.replacedAt == [0, 4], "each match replaced once, in order")
        #expect(bar.sel == NSRange(location: 8, length: 3), "on the third match")
    }

    /// FIX: Next then Replace before the step returns: the Replace waits and
    /// replaces the match Next went to.
    @Test func replaceAfterAQuickNextReplacesWhereNextWent_FIX746() throws {
        let bar = try ReplaceBar("cat cat cat", sel: NSRange(location: 0, length: 0))
        bar.pressNext(); bar.pressReplace()
        bar.drain()
        #expect(bar.text as String == "dog cat cat")
        #expect(bar.replacedAt == [0])
        #expect(bar.sel == NSRange(location: 4, length: 3))
    }

    /// FIX: the controller's Replace goes through the stepper and runs a
    /// waiting Replace when a step arrives.
    @Test func replacePressesQueueIsWired_FIX746() throws {
        let src = try Self.source(Self.controller)
        let replace = try #require(Self.body(of: "private func replaceOne(", in: src))
        #expect(replace.contains("findStepper.pressReplace()"), "replaceOne presses through the stepper")
        let finish = try #require(Self.body(of: "func finishFind(", in: src))
        #expect(finish.contains("findStepper.finishedStep("), "finishFind runs the next waiting press of any kind")
    }

    /// FIX: Next is searching, the user clicks elsewhere in the text, then
    /// presses Replace: the step's match (found from where the caret was) is
    /// selected as Next does, but the queued Replace does not run on it: the
    /// user never saw it selected when they pressed.
    @Test func replaceQueuedAfterTheUserMovedReplacesNothing_FIX746b() throws {
        let bar = try ReplaceBar("cat cat cat", sel: NSRange(location: 0, length: 0))
        bar.pressNext()
        bar.click(NSRange(location: 8, length: 0))
        bar.pressReplace()
        bar.drain()
        #expect(bar.text as String == "cat cat cat", "nothing replaced")
        #expect(bar.replacedAt.isEmpty)
        #expect(bar.sel == NSRange(location: 8, length: 0), "the step selects nothing after the user moved (741's rule)")
        #expect(!bar.stepper.running, "the queued presses are gone")
    }

    /// FIX: the same with a text edit by the user instead of a click.
    @Test func replaceQueuedAfterTheUserTypedReplacesNothing_FIX746b() throws {
        let bar = try ReplaceBar("cat cat cat", sel: NSRange(location: 0, length: 0))
        bar.pressNext()
        bar.revision += 1 // a key typed (and undone) in the text, same caret
        bar.pressReplace()
        bar.drain()
        #expect(bar.text as String == "cat cat cat", "nothing replaced")
    }

    /// FIX: the controller passes the step's start and the state at
    /// delivery (read before it selects) to the stepper.
    @Test func replaceQueueDropIsWired_FIX746b() throws {
        let src = try Self.source(Self.controller)
        let finish = try #require(Self.body(of: "func finishFind(", in: src))
        #expect(finish.contains("findStepper.finishedStep(started:"), "finishFind drops the queue when the user moved")
    }

    // MARK: astra-741 on the Next / Previous path: a step delivered after the user moved

    static let movedMessage = "The selection moved during the search, so no match was selected. Search again to go to it."

    /// FIX: press Next, the user moves the caret (no typing), the step
    /// arrives: the selection stays where the user put it and the bar says why.
    @Test func nextAfterTheCaretMovedSelectsNothing_FIX741step() throws {
        let bar = try ReplaceBar("cat cat cat", sel: NSRange(location: 0, length: 0))
        bar.pressNext()
        bar.click(NSRange(location: 6, length: 0))
        bar.drain()
        #expect(bar.sel == NSRange(location: 6, length: 0), "the selection is unchanged")
        #expect(bar.status == Self.movedMessage)
        #expect(!bar.stepper.running)
    }

    /// FIX: press Next, the user types (same caret), the step arrives: no selection change.
    @Test func nextAfterTypingSelectsNothing_FIX741step() throws {
        let bar = try ReplaceBar("cat cat cat", sel: NSRange(location: 0, length: 0))
        bar.pressNext()
        bar.revision += 1
        bar.drain()
        #expect(bar.sel == NSRange(location: 0, length: 0), "the selection is unchanged")
        #expect(bar.status == Self.movedMessage)
    }

    /// FIX: the decision itself, both ways a user moves.
    @Test func stepOutcomeAfterAMoveIsNoSelection_FIX741step() {
        let t = NSRange(location: 4, length: 3)
        let started = FindOrigin(selection: NSRange(location: 0, length: 0), revision: 2)
        #expect(FindDelivery.stepOutcome(target: t, started: started, now: FindOrigin(selection: NSRange(location: 9, length: 0), revision: 2))
                == .moved(Self.movedMessage))
        #expect(FindDelivery.stepOutcome(target: t, started: started, now: FindOrigin(selection: NSRange(location: 0, length: 0), revision: 3))
                == .moved(Self.movedMessage))
        #expect(FindDelivery.stepOutcome(target: nil, started: started, now: FindOrigin(selection: NSRange(location: 9, length: 0), revision: 2))
                == .moved(Self.movedMessage), "moved wins over not found: nothing to beep at twice")
    }

    /// FIX: the controller's step result goes through stepOutcome.
    @Test func stepOutcomeIsWired_FIX741step() throws {
        let src = try Self.source(Self.controller)
        let finish = try #require(Self.body(of: "func finishFind(", in: src))
        #expect(finish.contains("FindDelivery.stepOutcome("), "finishFind selects a step's match through FindDelivery.stepOutcome")
    }

    /// FIX: the user typed while a step searched, so the controller searches
    /// again (the text changed); that retry keeps the step's original origin,
    /// or it would take the post-typing selection as its start and select.
    @Test func textChangedRetryKeepsTheOrigin_FIX741step() throws {
        let src = try Self.source(Self.controller)
        let finish = try #require(Self.body(of: "func finishFind(", in: src))
        #expect(finish.contains("startFind(action, from: started)"), "the retry passes the original origin")
        let start = try #require(Self.body(of: "private func startFind(", in: src))
        #expect(start.contains("let started = origin ?? findOrigin()"), "startFind takes a given origin")
    }

    /// GUARD: press Next with no move: the target is selected as today.
    @Test func nextWithNoMoveSelectsTheTarget_GUARD741step() throws {
        let bar = try ReplaceBar("cat cat cat", sel: NSRange(location: 0, length: 0))
        bar.pressNext()
        bar.drain()
        #expect(bar.sel == NSRange(location: 0, length: 3))
        #expect(bar.status == nil)
        let o = FindOrigin(selection: NSRange(location: 0, length: 0), revision: 2)
        #expect(FindDelivery.stepOutcome(target: NSRange(location: 4, length: 3), started: o, now: o) == .select(NSRange(location: 4, length: 3)))
        #expect(FindDelivery.stepOutcome(target: nil, started: o, now: o) == .notFound)
    }

    /// GUARD: quick Next presses with no move still step one at a time.
    @Test func quickNextPressesWithNoMoveStepOnce_GUARD741step() throws {
        let bar = try ReplaceBar("cat cat cat", sel: NSRange(location: 0, length: 0))
        bar.pressNext(); bar.pressNext(); bar.pressNext()
        bar.drain()
        #expect(bar.sel == NSRange(location: 8, length: 3), "on the third match")
        #expect(bar.status == nil)
        let back = try ReplaceBar("cat cat cat", sel: NSRange(location: 0, length: 0))
        back.pressNext(); back.pressNext(); back.pressNext(backwards: true)
        back.drain()
        #expect(back.sel == NSRange(location: 0, length: 3), "forward, forward, back: on the first match")
    }

    /// GUARD: one press replaces once and selects the next match; a press
    /// after it arrived is a fresh one; a selection that isn't a match is
    /// not replaced.
    @Test func singleReplacePressesReplaceOnceEach_GUARD746() throws {
        let bar = try ReplaceBar("cat cat cat", sel: NSRange(location: 0, length: 3))
        bar.pressReplace(); bar.drain()
        #expect(bar.text as String == "dog cat cat")
        #expect(bar.sel == NSRange(location: 4, length: 3))
        bar.pressReplace(); bar.drain()
        #expect(bar.text as String == "dog dog cat")
        let none = try ReplaceBar("cat cat", sel: NSRange(location: 1, length: 2))
        none.pressReplace(); none.drain()
        #expect(none.text as String == "cat cat", "a selection that isn't a match is not replaced")
        #expect(none.sel == NSRange(location: 4, length: 3))
    }

    /// GUARD: Next and Previous presses still queue as before with Replace in the mix.
    @Test func stepperStillQueuesNextAndPrevious_GUARD746() {
        var s = FindStepper()
        #expect(s.press(backwards: false) == .start)
        #expect(s.press(backwards: true) == .queued)
        #expect(s.finishedStep() == .previous)
        #expect(s.finishedStep() == nil)
        #expect(!s.running)
    }

    // MARK: astra-732: Bookmark All Matches ran an unbounded search on the main thread

    /// FIX: every Bookmark All (the selection path too) and Clear Bookmarks
    /// first cancel a search still running, so an older one cannot land after.
    @Test func everyBookmarkAllCancelsTheRunningSearch_FIX732b() throws {
        let src = try Self.source(Self.editing)
        let fn = try #require(Self.body(of: "func bookmarkAllMatches(", in: src))
        let cancel = try #require(fn.range(of: "cancelBookmarkSearch()"), "bookmarkAllMatches cancels")
        let branch = try #require(fn.range(of: "if isFindBarOpen"))
        #expect(cancel.lowerBound < branch.lowerBound, "cancelled before either path, not only the find bar's")
        let clear = try #require(Self.body(of: "func clearBookmarks(", in: src))
        #expect(clear.contains("cancelBookmarkSearch()"), "Clear Bookmarks cancels")
    }

    /// 22 a's and no b: `(a+)+b` backtracks millions of steps (FindBoundedTests).
    let catastrophic = String(repeating: "a", count: 22)

    final class Ticks: @unchecked Sendable {
        var t = 0.0
        func now() -> TimeInterval { t += 1; return t }
    }

    /// FIX: a pathological pattern stops at the time limit, nothing is
    /// bookmarked, and the bar says why.
    @Test func bookmarkAllWithASlowPatternBookmarksNothing_FIX732() throws {
        let re = try FindEngine.regex("(a+)+b", FindOptions(regex: true))
        let ticks = Ticks()
        let result = Result { try FindDelivery.bookmarkSearch(re, in: catastrophic, timeLimit: 2, now: ticks.now) }
        #expect(throws: FindEngine.FindError.timedOut) { try result.get() }
        #expect(FindDelivery.bookmarkOutcome(result, textUnchanged: true)
                == .refused("The search took too long, so nothing was bookmarked. Try a simpler expression."))
    }

    /// FIX: past the match cap: nothing bookmarked (never a partial set), and the bar says so.
    @Test func bookmarkAllOverTheCapBookmarksNothing_FIX732() throws {
        let re = try FindEngine.regex("a", FindOptions())
        let result = Result { try FindDelivery.bookmarkSearch(re, in: String(repeating: "a\n", count: 500), timeLimit: 30, cap: 100) }
        #expect(throws: FindEngine.FindError.tooManyMatches) { try result.get() }
        #expect(FindDelivery.bookmarkOutcome(result, textUnchanged: true)
                == .refused("Too many matches, so nothing was bookmarked. Make the expression more specific."))
    }

    /// FIX: the text changed while it searched: nothing bookmarked.
    @Test func bookmarkAllAfterTheTextChangedBookmarksNothing_FIX732() {
        #expect(FindDelivery.bookmarkOutcome(.success([NSRange(location: 0, length: 1)]), textUnchanged: false)
                == .refused("The text changed during the search, so nothing was bookmarked."))
    }

    /// FIX: the controller's Bookmark All Matches searches through FindJob
    /// and the bounded search, never FindEngine.matches on the main thread.
    @Test func bookmarkAllRunsOffTheMainThreadIsWired_FIX732() throws {
        let src = try Self.source(Self.editing)
        let fn = try #require(Self.body(of: "func bookmarkAllMatches(", in: src))
        #expect(!fn.contains("FindEngine.matches("), "no unbounded search in bookmarkAllMatches")
        #expect(fn.contains("FindDelivery.bookmarkSearch("), "with the bounded search")
        let shared = try #require(Self.body(of: "func bookmark(foundBy ", in: src))
        #expect(fn.contains("bookmark { token in") && shared.contains("FindJob.start("), "the search runs through FindJob")
        #expect(shared.contains("FindDelivery.bookmarkOutcome("), "and its result goes through bookmarkOutcome")
    }

    /// GUARD: a normal pattern finds every match, and they are all bookmarked.
    @Test func bookmarkAllWithANormalPatternFindsEveryMatch_GUARD732() throws {
        let text = "one two\nthree two one\nfour\nTWO two\n"
        let re = try FindEngine.regex("two", FindOptions())
        let ranges = try FindDelivery.bookmarkSearch(re, in: text, timeLimit: 5)
        #expect(ranges == FindEngine.matches(re, in: text as NSString).map(\.range))
        #expect(ranges.count == 4)
        #expect(FindDelivery.bookmarkOutcome(.success(ranges), textUnchanged: true) == .bookmark(ranges))
        #expect(FindDelivery.bookmarkOutcome(.success([]), textUnchanged: true) == .bookmark([]), "no match: nothing to bookmark (the beep)")
    }

    /// astra-379: "é" as one code or as two is `==` in Swift, but ranges
    /// found in one don't fit the other.
    @Test func textsThatOnlyLookTheSameAreNotTheSame() {
        #expect("e\u{301} a" == "\u{E9} a")
        #expect(!FindDelivery.sameText("e\u{301} a", "\u{E9} a"))
        #expect(FindDelivery.sameText("e\u{301} a", "e\u{301} a"))
        #expect(!FindDelivery.sameText("a\r\nb", "a\nb"))
        #expect(FindDelivery.sameText("", ""))
    }

    // MARK: Follow File (astra-747)

    /// A line that Follow File adds during a search doesn't throw the result away; a user's edit does.
    @Test func aSearchFitsTextThatFollowFileMadeLonger() {
        #expect(FindDelivery.fit(startText: "a\nb\n", nowText: "a\nb\n", searched: 4, now: 4) == .same)
        #expect(FindDelivery.fit(startText: "a\nb\n", nowText: "a\nb\nc\n", searched: 4, now: 4) == .grown)
        #expect(FindDelivery.fit(startText: "a\nb\n", nowText: "a\nb\nc\n", searched: 4, now: 5) == .changed)
        #expect(FindDelivery.fit(startText: "a\nb\n", nowText: "a\nx\n", searched: 4, now: 5) == .changed)
        #expect(FindDelivery.fit(startText: "a\nb\n", nowText: "a", searched: 4, now: 4) == .changed)
        #expect(FindDelivery.followedPause(lastSearch: 0.01) == 1 && FindDelivery.followedPause(lastSearch: 0.5) == 5
                && FindDelivery.followedPause(lastSearch: 60) == 30)
    }

    @Test func wiredFollowFileCountsAndKeepsResults() throws {
        let tools = try Self.source("Sources/CedricApp/EditorTools.swift")
        let tail = try #require(Self.body(of: "func tailEvent(", in: tools))
        #expect(tail.contains("doc.noteFollowedAppend(since: revision)") && tail.contains("recountFollowed()"))
        let editor = try Self.source("Sources/CedricApp/EditorWindowController.swift")
        #expect(try #require(Self.body(of: "private func finishFind(", in: editor)).contains("FindDelivery.fit("))
        // A wait already running goes on.
        #expect(try #require(Self.body(of: "func recountFollowed()", in: editor)).contains("guard findRecount == nil"))
    }
}
