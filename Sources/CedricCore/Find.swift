import Foundation

public struct FindOptions: Equatable, Sendable {
    public var regex = false
    public var caseSensitive = false
    public var wholeWord = false
    public var wrap = true
    /// Match only at the start of a word (a leading `\b`), as the system
    /// find bar's "Starts With". `wholeWord` takes precedence.
    public var wordPrefix = false

    public init(regex: Bool = false, caseSensitive: Bool = false, wholeWord: Bool = false, wrap: Bool = true,
                wordPrefix: Bool = false) {
        self.regex = regex
        self.caseSensitive = caseSensitive
        self.wholeWord = wholeWord
        self.wrap = wrap
        self.wordPrefix = wordPrefix
    }
}

/// Find and replace over an NSString, with literal or regular-expression
/// patterns (ICU syntax, as NSRegularExpression; `$1` in replacements).
public enum FindEngine {
    public enum FindError: Error, Equatable {
        case emptyPattern
        case invalidPattern(String)
        /// The Replace template names a group the pattern doesn't have (`templateError`'s text).
        case badTemplate(String)
        case timedOut
        case tooManyMatches
        case cancelled
    }

    public static func regex(_ pattern: String, _ options: FindOptions) throws -> NSRegularExpression {
        guard !pattern.isEmpty else { throw FindError.emptyPattern }
        var p = options.regex ? pattern : NSRegularExpression.escapedPattern(for: pattern)
        if options.wholeWord { p = "\\b(?:" + p + ")\\b" } else if options.wordPrefix { p = "\\b(?:" + p + ")" }
        var o: NSRegularExpression.Options = [.anchorsMatchLines]
        if !options.caseSensitive { o.insert(.caseInsensitive) }
        do {
            return try NSRegularExpression(pattern: p, options: o)
        } catch {
            throw FindError.invalidPattern(pattern)
        }
    }

    /// Whether Find Next or Previous has to show the find bar instead of stepping: there is nothing to
    /// find, or the bar is hidden and its pattern can't be used (the bar says why).
    public static func stepNeedsBar(hidden: Bool, query: String, options: FindOptions) -> Bool {
        if query.isEmpty { return true }
        return hidden && (try? regex(query, options)) == nil
    }

    /// Matching options for a search inside part of the text: `^` and `$`
    /// are decided by the whole text, not by the edges of the searched range
    /// (a search from the caret otherwise took the caret as a line start).
    static let rangeOptions: NSRegularExpression.MatchingOptions = [.withoutAnchoringBounds]

    /// The match that is exactly `selection`, or nil: Replace's check that
    /// the selected text is still a match of the pattern, in its place in
    /// the whole text (a `^` match must be at a line start there, and a
    /// lookahead or lookbehind sees the text around the selection, as Find did).
    /// Runs on the main thread: a pattern that takes longer than `timeLimit` counts as no match.
    public static func match(_ regex: NSRegularExpression, in text: NSString, exactly selection: NSRange,
                             timeLimit: TimeInterval = 0.5) -> NSTextCheckingResult? {
        guard selection.length > 0, NSMaxRange(selection) <= text.length else { return nil }
        let deadline = ProcessInfo.processInfo.systemUptime + timeLimit
        var found: NSTextCheckingResult?
        regex.enumerateMatches(in: text as String, options: rangeOptions.union([.anchored, .withTransparentBounds, .reportProgress]),
                               range: selection) { m, _, stop in
            if let m { found = m; stop.pointee = true } else if ProcessInfo.processInfo.systemUptime >= deadline { stop.pointee = true }
        }
        return found?.range == selection ? found : nil
    }

    /// The next match after `from` (or before it, searching backwards),
    /// wrapping around the document if `wrap`. The same rule as the editor's
    /// Next / Previous (`pick`, `boundedStep`): a whole match of the whole
    /// text, starting at or after `from` (or, backwards, ending at or before
    /// it), never the tail of the match the caret is inside. The search stops
    /// at the first hit going forwards; backwards it reads every match.
    public static func next(_ regex: NSRegularExpression, in text: NSString, from: Int, backwards: Bool = false,
                            wrap: Bool = true) -> NSRange? {
        let at = min(max(0, from), text.length)
        var firstAny: NSRange?, hit: NSRange?, lastAny: NSRange?, lastBefore: NSRange?
        regex.enumerateMatches(in: text as String, options: rangeOptions, range: NSRange(location: 0, length: text.length)) { m, _, stop in
            guard let r = m?.range, r.length > 0 else { return }
            if !backwards {
                if firstAny == nil { firstAny = r }
                if r.location >= at { hit = r; stop.pointee = true }
            } else {
                lastAny = r
                if r.location + r.length <= at { lastBefore = r }
            }
        }
        if !backwards { return hit ?? (wrap ? firstAny : nil) }
        return lastBefore ?? (wrap ? lastAny : nil)
    }

