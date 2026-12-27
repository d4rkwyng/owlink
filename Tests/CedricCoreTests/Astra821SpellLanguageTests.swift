import Foundation
import Testing
@testable import CedricCore

/// astra-821: Fix All typos uses the document's or the user's spelling
/// language, and the bubble lists the words and their replacements.
@Suite struct Astra821SpellLanguageTests {
    /// A stand-in checker: British-only and American-only spellings.
    static let britishOnly: Set<String> = ["harbour", "colour", "theatre", "organise"]
    static let americanOnly: Set<String> = ["harbor", "color", "theater", "organize"]
    static func fake(_ word: String, _ language: String) -> Bool {
        if language == "en_US" { return britishOnly.contains(word) || ["teh", "recieve"].contains(word) }
        if language == "en_GB" { return americanOnly.contains(word) || ["teh", "recieve"].contains(word) }
        return false
    }

    @Test func britishDocumentOnAUSCheckerIsCheckedInBritish() {
        let text = "The harbour was calm, the colour of the sea grey. We saw the theatre."
        let lang = SpellLanguageChoice.language(userLanguage: "en", automatic: true, documentText: text, misspelled: Self.fake)
        #expect(lang == "en_GB")
    }

    @Test func americanDocumentStaysAmerican() {
        let text = "The harbor was calm, the color of the sea gray. We saw the theater."
        let lang = SpellLanguageChoice.language(userLanguage: "en", automatic: true, documentText: text, misspelled: Self.fake)
        #expect(lang == "en_US")
    }

    @Test func noRegionalEvidenceLeavesTheCheckerAsBefore() {
        let text = "A plain sentence with a teh typo and nothing regional."
        let lang = SpellLanguageChoice.language(userLanguage: "en", automatic: true, documentText: text, misspelled: Self.fake)
        #expect(lang == nil)
    }

    @Test func usersChosenLanguageWinsOverTheDocument() {
        let text = "The harbour and the colour and the theatre."
        let lang = SpellLanguageChoice.language(userLanguage: "en_US", automatic: false, documentText: text, misspelled: Self.fake)
        #expect(lang == "en_US")
        let gb = SpellLanguageChoice.language(userLanguage: "en_GB", automatic: false, documentText: "The harbor and the color.", misspelled: Self.fake)
        #expect(gb == "en_GB")
    }

    @Test func nonEnglishUserLanguageIsKept() {
        let lang = SpellLanguageChoice.language(userLanguage: "fr_FR", automatic: true, documentText: "Le port.", misspelled: Self.fake)
        #expect(lang == "fr_FR")
    }

    @Test func tieIsNoEvidence() {
        let text = "The harbour and the color."
        #expect(SpellLanguageChoice.documentEnglish(text, misspelled: Self.fake) == nil)
    }

    @Test func sampleSkipsNamesAndAcronyms() {
        let words = SpellLanguageChoice.sampleWords("NASA Harbour harbour iPhone colour")
        #expect(words == ["harbour", "colour"])
    }

    @Test func reviewListShowsWordsAndReplacementsOnce() {
        let list = SpellLanguageChoice.reviewList([(word: "teh", replacement: "the"), (word: "recieve", replacement: "receive"),
                                                   (word: "teh", replacement: "the")])
        #expect(list == "teh → the\nrecieve → receive")
    }

    @Test func reviewListCapsLongLists() {
        let pairs = (1...10).map { (word: "w\($0)", replacement: "r\($0)") }
        let lines = SpellLanguageChoice.reviewList(pairs, limit: 8).split(separator: "\n")
        #expect(lines.count == 9)
        #expect(lines.last == "and 2 more")
    }

    @Test func caseOnlyGuessIsNotAFix() {
        #expect(SpellLanguageChoice.isCaseOnlyChange("harbour", "Harbour"))
        #expect(!SpellLanguageChoice.isCaseOnlyChange("teh", "the"))
        #expect(!SpellLanguageChoice.isCaseOnlyChange("teh", "teh"))
    }

    /// Guesses and corrections as macOS 15 and 26 give them.
    @Test func bestFirstPrefersTheCorrection() {
        #expect(SpellLanguageChoice.bestFirst(["done", "don't", "Don", "wont"], correction: "don't") == ["don't", "done", "Don", "wont"])
        #expect(SpellLanguageChoice.bestFirst(["Libra", "library"], correction: "library").first == "library")
        #expect(SpellLanguageChoice.bestFirst(["wish", "with"], correction: "which") == ["which", "wish", "with"], "one the guesses lack")
        #expect(SpellLanguageChoice.bestFirst(["alto", "alit", "slot", "a lot"], correction: "a lot").first == "a lot")
    }

    /// GUARD: no correction, or one that splits a word, leaves the guesses as they are.
    @Test func bestFirstKeepsTheGuessesOtherwise() {
        #expect(SpellLanguageChoice.bestFirst(["wetter", "whether"], correction: nil) == ["wetter", "whether"])
        #expect(SpellLanguageChoice.bestFirst(["address", "dress", "a dress"], correction: "a dress") == ["address", "dress", "a dress"])
        #expect(SpellLanguageChoice.bestFirst([], correction: nil).isEmpty)
        #expect(SpellLanguageChoice.bestFirst(["the"], correction: "the") == ["the"])
    }
}
