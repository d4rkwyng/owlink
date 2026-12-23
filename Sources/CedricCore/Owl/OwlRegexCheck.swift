import Foundation

// cedric-use-20: a regex Cedric writes "for this document" was never run against it (qwen3 answered
// `^\d{4}-\d{2}-\d{2}$` for dates that are followed by a time: 0 of 14 lines). After the answer, this check
// pulls the proposed pattern(s) out of it, counts the lines they match, and when nothing matches asks the model
// ONCE to try again with that fact. Whatever happens the answer is shown: 0 matches can be legitimate (a pattern
// for text that is not there yet), so the outcome is at most an informational note, never a block.
//
// Bounds (a model-written pattern such as `(a+)+$` can backtrack catastrophically): the scan reads at most
// `maxDocumentUnits` UTF-16 units, each line cut to `maxLineUnits`, and every match attempt reports progress so
// the whole check stops itself after `timeBudget` seconds of work (`.reportProgress` is the only way to interrupt one
// NSRegularExpression match). A busy Mac slows the check down but doesn't change its verdict, up to 5 times as long. The check runs on a dedicated dispatch queue, off the cooperative pool.

public enum OwlRegexCheck {
    /// UTF-16 units of the document the check reads.
    public static let maxDocumentUnits = 200_000
    /// UTF-16 units of one line the check reads (the rest of a longer line is not matched).
    public static let maxLineUnits = 2_000
    /// Seconds of processor time for the whole check (all patterns, both passes).
    public static let timeBudget: TimeInterval = 1.0
    /// Patterns taken from one answer.
    public static let maxPatterns = 3

    // MARK: Request classification

