import Foundation

/// An Ask answer that says the document doesn't mention something, and the
/// one read-only search that checks it (C029). A small model shown lines
/// 1-12 of a long file still says "the document doesn't mention X" without
/// looking. When the answer says so, the runner searches the question's
/// own words once; a line holding all of them that the model was not shown
/// earns one retry with those lines in front of it. Nothing is added to the first sample.
public enum OwlAbsence {
    private static let claim = try! NSRegularExpression(pattern: [
        #"\b(?:does(?:n['’]t| not)|do(?:n['’]t| not)|did(?:n['’]t| not)|is(?:n['’]t| not)|are(?:n['’]t| not)|cannot|can['’]t|could(?:n['’]t| not)|won['’]t)\s+(?:\w+\s+){0,3}?(?:mention|contain|include|list|say|state|cover|discuss|refer(?:ence)?|have|appear|exist|find|see|show|describe|specify|define|feature)"#,
        #"\b(?:no|not any|nothing about)\s+(?:\w+\s+){0,3}?(?:mention|reference|information|details?|entries|entry|occurrences?|matches|results?|section|data)\b"#,
        #"\b(?:not|never)\s+(?:been\s+|explicitly\s+|specifically\s+)?(?:mentioned|listed|found|included|covered|present|stated|described|defined)\b"#,
        #"\bthere\s+(?:is|are|was|were)\s+no\s+(?:\w+\s+){0,2}?(?:mention|reference|sign|trace|record|word)"#,
        #"\bI\s+(?:could(?:n['’]t| not)|can(?:'|’)?t|cannot|did(?:n['’]t| not)|do(?:n['’]t| not))\s+(?:\w+\s+){0,2}?(?:find|see|locate|spot)"#,
    ].joined(separator: "|"), options: [.caseInsensitive])

    /// The answer says the thing asked about isn't in the document.
    public static func claimsAbsence(_ answer: String) -> Bool {
        let ns = answer as NSString
        return claim.firstMatch(in: answer, range: NSRange(location: 0, length: ns.length)) != nil
    }

    // A yes/no question about whether the document holds something ("Does this log mention a disk failure?").
    private static let yesNoQuestion = try! NSRegularExpression(
        pattern: #"^\s*(?:does|do|did|is|are|was|were|has|have|can|could)\b[^?]*?\b(?:mention|contain|say|include|list|have|show|state|cover|describe|reference|set|define|there|anything|any)\w*"#,
        options: [.caseInsensitive])
    // A negative answer with no claim words of its own: "No", "No.", "No, it doesn't", "It does not", "Not really".
    private static let bareNegative = try! NSRegularExpression(
        pattern: #"^\s*(?:no\b|nope\b|not\b|it\s+(?:does(?:n['’]t| not)|did(?:n['’]t| not)|is(?:n['’]t| not))|they\s+(?:do(?:n['’]t| not)|did(?:n['’]t| not)))"#,
        options: [.caseInsensitive])

