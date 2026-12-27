import Foundation

/// astra-821: which spelling language the owl's "Fix N typos?" checks and
/// guesses in. The checker was asked with nil, so the system language
/// decided, and a British document on a US Mac had "harbour" "fixed" to
/// "harbor". The language is the user's own choice when "Automatic by
/// Language" is off; otherwise, for English, the variant the document is
/// written in (British or American spellings it uses), else the checker's
/// language. Pure: the checker answers come in through closures.
public enum SpellLanguageChoice {
    public static let american = "en_US"
    public static let british = "en_GB"

    /// Words looked at, at most, to tell the document's English variant.
    public static let sampleLimit = 400

    public static func isEnglish(_ language: String) -> Bool {
        language == "en" || language.hasPrefix("en_") || language.hasPrefix("en-")
    }

    /// A language the checker can be asked in by name (not "", not Multilingual).
    static func named(_ language: String) -> Bool {
        !language.isEmpty && language != "Multilingual"
    }

    /// The distinct words (letters, with inner apostrophes) of `text`, lower
    /// case, in order, at most `sampleLimit`. Words with capitals inside or
    /// all capitals are left out (names, acronyms).
    public static func sampleWords(_ text: String, limit: Int = sampleLimit) -> [String] {
        var seen = Set<String>(), out: [String] = []
        let ns = text as NSString
        var i = 0
        while i < ns.length, out.count < limit {
            guard let u = UnicodeScalar(ns.character(at: i)), CharacterSet.letters.contains(u) else { i += 1; continue }
            let start = i
            while i < ns.length, let v = UnicodeScalar(ns.character(at: i)),
                  CharacterSet.letters.contains(v) || v == "'" || v == "\u{2019}" { i += 1 }
            let w = ns.substring(with: NSRange(location: start, length: i - start))
                .trimmingCharacters(in: CharacterSet(charactersIn: "'\u{2019}"))
            guard w.count >= 3, w == w.lowercased() || w == w.prefix(1).uppercased() + w.dropFirst().lowercased() else { continue }
            let lower = w.lowercased()
            if seen.insert(lower).inserted { out.append(lower) }
        }
        return out
    }

    /// The English variant the document is written in: "en_GB" when more of
    /// its words are British-only spellings than American-only ones, "en_US"
    /// the other way round, nil when neither (or a tie): the caller's default.
    /// `misspelled(word, language)`: the checker flags `word` in `language`.
    public static func documentEnglish(_ text: String, misspelled: (String, String) -> Bool) -> String? {
        var britishVotes = 0, americanVotes = 0
        for w in sampleWords(text) {
            let badUS = misspelled(w, american), badGB = misspelled(w, british)
            if badUS, !badGB { britishVotes += 1 }
            if badGB, !badUS { americanVotes += 1 }
        }
        if britishVotes > americanVotes { return Self.british }
        if americanVotes > britishVotes { return Self.american }
        return nil
    }

    /// The language to check and guess in, or nil to leave it to the checker
    /// (as before) when nothing is known.
    /// - `userLanguage`: NSSpellChecker.language().
    /// - `automatic`: NSSpellChecker.automaticallyIdentifiesLanguages.
    public static func language(userLanguage: String, automatic: Bool, documentText: String,
                                misspelled: (String, String) -> Bool) -> String? {
        // The user picked a spelling language: theirs.
        if !automatic, named(userLanguage) { return userLanguage }
        if named(userLanguage), !isEnglish(userLanguage) { return userLanguage }
        // English: the document's variant when it shows one.
        if let doc = documentEnglish(documentText, misspelled: misspelled) { return doc }
        if named(userLanguage), userLanguage != "en" { return userLanguage }
        return nil
    }

    /// A guess that only changes capitals ("harbour" → "Harbour") is not a
    /// typo fix.
    public static func isCaseOnlyChange(_ word: String, _ guess: String) -> Bool {
        word != guess && word.lowercased() == guess.lowercased()
    }

    /// The checker's `guesses` for a misspelled word with the best one
    /// first, which is the one Fix All uses and Fix Typos… preselects. The
    /// guesses come by likeness alone ("dont": "done", "libary": "Libra"),
    /// while macOS's autocorrection (`correction`, nil when it isn't sure)
    /// also weighs how common a word is ("don't", "library"). A correction
    /// that splits the word stays where the guesses have it: "adress" is
    /// "address", not "a dress"; only "alot" is nearly always "a lot".
    public static func bestFirst(_ guesses: [String], correction: String?) -> [String] {
        guard let correction, !correction.isEmpty, !correction.contains(" ") || correction.lowercased() == "a lot" else { return guesses }
        return [correction] + guesses.filter { $0 != correction }
    }

    /// The bubble's list of what Fix All would change: "harbour → harbor"
    /// per word (each word once), at most `limit` lines, then "and N more".
    public static func reviewList(_ pairs: [(word: String, replacement: String)], limit: Int = 8) -> String {
        var seen = Set<String>(), lines: [String] = []
        for p in pairs {
            let key = p.word + "\u{0}" + p.replacement
            if seen.insert(key).inserted { lines.append("\(p.word) → \(p.replacement)") }
        }
        var shown = Array(lines.prefix(limit))
        if lines.count > limit { shown.append("and \(lines.count - limit) more") }
        return shown.joined(separator: "\n")
    }
}