    /// The user asks for a regular expression that matches something: a regex word and a match/find verb, and not an
    /// explanation of a pattern that is already there. Conservative: anything else is not checked.
    public static func isRegexRequest(_ question: String) -> Bool {
        let t = question.lowercased()
        func has(_ p: String) -> Bool { t.range(of: p, options: .regularExpression) != nil }
        if has(#"\b(?:explain|what\s+does|what\s+do|why|how\s+does|what\s+is\s+wrong|mean|means|meaning)\b"#) { return false }
        let verb = #"\b(?:match|matches|matching|matched|find|finds|finding|capture|captures|extract|extracts|select|selects)\b"#
        if has(#"\b(?:regex|regexes|regexp|regexps|regular\s+expressions?)\b"#) { return has(verb) }
        // A bare "pattern" is too common a word ("the pattern in these numbers"): it must be asked for and match.
        return has(#"\b(?:write|give|need|make|create|build|suggest|generate|provide)\b"#) && has(#"\bpatterns?\b"#)
            && has(#"\b(?:match|matches|matching)\b"#)
    }

    // MARK: Pattern extraction

    /// The pattern(s) the answer proposes: fenced code (one per line), else backticked spans that look like a regex,
    /// else the whole answer when it is a single bare token (qwen3 answers with just the pattern). At most `maxPatterns`.
    public static func patterns(in answer: String) -> [String] {
        var out: [String] = []
        func add(_ raw: String) {
            var p = raw.trimmingCharacters(in: .whitespaces)
            // /pattern/flags
            if p.count >= 3, p.hasPrefix("/"), let end = p.lastIndex(of: "/"), end > p.startIndex,
               p[p.index(after: end)...].allSatisfy({ "gimsuy".contains($0) }) {
                p = String(p[p.index(after: p.startIndex)..<end])
            }
            if !p.isEmpty, !out.contains(p), out.count < maxPatterns { out.append(p) }
        }
        let plain: Set<String> = ["", "regex", "regexp", "re", "pcre", "text", "txt", "plaintext", "plain"]
        var fenced = false
        var inFence = false, tagOK = false
        var outside: [String] = []
        for line in answer.components(separatedBy: "\n") {
            let tr = line.trimmingCharacters(in: .whitespaces)
            if tr.hasPrefix("```") {
                if inFence { inFence = false } else {
                    inFence = true
                    tagOK = plain.contains(String(tr.dropFirst(3)).trimmingCharacters(in: .whitespaces).lowercased())
                    fenced = fenced || tagOK
                }
                continue
            }
            if inFence { if tagOK, !tr.isEmpty { add(tr) } } else { outside.append(line) }
        }
        if fenced || !out.isEmpty { return out }
        // Inline `…` spans outside fences.
        let prose = outside.joined(separator: "\n")
        var rest = Substring(prose)
        while let a = rest.firstIndex(of: "`") {
            let after = rest.index(after: a)
            guard let b = rest[after...].firstIndex(of: "`") else { break }
            let span = String(rest[after..<b])
            if span.rangeOfCharacter(from: CharacterSet(charactersIn: "\\[](){}+*?^$|")) != nil, !span.contains("\n") { add(span) }
            rest = rest[rest.index(after: b)...]
        }
        if !out.isEmpty { return out }
        let t = prose.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty, !t.contains("\n"), !t.contains(" "), t.rangeOfCharacter(from: CharacterSet(charactersIn: "\\[](){}+*?^$|")) != nil { add(t) }
        return out
    }

    // MARK: Scan

    public enum Outcome: Equatable, Sendable {
        /// Lines (or, for a pattern that spans lines, the document) it matches: at least one.
        case matches(Int)
        /// Matches nothing, or is not a valid expression (`invalid`). `withoutAnchors`: the lines it would match with a leading `^`
        /// and a trailing `$` removed (nil when it has none or still nothing).
        case none(invalid: Bool, withoutAnchors: Int?)
        /// Over the time budget: unknown.
        case unchecked
    }

    /// What was read: for the note.
    public struct Coverage: Equatable, Sendable {
        public var linesScanned = 0
        public var linesTotal = 0
        /// The document, or a line, was longer than the caps.
        public var capped = false
    }

    /// What is left of a check's time: `seconds` of the calling thread's processor time, and at most 5 times that by the clock.
    struct Limit {
        private let work: UInt64, end: Date
        init(_ seconds: TimeInterval) {
            work = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) + UInt64(seconds * 1e9)
            end = Date().addingTimeInterval(seconds * 5)
        }
        var isOver: Bool { clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) > work || Date() > end }
    }

    public class CancelFlag: @unchecked Sendable {
        private let lock = NSLock(); private var v = false
        public init() {}
        public var isSet: Bool { lock.withLock { v } }
        public func set() { lock.withLock { v = true } }
    }

    /// Runs `pattern` over `text` (each line on its own, so `^`/`$` anchor a line, as in an editor's find); a pattern
    /// that matches no line is tried on the whole document with `^`/`$` per line (a pattern that spans lines).
    /// Synchronous and bounded (see the file comment); `limit` is shared by every call of one check,
    /// all on one thread.
    static func scan(pattern: String, in text: String, limit: Limit, cancel: CancelFlag? = nil) -> (Outcome, Coverage) {
        var cov = Coverage()
        let ns = text as NSString
        var body = text
        if ns.length > maxDocumentUnits { body = ns.substring(to: maxDocumentUnits); cov.capped = true }
        var lines = body.components(separatedBy: CharacterSet.newlines)
        if lines.last == "" { lines.removeLast() }
        cov.linesScanned = lines.count
        cov.linesTotal = cov.capped ? max(lines.count, text.utf16.reduce(0) { $0 + ($1 == 10 ? 1 : 0) } + 1) : lines.count
        lines = lines.map { l in
            let u = l as NSString
            if u.length > maxLineUnits { cov.capped = true; return u.substring(to: maxLineUnits) }
            return l
        }
        guard let rx = try? NSRegularExpression(pattern: pattern) else { return (.none(invalid: true, withoutAnchors: nil), cov) }
        var timedOut = false
        func stopped() -> Bool { if timedOut { return true }; if limit.isOver || cancel?.isSet == true { timedOut = true }; return timedOut }
        /// Whether `r` matches anywhere in `s` (nil: out of time).
        func matches(_ r: NSRegularExpression, _ s: String) -> Bool? {
            var found = false
            r.enumerateMatches(in: s, options: [.reportProgress], range: NSRange(location: 0, length: (s as NSString).length)) { m, flags, stop in
                if m != nil { found = true; stop.pointee = true }
                else if flags.contains(.progress), stopped() { stop.pointee = true }
            }
            return timedOut && !found ? nil : found
        }
        func count(_ r: NSRegularExpression) -> Int? {
            var n = 0
            for l in lines {
                if stopped() { return nil }
                guard let m = matches(r, l) else { return nil }
                if m { n += 1 }
            }
            return n
        }
        guard let n = count(rx) else { return (.unchecked, cov) }
        if n > 0 { return (.matches(n), cov) }
        // Spanning lines: the whole (capped) document, `^`/`$` per line.
        if body.contains("\n"), let multi = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]) {
            guard let m = matches(multi, body) else { return (.unchecked, cov) }
            if m { return (.matches(1), cov) }
        }
        var bare = pattern
        if bare.hasPrefix("^") { bare.removeFirst() }
        if bare.hasSuffix("$"), !bare.hasSuffix("\\$") { bare.removeLast() }
        if bare != pattern, !bare.isEmpty, let r2 = try? NSRegularExpression(pattern: bare) {
            guard let k = count(r2) else { return (.unchecked, cov) }
            return (.none(invalid: false, withoutAnchors: k > 0 ? k : nil), cov)
        }
        return (.none(invalid: false, withoutAnchors: nil), cov)
    }