    /// All non-empty matches (for counts and Replace All).
    public static func matches(_ regex: NSRegularExpression, in text: NSString) -> [NSTextCheckingResult] {
        regex.matches(in: text as String, range: NSRange(location: 0, length: text.length)).filter { $0.range.length > 0 }
    }

    /// How long a bounded search may run for a text of `length` UTF-16 units:
    /// half a second plus a little per 200k for a live search; Replace All
    /// (`interactive: false`) is given far longer, as it runs once, off the
    /// UI thread, and can be cancelled.
    public static func timeLimit(forLength length: Int, interactive: Bool = true) -> TimeInterval {
        let n = Double(max(0, length))
        return interactive ? min(10, 0.5 + n / 200_000) : min(60, 2 + n / 50_000)
    }

    /// Searches off the UI thread, stopping even during a long ICU match.
    /// A partial result is never returned, so Replace All cannot silently
    /// replace only some occurrences. `now` is the clock (injectable).
    public static func boundedMatches(_ regex: NSRegularExpression, in text: String,
                                      timeLimit: TimeInterval = 0.5, maxMatches: Int = 10_000,
                                      now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                                      isCancelled: @Sendable () -> Bool = { false }) throws -> [NSTextCheckingResult] {
        try scan(regex, in: text, deadline: now() + max(0, timeLimit), cap: maxMatches, stopAtCap: false, now: now, isCancelled: isCancelled).found
    }

    /// The one scan behind the bounded searches. At `cap` matches it either
    /// throws `tooManyMatches` or (`stopAtCap`) stops and says it did.
    private static func scan(_ regex: NSRegularExpression, in text: String, deadline: TimeInterval, cap: Int, stopAtCap: Bool,
                             now: () -> TimeInterval, isCancelled: @Sendable () -> Bool) throws -> (found: [NSTextCheckingResult], capped: Bool) {
        var found: [NSTextCheckingResult] = []
        var failure: FindError?
        var capped = false
        regex.enumerateMatches(in: text, options: [.reportProgress], range: NSRange(location: 0, length: (text as NSString).length)) { match, _, stop in
            if isCancelled() {
                failure = .cancelled
                stop.pointee = true
                return
            }
            if now() >= deadline {
                failure = .timedOut
                stop.pointee = true
                return
            }
            guard let match, match.range.length > 0 else { return }
            if found.count >= cap {
                if stopAtCap { capped = true } else { failure = .tooManyMatches }
                stop.pointee = true
                return
            }
            found.append(match)
        }
        if let failure { throw failure }
        return (found, capped)
    }

    /// How many matches the find bar counts and keeps before it says "More
    /// than N matches", and how many a Replace All takes (past it, nothing is
    /// replaced). Memory, not time, is what a huge count costs.
    public static let findBarMatchCap = 200_000
    public static let replaceAllMatchCap = 1_000_000

    /// Matches found by a search that may stop early at a cap (`capped`).
    public struct Found: Sendable {
        public var ranges: [NSRange]
        public var capped: Bool
    }

    /// The find bar's search: every non-empty match up to `cap`, within
    /// `timeLimit`. Throws `timedOut` or `cancelled`, never a partial list
    /// for those; a cap stops it with `capped` set and the matches so far.
    public static func boundedFind(_ regex: NSRegularExpression, in text: String, timeLimit: TimeInterval,
                                   cap: Int = findBarMatchCap,
                                   now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                                   isCancelled: @Sendable () -> Bool = { false }) throws -> Found {
        let r = try scan(regex, in: text, deadline: now() + max(0, timeLimit), cap: cap, stopAtCap: true, now: now, isCancelled: isCancelled)
        return Found(ranges: r.found.map(\.range), capped: r.capped)
    }

    /// One Replace All: the one edit to apply and how many matches it covers.
    public struct ReplacePlan: Sendable {
        public var edit: LineBreaks.ReplaceAllEdit
        public var count: Int
    }

