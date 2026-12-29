import Foundation

/// What a find bar search started from: the selection and the text's
/// revision (every change to the text moves it) at the moment the user
/// asked, so a result that arrives later can tell whether the user has
/// gone back to the text since.
public struct FindOrigin: Equatable, Sendable {
    public var selection: NSRange
    public var revision: Int
    public init(selection: NSRange, revision: Int) {
        self.selection = selection
        self.revision = revision
    }
}

/// What the Mac find bar does with a search result that arrives after the
/// user asked for it (the search runs off the main thread): which match to
/// select, whether a Replace All still applies, what Bookmark All Matches
/// bookmarks.
public enum FindDelivery {
    /// How a search's text compares with the tab's when the result arrives.
    public enum Fit: Equatable, Sendable {
        case same
        /// Only Follow File added lines at the end: every range still fits, and the count is made again later. Searched
        /// again at once instead, a busy log would never get a result.
        case grown
        case changed
    }

    /// `searched` and `now`: the tab's revision without Follow File's appends, when the text was copied and now.
    public static func fit(startText: String, nowText: NSString, searched: Int, now: Int) -> Fit {
        let start = startText as NSString
        if start.length == nowText.length { return nowText.isEqual(to: startText) ? .same : .changed }
        return searched == now && start.length < nowText.length ? .grown : .changed
    }

    /// How long Follow File's new lines wait to be counted: not after each line, and never so often that a search of a
    /// long log takes more than a tenth of the time.
    public static func followedPause(lastSearch: TimeInterval) -> TimeInterval { min(30, max(1, lastSearch * 10)) }

    /// Typing in the find bar: the match to select when the search arrives,
    /// or nil to only update the count. Only if the selection and the text
    /// are as they were when the user typed in the bar (`started`): a user
    /// who has since clicked or typed in the text keeps the selection, or
    /// the next key would replace a match they never chose. Then it is the
    /// first match at or after the selection's start, as before.
    public static func incrementalSelection(from found: [NSRange], started: FindOrigin, now: FindOrigin) -> NSRange? {
        guard started == now else { return nil }
        return FindEngine.pick(from: found, at: started.selection.location)
    }

    /// What a Next / Previous step does with its result.
    public enum StepOutcome: Equatable, Sendable {
        /// Select this match.
        case select(NSRange)
        /// No match to go to (the beep).
        case notFound
        /// Select nothing; the bar says why.
        case moved(String)
    }

    /// Next / Previous: the step's `target`, given where it started
    /// (`started`) and the selection and text as it arrives (`now`). As for
    /// typing in the bar: a user who clicked or typed in the text while the
    /// step searched keeps their selection (selecting a match then lets the
    /// next key overwrite it); the bar says why instead.
    public static func stepOutcome(target: NSRange?, started: FindOrigin, now: FindOrigin) -> StepOutcome {
        guard started == now else {
            return .moved(String(localized: "The selection moved during the search, so no match was selected. Search again to go to it."))
        }
        return target.map(StepOutcome.select) ?? .notFound
    }

    /// Replace All's plan, made from `startText` and `startBreaks`, may be
    /// applied to the tab as it is now: the same text and the same line
    /// breaks. A reload that changed only which break is CRLF, LF or CR
    /// leaves the text equal, but the plan carries the old breaks' kinds and
    /// would write them over the reloaded ones.
    public static func replaceAllApplies(startText: String, startBreaks: LineBreaks?,
                                         nowText: NSString, nowBreaks: LineBreaks?) -> Bool {
        startBreaks == nowBreaks && nowText.isEqual(to: startText)
    }

    /// Whether two texts are the same, character code by character code, so
    /// that ranges found in one fit the other. Swift's `==` also takes "é"
    /// written as one code or as two for the same text.
    public static func sameText(_ a: String, _ b: String) -> Bool {
        (a as NSString).isEqual(to: b)
    }

    /// Bookmark All Matches' search for the find bar's pattern, run off the
    /// main thread: every match within `timeLimit` and up to `cap`, or it
    /// throws (`timedOut`, `tooManyMatches`, `cancelled`), never a partial
    /// list, so nothing is bookmarked for a search that did not finish.
    public static func bookmarkSearch(_ regex: NSRegularExpression, in text: String, timeLimit: TimeInterval,
                                      cap: Int = FindEngine.findBarMatchCap,
                                      now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                                      isCancelled: @Sendable () -> Bool = { false }) throws -> [NSRange] {
        try FindEngine.boundedMatches(regex, in: text, timeLimit: timeLimit, maxMatches: cap,
                                      now: now, isCancelled: isCancelled).map(\.range)
    }

    /// What Bookmark All Matches does with its search's result.
    public enum BookmarkOutcome: Equatable, Sendable {
        /// Bookmark the lines these matches start on (none: nothing matched).
        case bookmark([NSRange])
        /// Bookmark nothing; the bar says why (nil: nothing to say).
        case refused(String?)
    }

    /// A search that did not finish bookmarks nothing and says why; so does
    /// one whose text changed while it ran (its ranges may not fit).
    public static func bookmarkOutcome(_ result: Result<[NSRange], Error>, textUnchanged: Bool) -> BookmarkOutcome {
        switch result {
        case .success(let ranges):
            guard textUnchanged else {
                return .refused(String(localized: "The text changed during the search, so nothing was bookmarked."))
            }
            return .bookmark(ranges)
        case .failure(let error):
            return .refused(bookmarkMessage(for: error))
        }
    }

    /// The bar's message for a Bookmark All Matches search that did not finish.
    public static func bookmarkMessage(for error: Error) -> String? {
        switch error as? FindEngine.FindError {
        case .timedOut?: return String(localized: "The search took too long, so nothing was bookmarked. Try a simpler expression.")
        case .tooManyMatches?: return String(localized: "Too many matches, so nothing was bookmarked. Make the expression more specific.")
        default: return FindEngine.message(for: error)
        }
    }
}