    /// The verdict over an answer's patterns: any match is a match; else unknown if one ran out of time; else nothing.
    public static func check(patterns: [String], in text: String, budget: TimeInterval = timeBudget,
                             cancel: CancelFlag? = nil) -> (Outcome, Coverage, [String: Outcome]) {
        let limit = Limit(budget)
        var cov = Coverage(), per: [String: Outcome] = [:]
        var best: Outcome?
        for p in patterns {
            let (o, c) = scan(pattern: p, in: text, limit: limit, cancel: cancel)
            cov = c; per[p] = o
            switch o {
            case .matches: return (o, c, per)
            case .unchecked: best = .unchecked
            case .none: if best == nil { best = o } else if case .none(let inv, let wa) = o, case .none(let i0, let w0)? = best { best = .none(invalid: inv && i0, withoutAnchors: wa ?? w0) }
            }
        }
        return (best ?? .unchecked, cov, per)
    }

    // MARK: Messages

    /// What the one retry tells the model.
    public static func feedback(pattern: String, outcome: Outcome, coverage: Coverage, isWhole: Bool = true) -> String {
        if case .none(true, _) = outcome {
            return "Your pattern \(pattern) is not a valid regular expression. Answer again with one valid pattern in a code block, checked against the example in the request."
        }
        var s = "Your pattern \(pattern) matched 0 of \(coverage.linesScanned) lines of \(isWhole ? "this document" : "the text shown"). ^ and $ anchor a whole line, so use them only when the whole line must match; to match a part of a line, leave them out."
        if case .none(_, let k?) = outcome { s += " Without the leading ^ and trailing $ it matches \(k) lines." }
        s += " Check it against the example in the request, then answer again with one corrected pattern in a code block."
        return s
    }