    /// What a Replace All would write, found within `timeLimit`: one edit over
    /// one span from the first match to the last (one undo step), a mixed
    /// file's break kinds kept. Nil when nothing matches. Throws `timedOut`,
    /// `tooManyMatches` (past `cap`) or `cancelled`: never a partial plan, so
    /// a Replace All that hit a limit replaces nothing.
    public static func boundedReplaceAll(_ regex: NSRegularExpression, in text: String, template: String,
                                         options: FindOptions, lineBreaks: LineBreaks?, timeLimit: TimeInterval,
                                         cap: Int = replaceAllMatchCap,
                                         now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                                         isCancelled: @Sendable () -> Bool = { false }) throws -> ReplacePlan? {
        let deadline = now() + max(0, timeLimit)
        let found = try scan(regex, in: text, deadline: deadline, cap: cap, stopAtCap: false, now: now, isCancelled: isCancelled).found
        guard !found.isEmpty else { return nil }
        let ns = text as NSString
        var reps: [String] = []
        reps.reserveCapacity(found.count)
        for (n, m) in found.enumerated() {
            if n & 0x3FF == 0 {
                if isCancelled() { throw FindError.cancelled }
                if now() >= deadline { throw FindError.timedOut }
            }
            reps.append(replacement(for: m, in: ns, template: template, regex: regex, options: options))
        }
        let edit = LineBreaks.replaceAllEdit(in: ns, matches: found.map(\.range), replacements: reps, breaks: lineBreaks)
        return ReplacePlan(edit: edit, count: found.count)
    }

    /// The match to go to from `found` (all the non-empty matches, in
    /// order): the first starting at or after `from`, or, searching
    /// backwards, the last ending at or before it; around the document's
    /// end when `wrap`. What `next` finds, from a list already searched.
    public static func pick(from found: [NSRange], at location: Int, backwards: Bool = false, wrap: Bool = true) -> NSRange? {
        if !backwards {
            return found.first { $0.location >= location } ?? (wrap ? found.first : nil)
        }
        return found.last { $0.location + $0.length <= location } ?? (wrap ? found.last : nil)
    }

    /// Next / Previous from `from`, given the bar's search (`found`, which
    /// may have stopped at its cap). Inside the listed part, and for a list
    /// that is complete, it is `pick`. Past a capped list's last match, the
    /// matches there were never listed: the step searches on from where the
    /// list ended (the same match order, within `timeLimit`), then wraps to
    /// the list's first match (Next), or, for Previous from the top, to the
    /// file's true last match. Throws `timedOut` or `cancelled`.
    public static func boundedStep(_ regex: NSRegularExpression, in text: String, found: Found, from: Int,
                                   backwards: Bool, timeLimit: TimeInterval,
                                   now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                                   isCancelled: @Sendable () -> Bool = { false }) throws -> NSRange? {
        let listed = pick(from: found.ranges, at: from, backwards: backwards, wrap: false)
        guard found.capped, let last = found.ranges.last else {
            return listed ?? pick(from: found.ranges, at: from, backwards: backwards)
        }
        let length = (text as NSString).length
        let tail = min(NSMaxRange(last), length)
        let deadline = now() + max(0, timeLimit)
        if !backwards {
            if let listed { return listed }
            let start = min(max(from, tail), length)
            if let m = try scanRange(regex, text, NSRange(location: start, length: length - start), last: false,
                                     deadline: deadline, now: now, isCancelled: isCancelled) { return m }
            return found.ranges.first
        }
        if let listed, from <= tail { return listed }
        let end = listed == nil ? length : min(max(from, tail), length)
        if let m = try scanRange(regex, text, NSRange(location: tail, length: end - tail), last: true,
                                 deadline: deadline, now: now, isCancelled: isCancelled) { return m }
        return listed ?? found.ranges.last
    }

    /// The first (or `last`) non-empty match inside `range`, as a scan of the
    /// whole text would see it, within the deadline.
    private static func scanRange(_ regex: NSRegularExpression, _ text: String, _ range: NSRange, last wantLast: Bool,
                                  deadline: TimeInterval, now: () -> TimeInterval,
                                  isCancelled: @Sendable () -> Bool) throws -> NSRange? {
        var result: NSRange?
        var failure: FindError?
        regex.enumerateMatches(in: text, options: [.reportProgress, .withoutAnchoringBounds, .withTransparentBounds], range: range) { match, _, stop in
            if isCancelled() { failure = .cancelled; stop.pointee = true; return }
            if now() >= deadline { failure = .timedOut; stop.pointee = true; return }
            guard let r = match?.range, r.length > 0 else { return }
            result = r
            if !wantLast { stop.pointee = true }
        }
        if let failure { throw failure }
        return result
    }

