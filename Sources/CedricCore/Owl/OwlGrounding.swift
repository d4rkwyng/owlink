import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// A deterministic grounding check on an Ask answer (C026, C037): no model
/// judges the model. What the answer quotes, and for a summary the numbers
/// and names it states, must be in the text the model was given.
///
/// - A quoted span (backticks, straight or curly double quotes) of at least
///   12 characters must be in the document, the question or what the model
///   was shown, verbatim up to whitespace. A backtick span that is code (it
///   has operators, brackets or `a.b`) is the model's own suggestion and is
///   not checked.
/// - In a summary, every number of two or more digits and every capitalized
///   name in running text must be in that text.
/// - Cited line numbers are `OwlCitations`' job (in range, and among the
///   lines shown).
///
/// A miss is flagged, never removed: a note lists what wasn't found, so a
/// correct answer that paraphrases a number (words for digits) keeps its
/// words. The note comes first when the answer says the document holds a
/// quote that isn't in it (astra-653), and after the answer otherwise. The check searches bytes with `memmem`, and
/// only walks the document twice more for a span or name the quick search
/// missed, so a 10 MB file adds milliseconds.
public enum OwlGrounding {
    public struct Checked: Sendable, Equatable {
        public var text: String
        /// What wasn't found, in the order the answer states it.
        public var missing: [String]
        /// Code the answer suggests that the document doesn't hold (code documents only).
        public var suggested: [String] = []
        public var changed: Bool { !missing.isEmpty || !suggested.isEmpty }
    }

    /// The note's lead-in.
    public static let notePrefix = String(localized: "Not found in the document:")
    /// The lead-in of the note before an answer that says the document holds a quote that isn't in it.
    public static let claimPrefix = String(localized: "Check this answer. It quotes something I can’t find in the document:")
    /// The softer lead-in for code the answer suggests (a code document, no claim about the document).
    public static let suggestedPrefix = String(localized: "Suggested, not in the document:")

    /// The text an answer may quote or state numbers from.
    public struct Source: Sendable {
        private let texts: [String]
        /// Each text is made contiguous UTF-8 once, here. The panel's document is an NSTextStorage string
        /// bridged to String, and `withUTF8` on a copy of that transcodes the whole text on every search
        /// (about 17 ms per MB: seconds for a summary of a 10 MB file with a dozen unmatched figures).
        public init(_ texts: [String?]) {
            self.texts = texts.compactMap { $0 }.filter { !$0.isEmpty }.map { text in
                var t = text
                t.makeContiguousUTF8()
                return t
            }
        }

        /// `needle` as written, byte for byte.
        func contains(_ needle: String) -> Bool {
            let n = Array(needle.utf8)
            guard !n.isEmpty else { return true }
            return texts.contains { Self.find(n, in: $0) }
        }

        /// `needle` with any run of whitespace matching any other, a straight
        /// quote matching a curly one, quote marks the document has around a
        /// word and the answer left out (`enabled: true` for `"enabled": true`),
        /// and its first letter in either case ("the bus" for "The bus").
        func containsLoosely(_ needle: String) -> Bool {
            let pattern = Self.loosePattern(needle)
            guard !pattern.isEmpty else { return true }
            guard let re = try? NSRegularExpression(pattern: pattern) else { return false }
            return texts.contains { re.firstMatch(in: $0, range: NSRange(location: 0, length: ($0 as NSString).length)) != nil }
        }

