import Foundation

/// An Ask answer that says the document doesn't mention something, and the
/// one read-only search that checks it (C029). A small model shown lines
/// 1-12 of a long file still says "the document doesn't mention X" without
/// looking. When the answer says so, the runner searches the question's
/// own words once; a line holding all of them that the model was not shown
/// earns one retry with those lines in front of it. An answer that says it
/// did not see the lines it has also gets the block under a fresh hit, and a
/// "where is it used" question whose only hit was already shown gets a count
/// of every match (cedric-use-21). Nothing is added to the first sample.
public enum OwlAbsence {
    private static let claim = try! NSRegularExpression(pattern: [
        #"\b(?:does(?:n['’]t| not)|do(?:n['’]t| not)|did(?:n['’]t| not)|is(?:n['’]t| not)|are(?:n['’]t| not)|cannot|can['’]t|could(?:n['’]t| not)|won['’]t)\s+(?:\w+\s+){0,3}?(?:mention|contain|include|list|say|state|cover|discuss|refer(?:ence)?|have|appear|exist|find|see|show|describe|specify|define|feature)"#,
        #"\b(?:no|not any|nothing about)\s+(?:\w+\s+){0,3}?(?:mention|reference|information|details?|entries|entry|occurrences?|matches|results?|section|data)\b"#,
        #"\b(?:not|never)\s+(?:been\s+|explicitly\s+|specifically\s+)?(?:mentioned|listed|found|included|covered|present|stated|described|defined)\b"#,
        #"\bthere\s+(?:is|are|was|were)\s+no\s+(?:\w+\s+){0,2}?(?:mention|reference|sign|trace|record|word)"#,
        #"\bI\s+(?:could(?:n['’]t| not)|can(?:'|’)?t|cannot|did(?:n['’]t| not)|do(?:n['’]t| not))\s+(?:\w+\s+){0,2}?(?:find|see|locate|spot)"#,
    ].joined(separator: "|"), options: [.caseInsensitive])