    /// What the find bar says when Replace or Replace All was refused: the
    /// text is locked, shown read-only, or has unfinished input.
    public static var replaceRefusedMessage: String {
        String(localized: "This text can’t be edited right now, so nothing was replaced.")
    }

    /// What the find bar says after Replace All: the count only if the
    /// change really went in.
    public static func replaceAllStatus(count: Int, applied: Bool) -> String {
        applied ? String(localized: "Replaced \(count)") : replaceRefusedMessage
    }

    /// The message for a Replace All that did not finish: as `message`, but
    /// past the match cap it says that nothing was replaced.
    public static func replaceAllMessage(for error: Error) -> String? {
        if let e = error as? FindError, e == .tooManyMatches {
            return String(localized: "Too many matches, so nothing was replaced. Make the expression more specific.")
        }
        return message(for: error)
    }

    /// The message for a search that did not finish (nil: nothing to say: an
    /// empty or unfinished pattern, or a stopped search).
    public static func message(for error: Error) -> String? {
        guard let error = error as? FindError else { return nil }
        switch error {
        case .emptyPattern, .cancelled, .badTemplate: return nil
        case .invalidPattern: return String(localized: "Invalid pattern")
        case .timedOut: return String(localized: "The search took too long. Try a simpler expression.")
        case .tooManyMatches: return String(localized: "Too many matches. Make the expression more specific.")
        }
    }

    /// The replacement text for one match: the template with `$1`… filled
    /// in for regex searches, the literal text otherwise.
    public static func replacement(for match: NSTextCheckingResult, in text: NSString, template: String,
                                   regex: NSRegularExpression, options: FindOptions) -> String {
        guard options.regex else { return template }
        return regex.replacementString(for: match, in: text as String, offset: 0,
                                       template: icuTemplate(template, groupCount: regex.numberOfCaptureGroups))
    }

    /// The Replace template syntax (regex searches only). `$` followed by
    /// an ASCII digit is always a group reference, `$0`...`$9`, one digit
    /// only (`$10` is group 1 then a `0`). Backslash-dollar is a literal `$`,
    /// two backslashes are one literal backslash, any other backslash is
    /// literal (`C:\new` stays `C:\new`, `\1` stays `\1`). A `$` followed by
    /// anything else, or ending the template, is a literal `$`. Parsed by
    /// Unicode scalar, so a combining mark after the digit (`$1` + U+0301)
    /// doesn't hide it inside one Character.
    enum TemplatePiece: Equatable { case literal(Character), group(Int) }

    static func parseTemplate(_ template: String) -> [TemplatePiece] {
        var out: [TemplatePiece] = []
        let chars = template.unicodeScalars.map(Character.init)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            let next: Character? = i + 1 < chars.count ? chars[i + 1] : nil
            if c == "\\", next == "$" || next == "\\" {
                out.append(.literal(next!)); i += 2
            } else if c == "$", let d = next, d.isASCII, let n = d.wholeNumberValue {
                out.append(.group(n)); i += 2
            } else {
                out.append(.literal(c)); i += 1
            }
        }
        return out
    }

    /// Why a regex Replace template can't be used with a pattern of
    /// `groupCount` capture groups, or nil if it can: a `$n` above the
    /// pattern's group count is refused (never replaced by nothing). Call
    /// it before any replace, in the editor and in Replace in Files.
    public static func templateError(_ template: String, groupCount: Int) -> String? {
        for piece in parseTemplate(template) {
            if case .group(let n) = piece, n > groupCount {
                let groups = groupCount == 1 ? String(localized: "1 group") : String(localized: "\(groupCount) groups")
                return String(localized: "$\(n) but the pattern has \(groups) (type \\$\(n) for a literal)")
            }
        }
        return nil
    }

    /// `templateError` for a pattern and options; nil for a plain-text
    /// search (the template is literal then) or a pattern that doesn't compile.
    public static func templateError(_ template: String, pattern: String, options: FindOptions) -> String? {
        guard options.regex, let re = try? regex(pattern, options) else { return nil }
        return templateError(template, groupCount: re.numberOfCaptureGroups)
    }

    /// Translates the user's template into one
    /// `NSRegularExpression.replacementString` reads as the user meant:
    /// groups stay `$n` (a digit right after is escaped so ICU doesn't
    /// read `$10`), every literal is backslash-escaped where ICU would
    /// treat it as syntax. A group above `groupCount` (refused earlier by
    /// `templateError`) is kept as literal text, never as an empty string.
    public static func icuTemplate(_ template: String, groupCount: Int) -> String {
        var out = ""
        let pieces = parseTemplate(template)
        for (i, piece) in pieces.enumerated() {
            switch piece {
            case .group(let n) where n <= groupCount:
                out += "$\(n)"
                if i + 1 < pieces.count, case .literal(let c) = pieces[i + 1], c.isASCII, c.isNumber { out += "\\" }
            case .group(let n):
                out += "\\$\(n)"
            case .literal(let c):
                if c == "$" || c == "\\" { out += "\\" }
                out.append(c)
            }
        }
        return out
    }

    /// Replaces every match; returns the new text and the count.
    public static func replaceAll(in text: String, pattern: String, with template: String, options: FindOptions) throws -> (String, Int) {
        let re = try regex(pattern, options)
        let ns = text as NSString
        let found = matches(re, in: ns)
        guard !found.isEmpty else { return (text, 0) }
        let out = LineBreaks.spliced(ns, in: NSRange(location: 0, length: ns.length), matches: found.map(\.range),
                                     replacements: found.map { replacement(for: $0, in: ns, template: template, regex: re, options: options) })
        return (out as String, found.count)
    }
}