        private static func loosePattern(_ needle: String) -> String {
            let mark = "[\"“”'’‘`]?"
            func piece(_ c: Character) -> String {
                switch c {
                case "'": return "['’‘]"
                case "\"": return "[\"“”]"
                default: return NSRegularExpression.escapedPattern(for: String(c))
                }
            }
            var pattern = "", before: Character?
            for c in straight(needle.trimmingCharacters(in: .whitespacesAndNewlines)) {
                defer { before = c }
                guard let b = before else {
                    let lower = c.lowercased(), upper = c.uppercased()
                    pattern = lower != upper && lower.count == 1 && upper.count == 1 ? "[\(lower)\(upper)]" : piece(c)
                    continue
                }
                if c.isWhitespace {
                    if !b.isWhitespace { pattern += mark + #"\s+"# + mark }
                    continue
                }
                let word = c.isLetter || c.isNumber
                if !b.isWhitespace, word != (b.isLetter || b.isNumber) { pattern += mark }
                pattern += piece(c)
            }
            return pattern
        }

        /// A quote with words left out ("StreamWatch(firstByte: timeout, …)"): each part between the dots is there, in that order,
        /// and a part after dots starts at the start of a word or number.
        func containsParts(_ needle: String) -> Bool {
            let parts = needle.replacingOccurrences(of: "...", with: "…").components(separatedBy: "…")
                .map { trimmedQuote($0).trimmingCharacters(in: CharacterSet(charactersIn: "()[]{}<> \t")) }.filter { !$0.isEmpty }
            guard needle.contains("…") || needle.contains("..."), parts.contains(where: { $0.count >= 12 }) else { return false }
            let searches = parts.enumerated().compactMap { i, part in
                try? NSRegularExpression(pattern: (i > 0 ? #"(?<![\p{L}\p{N}])(?<!\p{N}[.,:])"# : "") + Self.loosePattern(part))
            }
            guard searches.count == parts.count else { return false }
            return texts.contains { text in
                let length = (text as NSString).length
                var from = 0
                return searches.allSatisfy {
                    guard let m = $0.firstMatch(in: text, options: .withTransparentBounds, range: NSRange(location: from, length: length - from)) else { return false }
                    from = NSMaxRange(m.range)
                    return true
                }
            }
        }

        /// Case-insensitive, for a name the exact search missed.
        func containsIgnoringCase(_ needle: String) -> Bool {
            texts.contains { ($0 as NSString).range(of: needle, options: [.caseInsensitive, .literal]).location != NSNotFound }
        }

        /// `number` as a whole number: not inside a longer run of digits.
        func containsNumber(_ digits: String) -> Bool {
            let n = Array(digits.utf8)
            return texts.contains { Self.find(n, in: $0, wholeNumber: true) }
        }

        static func straight(_ s: String) -> String {
            s.replacingOccurrences(of: "’", with: "'").replacingOccurrences(of: "‘", with: "'")
                .replacingOccurrences(of: "“", with: "\"").replacingOccurrences(of: "”", with: "\"")
        }

        private static func find(_ needle: [UInt8], in text: String, wholeNumber: Bool = false) -> Bool {
            var t = text
            return t.withUTF8 { hay in
                guard let base = hay.baseAddress, hay.count >= needle.count else { return false }
                var from = 0
                while from + needle.count <= hay.count {
                    let rest = hay.count - from
                    guard let p = needle.withUnsafeBufferPointer({ memmem(base + from, rest, $0.baseAddress!, $0.count) }) else { return false }
                    let at = base.distance(to: p.assumingMemoryBound(to: UInt8.self))
                    if !wholeNumber { return true }
                    let before = at > 0 ? hay[at - 1] : 0, after = at + needle.count < hay.count ? hay[at + needle.count] : 0
                    func digit(_ b: UInt8) -> Bool { b >= 0x30 && b <= 0x39 }
                    if !digit(before), !digit(after) { return true }
                    from = at + 1
                }
                return false
            }
        }
    }

    // `x` or "x" or “x”, one row: paired first, so a short span's closing mark
    // never opens the next (the 12-character floor is applied after).
    private static let quoted = try! NSRegularExpression(
        pattern: #"`([^`\n]+)`|"([^"\n]+)"|“([^”\n]+)”"#)
    // Code punctuation, or `a.b`: a backtick span with any of these is code the model wrote (a fix, a
    // command), which the document needn't hold. Prose and a lone identifier in backticks are still checked,
    // and so is anything in double quotes. A made-up code QUOTE in backticks is not caught; that is the price.
    private static let codeLike = try! NSRegularExpression(pattern: #"[=(){}\[\];<>+*/\\$&^~@|]|->|::|[A-Za-z_]\.[A-Za-z_]"#)
    private static let fence = try! NSRegularExpression(pattern: #"^[ \t]*(?:```|~~~)[^\n]*\n[\s\S]*?(?:^[ \t]*(?:```|~~~)[^\n]*$|\z)"#,
                                                         options: [.anchorsMatchLines])
    /// The quoted spans (with their marks) and code blocks of `answer`, in order, none inside another.
    static func quotations(in answer: String) -> [NSRange] {
        let all = NSRange(location: 0, length: (answer as NSString).length)
        var out: [NSRange] = []
        for r in (fence.matches(in: answer, range: all) + quoted.matches(in: answer, range: all)).map(\.range)
            .sorted(by: { ($0.location, $1.length) < ($1.location, $0.length) })
        where r.location >= (out.last.map(NSMaxRange) ?? 0) { out.append(r) }
        return out
    }

    // 1,234  3.5  1234567  (two digits or more, or with a separator).
    private static let number = try! NSRegularExpression(pattern: #"(?<![\w.,])\d(?:[\d,]*\d)?(?:\.\d+)?(?![\w])"#)
    private static let name = try! NSRegularExpression(pattern: #"\p{Lu}[\p{L}\p{M}'’-]*\p{L}"#)
    private static let listMarker = try! NSRegularExpression(pattern: #"^\s*(?:\d+[.)]|[-*•])\s"#, options: [.anchorsMatchLines])

    /// Words a summary may capitalize without the document saying them.
    private static let common: Set<String> = [
        "january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december",
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday", "i", "i'm", "i'll", "i've", "i'd",
        "markdown", "cedric", "owl", "owlink", "summary", "overview", "note", "notes", "the", "this", "that", "these", "those",
        "it", "its", "they", "there", "here", "also", "however", "overall", "in", "on", "at", "for", "and", "but", "or", "if",
        "while", "although", "because", "since", "after", "before", "then", "next", "first", "second", "third", "finally",
        "lines", "line", "yes", "no", "not", "sure", "okay", "ok", "english", "swift", "python", "javascript", "typescript", "html",
        "professor", "doctor", "mister", "mrs", "miss", "madam", "president", "chairman", "director", "captain", "king", "queen", "saint",
        "css", "json", "yaml", "xml", "sql", "csv", "c", "ruby", "shell", "diff", "ini", "pdf", "url", "api", "id",
    ]

    // The Summarize rules are deliberately loose (HK-47's condition, with the six `summary`
    // eval cases and OwlGroundingTests' paraphrase bank as the evidence):
    //  - skipped, because the model rounded or derived them rather than copied them: a figure
    //    with an approximator ("about", "roughly", "over", "~") or a magnitude word
    //    ("thousand", "million"), a figure with "%", and a figure with three trailing zeros;
    //  - accepted as the same thing: other thousands separators (1.187, 1 187, 1'187),
    //    possessives and plurals (Smith's, the Smiths), a stem of four letters (Norwegian for
    //    Norway), honorifics and title-case headings.
    // A false "Not found in the document" note on a correct summary does more harm than a
    // missed invented round figure. Nobody should tighten these rules without re-running the
    // summary eval (OwlToolEvalLiveTests) and checking it still shows 0 false notes.

    /// `answer` with a note after it listing the quoted spans (and, when
    /// `facts`, the numbers and names) that `source` doesn't hold. `ignoring`
    /// are strings that are not claims (the file name, the language).
    /// `claimsFirst` puts the note before the answer when the answer says the document holds a quote that isn't in it
    /// (not for a part of a review, whose text is merged with the other parts').
    public static func check(_ answer: String, source: Source, facts: Bool, ignoring: [String] = [], codeDocument: Bool = false,
                             claimsFirst: Bool = false) -> Checked {
        guard !answer.isEmpty, !answer.contains(notePrefix), !answer.contains(suggestedPrefix), !answer.contains(claimPrefix) else { return Checked(text: answer, missing: []) }
        let ns = answer as NSString
        let all = NSRange(location: 0, length: ns.length)
        // Code blocks the model writes are its own, not quotes of the document.
        let fenced = fence.matches(in: answer, range: all).map(\.range)
        func inFence(_ r: NSRange) -> Bool { fenced.contains { NSIntersectionRange($0, r).length > 0 } }
        var missing: [String] = []
        var seen = Set<String>()
        func report(_ s: String) { if seen.insert(s.lowercased()).inserted { missing.append(s) } }
        var suggested: [String] = []
        /// Of `missing`, the quotes the answer says are the document's.
        var claims: [String] = []
        var claimed: [(NSRange, String)] = []
        for m in quoted.matches(in: answer, range: all) where !inFence(m.range) {
            let g = (1...3).map { m.range(at: $0) }.first { $0.location != NSNotFound }!
            var span = ns.substring(with: g)
            // "31| text": a quoted numbered row; the text is the claim.
            if let p = span.range(of: #"^\d+\|\s?"#, options: .regularExpression) { span.removeSubrange(p) }
            span = span.trimmingCharacters(in: .whitespaces)
            guard span.count >= 12 else { continue }
            claimed.append((m.range, span))
            // The sentence's own punctuation or a nested quote mark inside the quotes ("Licensing terms,") is
            // not part of the quote: check the span without it (cedric-use-03). The span as written still
            // counts when the document holds it that way.
            let bare = trimmedQuote(span)
            guard !bare.isEmpty else { continue }
            // A code-like backtick span is code the model wrote. In a prose document it is its own suggestion
            // and is not checked. In a code document it is checked: no flag when the document holds it; "Not found"
            // when its sentence says it is the document's (`attributed`); else a softer "suggested" label.
            let code = m.range(at: 1).location != NSNotFound
                && codeLike.firstMatch(in: span, range: NSRange(location: 0, length: (span as NSString).length)) != nil
            if code, !codeDocument { continue }
            if source.contains(span) || source.contains(Source.straight(span)) || source.containsLoosely(span) { continue }
            if bare != span, source.contains(bare) || source.contains(Source.straight(bare)) || source.containsLoosely(bare) { continue }
            if source.containsParts(span) { continue }
            if !code, isCorrection(ns, m.range) { continue }
            // "change line 3 to `…`" names a line, but the code is what it should become.
            if code, isCorrection(ns, m.range) || !attributed(ns, m.range) { if !suggested.contains(span) { suggested.append(span) } } else {
                report(span)
                if claimsFirst, claimsDocument(ns, m.range), !claims.contains(where: { $0.lowercased() == span.lowercased() }) { claims.append(span) }
            }
        }
        if facts {
            let cited = OwlCitations.find(answer).map(\.range)
            func inQuote(_ r: NSRange) -> Bool { claimed.contains { NSIntersectionRange($0.0, r).length > 0 } }
            func skip(_ r: NSRange) -> Bool {
                inFence(r) || inQuote(r) || cited.contains { NSIntersectionRange($0, r).length > 0 }
            }
            let markers = listMarker.matches(in: answer, range: all).map(\.range)
            for m in number.matches(in: answer, range: all) where !skip(m.range) {
                if markers.contains(where: { NSIntersectionRange($0, m.range).length > 0 }) { continue }
                let raw = ns.substring(with: m.range)
                let digits = raw.filter { $0.isNumber }
                guard digits.count >= 2 else { continue }
                // A paraphrase, not a claim: "about 1,200", "1.2 million", "40%", a round figure.
                if isApproximate(ns, m.range, digits: digits) { continue }
                // 4,200 ~ 4200 ~ 4.200 ~ 4 200; a decimal as written.
                let plain = raw.replacingOccurrences(of: ",", with: "")
                var forms: Set<String> = [raw, plain, grouped(plain)]
                if !plain.contains(".") {
                    forms.insert(grouped(plain).replacingOccurrences(of: ",", with: "."))
                    forms.insert(grouped(plain).replacingOccurrences(of: ",", with: " "))
                    forms.insert(grouped(plain).replacingOccurrences(of: ",", with: "\u{202F}"))
                    forms.insert(grouped(plain).replacingOccurrences(of: ",", with: "'"))
                }
                if !forms.contains(where: { source.containsNumber($0) }) { report(raw) }
            }
            let skipNames = Set(common.union(ignoring.flatMap { $0.lowercased().split { !$0.isLetter && $0 != "'" }.map(String.init) }))
            for m in name.matches(in: answer, range: all) where !skip(m.range) {
                var word = ns.substring(with: m.range)
                if word.hasSuffix("'s") || word.hasSuffix("’s") { word = String(word.dropLast(2)) }
                guard word.count >= 3, !skipNames.contains(word.lowercased()), !startsSentence(ns, m.range.location),
                      !inTitleRun(ns, m.range.location) else { continue }
                if source.contains(word) || source.containsIgnoringCase(word) { continue }
                // Smiths, Norwegian for Norway: a stem of the word is there.
                let stem = String(word.prefix(4))
                if word.count >= 5, source.containsIgnoringCase(stem) { continue }
                if word.hasSuffix("s"), source.containsIgnoringCase(String(word.dropLast())) { continue }
                report(word)
            }
        }
        guard !missing.isEmpty || !suggested.isEmpty else { return Checked(text: answer, missing: []) }
        func shownForm(_ m: String) -> String {
            m.count > 60 ? "\"\(m.prefix(57))…\"" : m.allSatisfy({ $0.isNumber || ",.".contains($0) }) ? m : "\"\(m)\""
        }
        func listed(_ items: [String]) -> String { items.prefix(5).map(shownForm).joined(separator: ", ") + (items.count > 5 ? ", …" : "") }
        var out = answer.trimmingCharacters(in: .newlines)
        let first = Set(claims.map { $0.lowercased() })
        let after = missing.filter { !first.contains($0.lowercased()) }
        if !claims.isEmpty { out = "\(claimPrefix) \(listed(claims)).\n\n" + out }
        if !after.isEmpty { out += "\n\n(\(notePrefix) \(listed(after)).)" }
        if !suggested.isEmpty { out += "\n\n(\(suggestedPrefix) \(listed(suggested)).)" }
        return Checked(text: out, missing: missing, suggested: suggested)
    }

    private static let edgePunctuation = CharacterSet(charactersIn: ",.;:!?…")
    private static let edgeQuotes = CharacterSet(charactersIn: "\"'“”‘’`")

    /// `span` without the punctuation of the sentence around the quote and without quote marks left at its edges.
    static func trimmedQuote(_ span: String) -> String {
        span.trimmingCharacters(in: .whitespaces.union(edgePunctuation).union(edgeQuotes))
    }

    // Phrases that make a sentence a claim about the document ("the code says", "is defined as"). Kept
    // short on purpose: anything else about a span that is not in the document is only a suggestion.
    private static let attribution = try! NSRegularExpression(
        pattern: #"\bthe (?:code|document|file|script|text|source) (?:says|does|sets|defines|declares|reads|has)\b|\b(?:is|are) (?:defined|declared|set) (?:as|to)\b"#,
        options: [.caseInsensitive])

    /// The sentence holding `r` cites a line ("line 40", "lines 3–5": whatever `OwlCitations` reads) or uses
    /// an attribution phrase. A sentence ends at a newline or at . ! ? followed by white space.
    private static func attributed(_ ns: NSString, _ r: NSRange) -> Bool {
        let sentence = ns.substring(with: sentenceRange(ns, r))
        return !OwlCitations.find(sentence).isEmpty
            || attribution.firstMatch(in: sentence, range: NSRange(location: 0, length: (sentence as NSString).length)) != nil
    }

    private static func sentenceRange(_ ns: NSString, _ r: NSRange) -> NSRange {
        func ends(_ i: Int) -> Bool {
            let c = ns.character(at: i)
            if c == 0x0A || c == 0x0D { return true }
            guard c == 0x2E || c == 0x21 || c == 0x3F else { return false }
            return i + 1 >= ns.length || [0x20, 0x09, 0x0A, 0x0D].contains(ns.character(at: i + 1))
        }
        var a = r.location
        while a > 0, !ends(a - 1) { a -= 1 }
        var b = NSMaxRange(r)
        while b < ns.length, !ends(b) { b += 1 }
        return NSRange(location: a, length: b - a)
    }

    // What the document says or its code does ("it says", "the query selects rows where").
    private static let documentVerb = try! NSRegularExpression(
        pattern: #"\b(?:says?|states?|reads?|mentions?|contains?|shows?|lists?|notes?|describes?|reports?|refers?|writes?|wrote|said|includes?|has|have|holds?|uses?|selects?|updates?|deletes?|sets?|checks?|calls?|returns?|defines?|declares?|matches|filters?|according to)\b"#,
        options: [.caseInsensitive])
    // Words of advice: what comes after them is the model's own text, whatever line it names.
    private static let advice = try! NSRegularExpression(
        pattern: #"\b(?:should|could|would|might|must|need(?:s|ed)?|instead|change[ds]?|changing|replac(?:e|es|ed|ing)|fix(?:es|ed)?|correct(?:s|ed|ion)?|suggest(?:s|ed|ion)?|try|consider|add(?:s|ed|ing)?|rewrit(?:e|es|ten|ing)|rephrase[ds]?|better|clearer|shorter|version|example|e\.g|such as|a draft|not|never|no|without|missing)\b|n['’]t\b"#,
        options: [.caseInsensitive])

    // "No, the letter says …", "For example, line 3 …": an opening, not advice.
    private static let opening = try! NSRegularExpression(pattern: #"^\W*(?:no|for example|for instance|e\.g\.)\s*[,:—–-]\s*"#, options: [.caseInsensitive])
    // After a quote that opens its sentence: `"…" is what line 4 says`, `"…" appears in the letter`.
    private static let placed = try! NSRegularExpression(
        pattern: #"^\W*(?:(?:is|are|was) what\b.*\b(?:says?|said|reads?|states?|does|do|has|contains?|shows?)\b|(?:is|are|appears?|occurs?|comes)\s+(?:on|in|at|from)\s+(?:lines?\b|the (?:code|document|file|script|text|source|letter)\b))"#,
        options: [.caseInsensitive])

    /// The words before the quote, in its sentence, say it is the document's, and none of them make it advice. A quote
    /// that opens its sentence goes by the words after it.
    private static func claimsDocument(_ ns: NSString, _ r: NSRange) -> Bool {
        let s = sentenceRange(ns, r)
        let before = ns.substring(with: NSRange(location: s.location, length: r.location - s.location))
        // What an earlier quote in the sentence says is not the answer's own wording.
        let words = quoted.stringByReplacingMatches(in: before, range: NSRange(location: 0, length: (before as NSString).length), withTemplate: "“”")
        func whole(_ s: String) -> NSRange { NSRange(location: 0, length: (s as NSString).length) }
        guard words.contains(where: { $0.isLetter || $0.isNumber }) else {
            let after = ns.substring(with: NSRange(location: NSMaxRange(r), length: NSMaxRange(s) - NSMaxRange(r)))
            return placed.firstMatch(in: after, range: whole(after)) != nil && advice.firstMatch(in: after, range: whole(after)) == nil
        }
        let said = opening.stringByReplacingMatches(in: words, range: whole(words), withTemplate: "")
        guard advice.firstMatch(in: said, range: whole(said)) == nil else { return false }
        let first = (said as NSString).rangeOfCharacter(from: .letters).location
        return !OwlCitations.find(said).isEmpty || documentVerb.matches(in: said, range: whole(said)).contains {
            // "Note: …", "Include …", "Use …": an order or a label, not what the document says.
            $0.range.location != first || (said as NSString).substring(with: $0.range).lowercased().hasSuffix("s")
                || $0.range.length > 9 // "According to"
        }
    }

    private static let correction = try! NSRegularExpression(
        pattern: #"(?:\bshould\s+(?:\w+\s+)?(?:be|read|say)|\b(?:change|correct|fix|rewrite|rephrase)(?:d|ed)?\b[^.\n]{0,120}\b(?:to|as)|\breplaced?\b[^.\n]{0,120}\b(?:with|by)|→|->|⇒)\s*(?:\*\*)?$"#,
        options: [.caseInsensitive])

    /// The words right before the quote say it is what the text should become ("X" should be "Y"), so it isn't in it.
    private static func isCorrection(_ ns: NSString, _ r: NSRange) -> Bool {
        let from = max(0, r.location - 200)
        let before = ns.substring(with: NSRange(location: from, length: r.location - from)) as NSString
        return correction.firstMatch(in: before as String, range: NSRange(location: 0, length: before.length)) != nil
    }

    private static let approximators = ["about", "around", "roughly", "approximately", "approx", "nearly", "almost", "over", "under",
                                        "some", "circa", "close to", "more than", "less than", "up to", "just over", "just under", "~"]
    private static let magnitudes = ["%", "percent", "thousand", "million", "billion", "k ", "m "]

    /// A figure the model rounded or derived rather than copied.
    private static func isApproximate(_ ns: NSString, _ r: NSRange, digits: String) -> Bool {
        // Three or more trailing zeros: a round figure (5,000; 20,000). "about 1,200" is caught below.
        if digits.hasSuffix("000") { return true }
        let after = ns.substring(with: NSRange(location: NSMaxRange(r), length: min(12, ns.length - NSMaxRange(r)))).lowercased()
        if magnitudes.contains(where: { after.hasPrefix($0) || after.hasPrefix(" " + $0) }) { return true }
        let before = ns.substring(with: NSRange(location: max(0, r.location - 16), length: min(16, r.location))).lowercased()
        return approximators.contains { before.hasSuffix($0 + " ") || before.hasSuffix($0) }
    }

    /// A capitalized word inside a title-case run ("Key Points", "Main Themes") that starts a sentence or heading.
    private static func inTitleRun(_ ns: NSString, _ at: Int) -> Bool {
        var i = at
        while true {
            // Back over one space to the word before.
            guard i >= 2, ns.character(at: i - 1) == 0x20 else { return false }
            var j = i - 1
            while j > 0, let u = UnicodeScalar(ns.character(at: j - 1)), CharacterSet.letters.contains(u) || u == "'" { j -= 1 }
            guard j < i - 1, let first = UnicodeScalar(ns.character(at: j)), CharacterSet.uppercaseLetters.contains(first) else { return false }
            if startsSentence(ns, j) { return true }
            i = j
        }
    }

    /// Whether the word at `at` begins a sentence, a line or a list item.
    private static func startsSentence(_ ns: NSString, _ at: Int) -> Bool {
        var i = at - 1
        while i >= 0, let u = UnicodeScalar(ns.character(at: i)), u == " " || u == "\t" { i -= 1 }
        guard i >= 0, let u = UnicodeScalar(ns.character(at: i)) else { return true }
        return ".!?:\n\r#*-•>(\"“`[".unicodeScalars.contains(u)
    }

    /// "4200" as "4,200".
    private static func grouped(_ digits: String) -> String {
        let whole = digits.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        guard let int = whole.first, int.count > 3, int.allSatisfy(\.isNumber) else { return digits }
        var out = "", n = 0
        for ch in int.reversed() { if n > 0, n % 3 == 0 { out.append(",") }; out.append(ch); n += 1 }
        return String(out.reversed()) + (whole.count > 1 ? "." + whole[1] : "")
    }
}