    /// The line shown after an answer whose pattern matches nothing (or could not be checked).
    public static func note(_ outcome: Outcome, coverage: Coverage, isWhole: Bool = true) -> String? {
        switch outcome {
        case .matches: return nil
        case .unchecked:
            return isWhole ? String(localized: "Note: couldn't check this pattern against the document.")
                : String(localized: "Note: couldn't check this pattern against the text you asked about.")
        case .none(let invalid, _):
            if invalid { return String(localized: "Note: this pattern is not a valid regular expression.") }
            let lines = String(coverage.linesScanned)
            if coverage.capped {
                let line = String(maxLineUnits), all = String(maxDocumentUnits)
                return isWhole ? String(localized: "Note: This pattern matches nothing in the document (checked \(lines) lines, up to \(line) characters each and \(all) in all). That is fine if it is meant for text that is not there yet.")
                    : String(localized: "Note: This pattern matches nothing in the text you asked about (checked \(lines) lines, up to \(line) characters each and \(all) in all). It wasn't checked against the rest of the document.")
            }
            guard isWhole else {
                return String(localized: "Note: This pattern matches nothing in the text you asked about (checked \(lines) lines). It wasn't checked against the rest of the document.")
            }
            return String(localized: "Note: This pattern matches nothing in the document (checked \(lines) lines). That is fine if it is meant for text that is not there yet.")
        }
    }

    // MARK: The rule

    public struct Resolution: Equatable, Sendable {
        /// The answer to show: the retry's when there was one, else the original. Never empty when the input was not.
        public var answer: String
        /// Appended after the answer, or nil.
        public var note: String?
        public var retried: Bool
    }

    /// The whole rule, model injected. `document` is the text the question is about; `isWhole`: that is the whole document. `retry` gets the feedback text and returns the new answer (nil: none).
    /// A request that is not for a regex, or an answer with no pattern, comes back unchanged. The check runs on its own
    /// dispatch queue (never the caller's thread or the cooperative pool); cancelling the caller stops it at the next progress report.
    public static func resolve(question: String, answer: String, document: String, isWhole: Bool = true,
                               budget: TimeInterval = timeBudget, retry: @Sendable (String) async throws -> String?) async throws -> Resolution {
        let unchanged = Resolution(answer: answer, note: nil, retried: false)
        guard isRegexRequest(question) else { return unchanged }
        let first = patterns(in: answer)
        guard !first.isEmpty else { return unchanged }
        let (o1, c1, per1) = await run(first, document, budget)
        try Task.checkCancellation()
        guard case .none = o1 else { return Resolution(answer: answer, note: note(o1, coverage: c1, isWhole: isWhole), retried: false) }
        let worst = first.first(where: { per1[$0] != nil }) ?? first[0]
        guard let again = try await retry(feedback(pattern: worst, outcome: per1[worst] ?? o1, coverage: c1, isWhole: isWhole)),
              !again.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return Resolution(answer: answer, note: note(o1, coverage: c1, isWhole: isWhole), retried: false)
        }
        let second = patterns(in: again)
        guard !second.isEmpty else { return Resolution(answer: again, note: nil, retried: true) }
        let (o2, c2, _) = await run(second, document, budget)
        try Task.checkCancellation()
        return Resolution(answer: again, note: note(o2, coverage: c2, isWhole: isWhole), retried: true)
    }

    /// The scan's own queue: a regex scan is synchronous CPU work for up to `timeBudget`, so it never runs on the
    /// Swift cooperative pool (a blocked pool thread would delay every other async task). Concurrent: several checks
    /// may run at once, each on its own GCD thread. The user is waiting for the answer.
    static let scanQueueLabel = "owlink.regexcheck.scan"
    private static let scanQueue = DispatchQueue(label: scanQueueLabel, qos: .userInitiated, attributes: .concurrent)

    /// `check` on `scanQueue`, bridged back with a continuation. Cancelling the caller sets the flag, which the match's
    /// progress callback reads, so the scan stops within one progress report.
    public static func checkOffPool(_ patterns: [String], _ document: String, budget: TimeInterval = timeBudget,
                             flag: CancelFlag = CancelFlag()) async -> (Outcome, Coverage, [String: Outcome]) {
        await withTaskCancellationHandler {
            await withCheckedContinuation { c in
                scanQueue.async { c.resume(returning: check(patterns: patterns, in: document, budget: budget, cancel: flag)) }
            }
        } onCancel: { flag.set() }
    }

    private static func run(_ patterns: [String], _ document: String, _ budget: TimeInterval) async -> (Outcome, Coverage, [String: Outcome]) {
        await checkOffPool(patterns, document, budget: budget)
    }
}