    /// The time a check on a finished "not mentioned" answer may take: a search takes about 55 ms per million characters
    /// on an M4 Pro, so half a second gave up on 10 MB files and left the wrong answer unchecked (cedric-absence-03).
    /// Its pattern is Owlink's own (escaped words), never one a model wrote.
    public static func searchBudget(length: Int) -> TimeInterval {
        min(5, max(OwlTools.searchTimeLimit, Double(length) * 0.2e-6))
    }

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
        // "What did we decide about the catalog?": the note says "Decision: we stop printing the catalog".
        "decide", "decided", "agree", "agreed", "discuss", "discussed",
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
        // Words about where the answer is, not what it says (cedric-use-17).
        "quote", "quotes", "sentence", "sentences", "paragraph", "paragraphs", "sections", "cover", "covers", "covered",
        // Words about the task of changing code, not names in the file (cedric-use-21).
        "propose", "proposing", "proposed", "proposal", "edit", "edits", "fix", "fixing", "fixed",
    ]

    /// What to search for: a quoted phrase in the question (kept as written), else a
    /// name written with call syntax (`name(`, at most three, in the order asked),
    /// else, when the question asks where a name is used, an ALL-CAPS name of three
    /// or more (`TAX`) that is not a stop word, else a name spelled as in code (`parseLedger`, `max_items`), else its
    /// longest content words (at most three). `code`: the document is code.
    public static func searchTerms(question: String, code: Bool = false) -> [String] {
        let quotes = try! NSRegularExpression(pattern: #"["“`]([^"”`\n]{3,60})["”`]"#)
        let ns = question as NSString
        var phrases: [String] = []
        for m in quotes.matches(in: question, range: NSRange(location: 0, length: ns.length)) {
            let t = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
            if !t.isEmpty, !phrases.contains(t) { phrases.append(t) }
        }
        if !phrases.isEmpty { return Array(phrases.prefix(3)) }
        let calls = callNames(question)
        if !calls.isEmpty { return calls }
        // "Does the document mention HTTP caching?" still needs both words on one line.
        // ALL-CAPS replaces them only for "where is X used" (TAX), not for every question.
        if asksWhereUsed(question) {
            let caps = allCapsNames(question)
            if !caps.isEmpty { return caps }
        }
        // "What does parseLedger return?": its definition doesn't say "return", so with that word no line held them all,
        // and "there is no such function" stood.
        let names = codeNames(question, code: code)
        if !names.isEmpty { return names }
        var words: [String] = []
        for w in question.components(separatedBy: CharacterSet.alphanumerics.inverted) {
            let lower = w.lowercased()
            if lower.count >= 4, !stop.contains(lower), !words.contains(where: { $0.lowercased() == lower }) { words.append(w) }
        }
        return Array(words.sorted { $0.count > $1.count }.prefix(3))
    }

    private static let ident = try! NSRegularExpression(pattern: #"[_A-Za-z][_A-Za-z0-9]*"#)
    private static let capsToken = try! NSRegularExpression(pattern: #"[A-Z][A-Z0-9_]{2,}"#)

    /// `name(`, `foo.bar(`, `Foo::bar(`: the name, without the call or its arguments.
    /// At most three, in the order asked, de-duplicated.
    private static func callNames(_ question: String) -> [String] {
        let ns = question as NSString
        let full = NSRange(location: 0, length: ns.length)
        var names: [String] = []
        var skipUntil = 0
        for m in ident.matches(in: question, range: full) {
            let start = m.range.location
            if start < skipUntil { continue }
            if start > 0, isWordChar(ns.character(at: start - 1)) { continue }
            var end = NSMaxRange(m.range)
            while end < ns.length {
                let c = ns.character(at: end)
                let memberAt: Int
                if c == 46 { memberAt = end + 1 } // .
                else if c == 58, end + 1 < ns.length, ns.character(at: end + 1) == 58 { memberAt = end + 2 } // ::
                else { break }
                guard let mem = memberEnd(ns, at: memberAt) else { break }
                end = mem
            }
            guard end < ns.length, ns.character(at: end) == 40 else { continue } // (
            let name = ns.substring(with: NSRange(location: start, length: end - start))
            if !names.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) { names.append(name) }
            skipUntil = end + 1
            if names.count == 3 { break }
        }
        return names
    }

    /// The end of an identifier starting at `i`, or nil when `i` is not a letter or `_`.
    private static func memberEnd(_ ns: NSString, at i: Int) -> Int? {
        guard i < ns.length else { return nil }
        let first = ns.character(at: i)
        guard let u = Unicode.Scalar(first), CharacterSet.letters.contains(u) || u == "_" else { return nil }
        var j = i + 1
        while j < ns.length, isWordChar(ns.character(at: j)) { j += 1 }
        return j
    }

    private static func isWordChar(_ c: unichar) -> Bool {
        guard let u = Unicode.Scalar(c) else { return false }
        return CharacterSet.alphanumerics.contains(u) || u == "_"
    }

    /// Names spelled as in code, at most three, in the order asked: with an underscore inside, or a capital after a small
    /// letter. In prose that capital needs two small letters before it and none at the start: `parseLedger`, but not
    /// GitHub, iPhone or McDonald, which a line about something else can hold too.
    private static func codeNames(_ question: String, code: Bool) -> [String] {
        let ns = question as NSString
        var names: [String] = []
        for m in ident.matches(in: question, range: NSRange(location: 0, length: ns.length)) {
            if m.range.location > 0, isWordChar(ns.character(at: m.range.location - 1)) { continue }
            if NSMaxRange(m.range) < ns.length, isWordChar(ns.character(at: NSMaxRange(m.range))) { continue }
            let name = ns.substring(with: m.range)
            guard name.count >= 4,
                  name.range(of: code ? "[A-Za-z0-9]_[A-Za-z0-9]|[a-z][A-Z]" : "[A-Za-z0-9]_[A-Za-z0-9]|^[a-z]{2,}[A-Z]", options: .regularExpression) != nil,
                  !names.contains(name) else { continue }
            names.append(name)
            if names.count == 3 { break }
        }
        return names
    }

    /// ALL-CAPS tokens of 3 or more (`TAX`, `MAX_ITEMS`), not part of a longer identifier,
    /// and not a stop word (`THE`). Empty when every such token is a stop word.
    private static func allCapsNames(_ question: String) -> [String] {
        let ns = question as NSString
        let full = NSRange(location: 0, length: ns.length)
        var names: [String] = []
        for m in capsToken.matches(in: question, range: full) {
            let r = m.range
            if r.location > 0, isWordChar(ns.character(at: r.location - 1)) { continue }
            if NSMaxRange(r) < ns.length, isWordChar(ns.character(at: NSMaxRange(r))) { continue }
            let name = ns.substring(with: r)
            if stop.contains(name.lowercased()) { continue }
            if !names.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) { names.append(name) }
            if names.count == 3 { break }
        }
        return names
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
                                                 "its", "let", "new", "old", "way", "run", "day", "who", "was", "are", "our", "but", "all",
                                                 "js", "os", "ui", "ok", "my", "me", "we", "he", "she", "his", "her", "if", "so", "as",
                                                 "am", "too", "yet"]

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

    /// `word` as a whole word of `text` (letters, digits and `_` do not border it), any case; also with a plural "s"
    /// after three letters or more ("dog" on a line about "guide dogs", cedric-use-17).
    private static func hasWholeWord(_ word: String, in text: NSString) -> Bool {
        var from = 0
        while from < text.length {
            let r = text.range(of: word, options: [.caseInsensitive, .literal], range: NSRange(location: from, length: text.length - from))
            guard r.location != NSNotFound else { return false }
            func isWordChar(_ i: Int) -> Bool {
                guard i >= 0, i < text.length, let u = Unicode.Scalar(text.character(at: i)) else { return false }
                return CharacterSet.alphanumerics.contains(u) || u == "_"
            }
            var end = NSMaxRange(r)
            if r.length >= 3, end < text.length, text.character(at: end) | 0x20 == 0x73 { end += 1 }
            if !isWordChar(r.location - 1), !isWordChar(end) { return true }
            from = r.location + 1
        }
        return false
    }

    /// The retry message for `blockSearch` lines.
    public static func blockRetryPrompt(anchors: [String], result: String, question: String? = nil) -> String {
        "A search of the whole document for \(anchors.map { "\"\($0)\"" }.joined(separator: ", ")) found these lines and the lines under them, "
            + "which you may not have been shown:\n\(result)\n"
            + again(question)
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
    public static func retryPrompt(terms: [String], result: String, all: Bool = true, question: String? = nil) -> String {
        "A search of the whole document for lines containing \(all ? "all" : "several") of \(terms.map { "\"\($0)\"" }.joined(separator: ", ")) found these lines, "
            + (all ? "" : "best matches first, ")
            + "which you may not have been shown:\n\(result)\n"
            + again(question)
            + "If they answer the question, answer it again using them and cite the line numbers. "
            + "If they don't, keep your answer. Don't mention this search."
    }

    /// The question once more, next to the lines: a small model otherwise often kept its first answer.
    private static func again(_ question: String?) -> String { question.map { "The question was: \($0)\n" } ?? "" }

    /// `answer` without the retry prompt's own words, which a small model sometimes repeats (cedric-use-18): the
    /// prompt's opening line, and each sentence after the lines it quotes.
    public static func withoutEcho(_ answer: String, of prompt: String) -> String {
        let lines = prompt.components(separatedBy: "\n")
        guard lines.count > 1, let opening = lines.first, let closing = lines.last else { return answer }
        let sentences = closing.replacingOccurrences(of: ". ", with: ".\n").components(separatedBy: "\n")
        var out = answer
        for words in [opening] + lines.filter { $0.hasPrefix("The question was: ") } + sentences where words.count > 12 {
            for spelling in [words, words.replacingOccurrences(of: "'", with: "’")] {
                out = out.replacingOccurrences(of: spelling, with: "", options: [.caseInsensitive])
            }
        }
        return out == answer ? answer : out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Same as `retryPrompt`, and it says the lines under a hit are included when the hit opens a block.
    public static func expandedRetryPrompt(terms: [String], result: String, question: String? = nil) -> String {
        "A search of the whole document for lines containing all of \(terms.map { "\"\($0)\"" }.joined(separator: ", ")) found these lines and, where a hit opens a block, the lines under it, "
            + "which you may not have been shown:\n\(result)\n"
            + again(question)
            + "If they answer the question, answer it again using them and cite the line numbers. "
            + "If they don't, keep your answer. Don't mention this search."
    }

    /// The question asks where a name is used, referenced, or called.
    public static func asksWhereUsed(_ question: String) -> Bool {
        whereUsed.firstMatch(in: question, range: NSRange(location: 0, length: (question as NSString).length)) != nil
    }

    private static let whereUsed = try! NSRegularExpression(
        pattern: #"\bwhere\b.*\b(?:used|referenced|called)\b|\bwho\s+calls\b|\bused\s+anywhere\b"#,
        options: [.caseInsensitive])
    /// The search_document tail, and only that line: "(20 more lines match)". A hit that happens to say so is not it.
    private static let moreMatches = try! NSRegularExpression(pattern: #"^\((\d+) more lines match\)$"#)

    /// One retry for a name that was already on screen: every match in the whole document, and how many.
    /// `rows` is how many lines the result lists. "(N more lines match)" counts only when it is the last line.
    /// At the 20-row cap, or when that note is present, the count is "at least" and the list is some of the places.
    /// `listed`: how many of those rows the text still holds; fewer means the byte cap cut some, so the list is partial (m3).
    public static func usageRetryPrompt(term: String, result: String, rows: Int, listed: Int? = nil) -> String {
        var n = rows
        var truncated = rows >= OwlTools.maxMatches || (listed ?? rows) < rows
        let end = result.trimmingCharacters(in: .whitespacesAndNewlines)
        let last = end.split(separator: "\n", omittingEmptySubsequences: false).last.map(String.init) ?? ""
        let ns = last as NSString
        if let m = moreMatches.firstMatch(in: last, range: NSRange(location: 0, length: ns.length)),
           let extra = Int(ns.substring(with: m.range(at: 1))) {
            n += extra
            truncated = true
        }
        let noun = n == 1 ? "1 matching line" : "\(n) matching lines"
        let found = truncated ? "at least \(noun)" : noun
        let places = truncated ? "some of the places" : "all the places"
        return "A search of the whole document for \"\(term)\" found \(found). These are \(places) it appears:\n\(result)\n"
            + "A term that appears only on its definition line is never used. "
            + "Answer the question again from these lines and cite the line numbers. "
            + "Don't mention this search."
    }

    /// The answer says it did not see the lines it has, or cannot tell from them (cedric-use-21).
    /// One linear expression: no quantifier repeats a group that itself has a quantifier.
    public static func claimsUnread(_ answer: String) -> Bool {
        unread.firstMatch(in: answer, range: NSRange(location: 0, length: (answer as NSString).length)) != nil
    }

    private static let unread = try! NSRegularExpression(pattern: [
        #"not used in the shown lines"#,
        #"not in the (?:shown|visible|provided) lines"#,
        #"not among the lines read"#,
        #"not evident from the visible code"#,
        #"no bug is evident from the visible code"#,
        #"beyond the definition"#,
        #"may appear elsewhere"#,
        #"isn['’]t shown"#,
        #"is not shown"#,
        #"not shown"#,
        #"cannot determine"#,
        #"can['’]t tell"#,
        #"cannot tell"#,
        #"not visible"#,
    ].map { #"\b\#($0)\b"# }.joined(separator: "|"), options: [.caseInsensitive])

    /// The lines of the block `line` (1-based) opens, not including `line` (cedric-use-21).
    /// Following lines indented deeper than `line`. A blank line stays when a deeper line follows it.
    /// One closing line (`}`, `)`, `]`, or `end`) at the same indentation is included when `line`
    /// ends with `{`, `(`, or `[`. At most `maxLines`. Empty when the next line is not deeper.
    public static func blockAfter(_ line: Int, in s: OwlDocumentSnapshot, maxLines: Int = 24) -> [Int] {
        guard line >= 1, line <= s.lineCount, maxLines > 0 else { return [] }
        func text(_ l: Int) -> NSString { s.substring(s.lines.contentRange(ofLine: l - 1)) as NSString }
        func indent(_ t: NSString) -> Int {
            var i = 0
            while i < t.length, t.character(at: i) == 32 || t.character(at: i) == 9 { i += 1 }
            return i
        }
        func blank(_ t: NSString) -> Bool { indent(t) == t.length }
        let opener = text(line)
        let base = indent(opener)
        let opens = endsWithOpener(opener)
        var body: [Int] = []
        var pending: [Int] = []
        var l = line + 1
        while l <= s.lineCount {
            let t = text(l)
            if blank(t) {
                pending.append(l)
                l += 1
                continue
            }
            let ind = indent(t)
            if ind > base {
                // A blank stays only with the deeper line after it, and only when both fit in maxLines.
                guard body.count + pending.count + 1 <= maxLines else { break }
                body.append(contentsOf: pending)
                pending.removeAll()
                body.append(l)
                l += 1
                continue
            }
            if opens, !body.isEmpty, ind == base, body.count < maxLines, isCloser(t) {
                body.append(l)
                // `) -> Int {` closes the parameters and opens the body: the block goes on (m1).
                if endsWithOpener(t) { l += 1; continue }
            }
            break
        }
        return body
    }

    /// The hit line ends with `{`, `(`, or `[` once trailing spaces are ignored.
    private static func endsWithOpener(_ t: NSString) -> Bool {
        var i = t.length - 1
        while i >= 0, t.character(at: i) == 32 || t.character(at: i) == 9 { i -= 1 }
        guard i >= 0 else { return false }
        let c = t.character(at: i)
        return c == 123 || c == 40 || c == 91
    }

    /// A closing line: after the indent, `}`, `)`, `]`, or the word `end`.
    private static func isCloser(_ t: NSString) -> Bool {
        var i = 0
        while i < t.length, t.character(at: i) == 32 || t.character(at: i) == 9 { i += 1 }
        guard i < t.length else { return false }
        let c = t.character(at: i)
        if c == 125 || c == 41 || c == 93 { return true }
        guard i + 3 <= t.length, t.character(at: i) == 101, t.character(at: i + 1) == 110, t.character(at: i + 2) == 100 else { return false }
        return i + 3 == t.length || !isWordChar(t.character(at: i + 3))
    }
}