    /// `claimsAbsence(answer)`, or the question is a yes/no "does it mention / contain / say / include X" and the
    /// answer is a negative one in any shape, even a bare "No" (cedric-use-01 follow-up: a bare "No" skipped the check).
    public static func claimsAbsence(_ answer: String, question: String) -> Bool {
        if claimsAbsence(answer) { return true }
        func matches(_ re: NSRegularExpression, _ s: String) -> Bool {
            re.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) != nil
        }
        return matches(yesNoQuestion, question) && matches(bareNegative, answer)
    }

    private static let stop: Set<String> = [
        "a", "an", "the", "and", "or", "of", "to", "in", "on", "at", "for", "with", "from", "by", "about", "any", "anything",
        "is", "are", "was", "were", "be", "been", "do", "does", "did", "have", "has", "had", "it", "its", "this", "that",
        "these", "those", "there", "here", "what", "which", "who", "whom", "where", "when", "why", "how", "mention",
        "mentions", "mentioned", "say", "says", "said", "tell", "list", "lists", "include", "includes", "contain", "contains",
        "document", "documents", "file", "files", "text", "notes", "note", "page", "letter", "code", "somewhere", "anywhere",
        "also", "else", "other", "some", "many", "much", "more", "most", "all", "every", "each", "can", "could", "would",
        "should", "will", "you", "your", "please", "show", "find", "search", "look", "see", "explain", "give", "get",
        "yes", "not", "out", "into", "than", "then", "them", "they", "their", "one", "two", "like", "just", "only", "per",
        "section", "line", "lines", "regarding", "related", "info", "information", "details", "detail", "thing", "things",
        // Question filler that a log line or a sentence holding the fact rarely repeats (cedric-use-01: "What error
        // happened ..." required "happened" on the ERROR line, which says "timeout after 30s").
        "happen", "happens", "happened", "happening", "occur", "occurs", "occurred", "occurring", "exactly", "actually",
        "really", "currently", "specifically", "value", "values", "whose", "during", "after", "before", "doing", "done", "make",
        "made", "know", "want", "need", "told", "ever", "still", "being", "whether",
    ]

    /// What to search for: a quoted phrase in the question, else its
    /// longest content words (at most three).
    public static func searchTerms(question: String) -> [String] {
        let quotes = try! NSRegularExpression(pattern: #"["“`]([^"”`\n]{3,60})["”`]"#)
        let ns = question as NSString
        var phrases: [String] = []
        for m in quotes.matches(in: question, range: NSRange(location: 0, length: ns.length)) {
            let t = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
            if !t.isEmpty, !phrases.contains(t) { phrases.append(t) }
        }
        if !phrases.isEmpty { return Array(phrases.prefix(3)) }
        var words: [String] = []
        for w in question.components(separatedBy: CharacterSet.alphanumerics.inverted) {
            let lower = w.lowercased()
            if lower.count >= 4, !stop.contains(lower), !words.contains(where: { $0.lowercased() == lower }) { words.append(w) }
        }
        return Array(words.sorted { $0.count > $1.count }.prefix(3))
    }

    /// The question's content words for the OR-ranked fallback (cedric-use-01): up to six, in the order asked,
    /// and none when the question quotes a phrase (the user named the exact words, so only the exact search counts).
    public static func rankingTerms(question: String) -> [String] {
        let quotes = try! NSRegularExpression(pattern: #"["“`]([^"”`\n]{3,60})["”`]"#)
        guard quotes.firstMatch(in: question, range: NSRange(location: 0, length: (question as NSString).length)) == nil else { return [] }
        var words: [String] = []
        for w in question.components(separatedBy: CharacterSet.alphanumerics.inverted) {
            let lower = w.lowercased()
            if lower.count >= 4, !stop.contains(lower), !words.contains(where: { $0.lowercased() == lower }) { words.append(w) }
        }
        return Array(words.prefix(6))
    }

    // Short words that name no key ("use", "get"): never anchors.
    private static let shortStop: Set<String> = ["use", "get", "set", "got", "has", "can", "why", "the", "and", "for", "you", "any", "not",
                                                 "its", "let", "new", "old", "way", "run", "day", "who", "was", "are", "our", "but", "all"]

    /// Short names the question uses for a key or block ("db" in "Which image does the db service use?", cedric-use-07):
    /// two or three alphanumerics, not a stop word, at most two. Content words are too long-filtered (4+) to ever
    /// include them, and they are the rarest, most specific words of such a question.
    public static func anchorTerms(question: String) -> [String] {
        let quotes = try! NSRegularExpression(pattern: #"["“`]([^"”`\n]{3,60})["”`]"#)
        guard quotes.firstMatch(in: question, range: NSRange(location: 0, length: (question as NSString).length)) == nil else { return [] }
        var words: [String] = []
        for w in question.components(separatedBy: CharacterSet.alphanumerics.inverted) {
            let lower = w.lowercased()
            if (2...3).contains(lower.count), !stop.contains(lower), !shortStop.contains(lower), !words.contains(lower) { words.append(lower) }
        }
        return Array(words.prefix(2))
    }

    /// The block lookup (cedric-use-07): the lines where an anchor term is a whole word (a YAML/JSON key, a heading,
    /// a list entry), each with the lines indented deeper right under it (at most 8). A fact asked about "the db
    /// service" sits in that block even when the question's generic words ("service", "image") share no line.
    /// Nil when no anchor is on any line, when an anchor is on more than 4 lines (not a name), or the budget ran out.
    public static func blockSearch(anchors: [String], in s: OwlDocumentSnapshot, budget: TimeInterval,
                                   isCancelled: @Sendable () -> Bool = { false }) -> OwlToolResult? {
        let keys = anchors.map { $0.lowercased() }.filter { !$0.isEmpty }
        guard !keys.isEmpty else { return nil }
        let deadline = Date().addingTimeInterval(budget)
        func text(_ l: Int) -> NSString { s.substring(s.lines.contentRange(ofLine: l - 1)) as NSString }
        func indent(_ t: NSString) -> Int {
            var i = 0
            while i < t.length, t.character(at: i) == 32 || t.character(at: i) == 9 { i += 1 }
            return i
        }
        func blank(_ t: NSString) -> Bool { indent(t) == t.length }
        var anchorLines: [Int] = []
        for l in 1...max(1, s.lineCount) {
            if l % 256 == 0, Date() > deadline || isCancelled() { return nil }
            guard l <= s.lineCount else { break }
            let t = text(l)
            if keys.contains(where: { hasWholeWord($0, in: t) }) { anchorLines.append(l) }
        }
        guard !anchorLines.isEmpty, anchorLines.count <= 4 else { return nil }
        var rows: [Int] = []
        for a in anchorLines {
            if !rows.contains(a) { rows.append(a) }
            let base = indent(text(a))
            var l = a + 1
            while l <= s.lineCount, l - a <= 8 {
                let t = text(l)
                if blank(t) || indent(t) <= base { break }
                if !rows.contains(l) { rows.append(l) }
                l += 1
            }
        }
        rows.sort()
        let body = rows.map { l -> String in
            let r = s.lines.contentRange(ofLine: l - 1)
            return "\(l)| " + s.substring(NSRange(location: r.location, length: min(r.length, 200)))
        }.joined(separator: "\n")
        let summary = String(localized: "Searched for “\(String(anchors.joined(separator: ", ").prefix(40)))”")
        return OwlToolResult(text: body, proposal: nil, summary: summary, ok: true, rows: IndexSet(rows))
    }

    /// `word` as a whole word of `text` (letters, digits and `_` do not border it), any case.
    private static func hasWholeWord(_ word: String, in text: NSString) -> Bool {
        var from = 0
        while from < text.length {
            let r = text.range(of: word, options: [.caseInsensitive, .literal], range: NSRange(location: from, length: text.length - from))
            guard r.location != NSNotFound else { return false }
            func isWordChar(_ i: Int) -> Bool {
                guard i >= 0, i < text.length, let u = Unicode.Scalar(text.character(at: i)) else { return false }
                return CharacterSet.alphanumerics.contains(u) || u == "_"
            }
            if !isWordChar(r.location - 1), !isWordChar(NSMaxRange(r)) { return true }
            from = r.location + 1
        }
        return false
    }

    /// The retry message for `blockSearch` lines.
    public static func blockRetryPrompt(anchors: [String], result: String) -> String {
        "A search of the whole document for \(anchors.map { "\"\($0)\"" }.joined(separator: ", ")) found these lines and the lines under them, "
            + "which you may not have been shown:\n\(result)\n"
            + "If they answer the question, answer it again using them and cite the line numbers. "
            + "If they don't, keep your answer. Don't mention this search."
    }

    /// A word's stem for matching: "licensing" and "licenses" both match "licens", "errors" matches "error".
    static func stem(_ term: String) -> String {
        var t = term.lowercased()
        for suffix in ["ing", "ed", "es", "s", "e"] where t.hasSuffix(suffix) && t.count - suffix.count >= 4 {
            t.removeLast(suffix.count)
            break
        }
        return t
    }

    /// The fewest of `count` terms a line must hold for the fallback: one when the question has one term, else
    /// half of them and never fewer than two. One stray line sharing a single word with a two-word question
    /// ("a refund policy" against "our policy is ...") is no evidence, and must not flip a correct "not mentioned".
    public static func neededTerms(_ count: Int) -> Int { count <= 1 ? 1 : max(2, (count + 1) / 2) }

    /// The OR-ranked fallback search: lines holding at least `neededTerms` of `terms` (each as a word-start match
    /// of its stem, any case), best first (most terms, then earliest), at most `limit`. Nil when none, or when the
    /// budget ran out or the task was cancelled: no check, so no retry. The result reads like search_document's.
    public static func rankedSearch(terms: [String], in s: OwlDocumentSnapshot, limit: Int = 8, budget: TimeInterval,
                                    isCancelled: @Sendable () -> Bool = { false }) -> OwlToolResult? {
        let stems = terms.map(stem).filter { !$0.isEmpty }
        guard !stems.isEmpty else { return nil }
        let need = min(neededTerms(stems.count), stems.count)
        let deadline = Date().addingTimeInterval(budget)
        var best: [(line: Int, score: Int)] = []
        var found = 0
        for l in 1...max(1, s.lineCount) {
            if l % 256 == 0, Date() > deadline || isCancelled() { return nil }
            guard l <= s.lineCount else { break }
            let r = s.lines.contentRange(ofLine: l - 1)
            let text = s.substring(r) as NSString
            var score = 0
            for st in stems where hasWord(startingWith: st, in: text) { score += 1 }
            guard score >= need else { continue }
            found += 1
            best.append((l, score))
        }
        guard !best.isEmpty else { return nil }
        let top = best.enumerated().sorted { ($0.element.score, -$0.offset) > ($1.element.score, -$1.offset) }.prefix(limit).map(\.element)
        var body = top.map { t -> String in
            let r = s.lines.contentRange(ofLine: t.line - 1)
            return "\(t.line)| " + s.substring(NSRange(location: r.location, length: min(r.length, 200)))
        }.joined(separator: "\n")
        if found > top.count { body += "\n(\(found - top.count) more lines match)" }
        let summary = String(localized: "Searched for “\(String(terms.joined(separator: ", ").prefix(40)))”")
        return OwlToolResult(text: body, proposal: nil, summary: summary, ok: true, rows: IndexSet(top.map(\.line)))
    }

    /// `stem` at the start of a word of `text`, any case.
    private static func hasWord(startingWith stem: String, in text: NSString) -> Bool {
        var from = 0
        while from < text.length {
            let r = text.range(of: stem, options: [.caseInsensitive, .literal], range: NSRange(location: from, length: text.length - from))
            guard r.location != NSNotFound else { return false }
            if r.location == 0 { return true }
            let before = text.character(at: r.location - 1)
            if let u = Unicode.Scalar(before), !CharacterSet.alphanumerics.contains(u), u != "_" { return true }
            from = r.location + 1
        }
        return false
    }

    /// The search_document pattern for `terms`: a line counts only when EVERY
    /// term is on it (whole words when a term is a single word; a regex, so the
    /// tool's own limits apply).
    ///
    /// Why all of them: the terms are the question's own content words, and
    /// "a refund policy" is one thing, not two. A line with only "policy" is
    /// no evidence about refunds, and one such stray line used to flip a
    /// correct "not mentioned" into a wrong yes. The match is the line's
    /// start (`(?m)^` plus one lookahead per term), so the tool reports each
    /// qualifying line once. A pattern too long for the tool means no check.
    public static func pattern(for terms: [String]) -> String? {
        guard !terms.isEmpty else { return nil }
        let body = "(?m)^" + terms.map { t -> String in
            let e = NSRegularExpression.escapedPattern(for: t)
            return "(?=.*" + (t.contains(where: { $0.isWhitespace }) ? e : #"\b"# + e + #"\b"#) + ")"
        }.joined()
        return body.count <= OwlTools.maxRegexLength ? body : nil
    }

    /// The user message of the retry: the whole-document search result
    /// shown to the model, then the question again. It does not say the first
    /// answer was wrong; the model decides whether the lines answer the question.
    public static func retryPrompt(terms: [String], result: String, all: Bool = true) -> String {
        "A search of the whole document for lines containing \(all ? "all" : "several") of \(terms.map { "\"\($0)\"" }.joined(separator: ", ")) found these lines, "
            + (all ? "" : "best matches first, ")
            + "which you may not have been shown:\n\(result)\n"
            + "If they answer the question, answer it again using them and cite the line numbers. "
            + "If they don't, keep your answer. Don't mention this search."
    }
}