/// A flag a search checks while it runs, set from another thread to stop it.
public final class FindCancelToken: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    public init() {}
    public func cancel() { lock.lock(); stopped = true; lock.unlock() }
    public var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return stopped }
}

/// Where a find bar search runs: its work on `queue` (never the caller's
/// thread), its result handed to `deliverOn` (the main queue in the app), and
/// nothing handed over once `token` is cancelled (a newer search, the bar
/// closed). `start` returns at once.
public enum FindJob {
    public static func start<T: Sendable>(token: FindCancelToken, on queue: DispatchQueue,
                                          deliverOn: DispatchQueue = .main,
                                          work: @escaping @Sendable () throws -> T,
                                          deliver: @escaping @Sendable (Result<T, Error>) -> Void) {
        queue.async {
            if token.isCancelled { return }
            let result = Result { try work() }
            deliverOn.async {
                if token.isCancelled { return }
                deliver(result)
            }
        }
    }
}

/// Which Next / Previous / Replace presses start a search. A press while a
/// step is still searching is queued, not dropped: each press advances (and
/// a Replace replaces) exactly once, the next one starting from where the
/// one before landed.
public struct FindStepper: Sendable {
    public enum Press: Equatable, Sendable { case start, queued }
    /// A press: Next, Previous, or Replace (replace the selection if it is
    /// exactly a match, then Next).
    public enum Step: Equatable, Sendable { case next, previous, replace }
    public private(set) var running = false
    /// The presses waiting, oldest first.
    public private(set) var pending: [Step] = []
    /// Directions (`backwards`) of the presses waiting, oldest first (a
    /// Replace goes forward).
    public var queued: [Bool] { pending.map { $0 == .previous } }
    public init() {}
    /// `.start`: begin a step from the selection now. `.queued`: one is
    /// running; this one starts when it is done.
    public mutating func press(backwards: Bool) -> Press {
        press(backwards ? .previous : .next)
    }
    /// A Replace press: `.start` to replace and step now, `.queued` to do
    /// it once the running step has landed (on the match it selects).
    public mutating func pressReplace() -> Press {
        press(.replace)
    }
    private mutating func press(_ step: Step) -> Press {
        if running { pending.append(step); return .queued }
        running = true
        return .start
    }
    /// The running step delivered: the next queued press, to run from the
    /// selection as it is now, or nil when none waits.
    public mutating func finishedStep() -> Step? {
        guard running else { return nil }
        if pending.isEmpty { running = false; return nil }
        return pending.removeFirst()
    }
    /// As `finishedStep`, given where the running step started (`started`:
    /// the selection and text revision once the bar's own select or replace
    /// was done) and as the result arrives, before it selects (`now`). If
    /// they differ, the user clicked or typed in the text while the step
    /// searched: the presses queued behind it were made for a match the user
    /// never saw selected where they asked, so they all go (a queued Replace
    /// would replace it).
    public mutating func finishedStep(started: FindOrigin, now: FindOrigin) -> Step? {
        guard started == now else { reset(); return nil }
        return finishedStep()
    }
    /// As `finishedStep`, as a direction (a Replace goes forward).
    public mutating func finished() -> Bool? {
        finishedStep().map { $0 == .previous }
    }
    /// The text changed under the running step, which searches again: the
    /// presses queued behind it were made for the old text and go; the
    /// step itself is still running.
    public mutating func textChanged() {
        pending = []
    }

    /// A search was cancelled or failed, or the text changed: the queued presses go.
    public mutating func reset() {
        running = false
        pending = []
    }
}
