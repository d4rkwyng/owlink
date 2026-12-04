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
    public static func retryPrompt(terms: [String], result: String) -> String {
        "A search of the whole document for lines containing all of \(terms.map { "\"\($0)\"" }.joined(separator: ", ")) found these lines, "
            + "which you may not have been shown:\n\(result)\n"
            + "If they answer the question, answer it again using them and cite the line numbers. "
            + "If they don't, keep your answer. Don't mention this search."
    }
}
