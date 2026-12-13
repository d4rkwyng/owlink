import Testing
@testable import CedricCore

/// astra-346: multi-scalar characters must fold by the whole folded sequence.
/// A woman-scientist (U+1F469 U+200D U+1F52C) and a woman-technologist
/// (U+1F469 U+200D U+1F4BB) are different characters. The US and Ukraine
/// flags are each one Character and share the first regional indicator
/// (U+1F1FA). Guard scores are the unfixed matcher's results.
@Suite struct astra346Tests {
    private static let scientist = "\u{1F469}\u{200D}\u{1F52C}"
    private static let technologist = "\u{1F469}\u{200D}\u{1F4BB}"
    private static let unitedStates = "\u{1F1FA}\u{1F1F8}"
    private static let ukraine = "\u{1F1FA}\u{1F1E6}"

    private func candidate(_ title: String) -> CommandMatcher.Candidate {
        CommandMatcher.Candidate(id: title, title: title, path: "")
    }

    /// FIX: a woman-scientist query does not match a woman-technologist title.
    @Test func astra346WomanScientistDoesNotMatchTechnologist() {
        #expect(CommandMatcher.score(Self.scientist, candidate(Self.technologist)) == nil)
    }

    /// FIX: a woman-technologist query does not match a woman-scientist title.
    @Test func astra346WomanTechnologistDoesNotMatchScientist() {
        #expect(CommandMatcher.score(Self.technologist, candidate(Self.scientist)) == nil)
    }

    /// FIX: the same woman-scientist sequence still matches inside a title.
    @Test func astra346WomanScientistMatchesTheSameSequence() {
        let title = "Emoji \(Self.scientist) menu"
        #expect(CommandMatcher.score(Self.scientist, candidate(title)) == 1039)
    }

    /// FIX: US and Ukraine flags share the first regional indicator and are not equal.
    @Test func astra346FlagSequencesAreNotEqual() {
        #expect(Self.unitedStates.count == 1)
        #expect(Self.ukraine.count == 1)
        let us = Character(Self.unitedStates)
        let ua = Character(Self.ukraine)
        #expect(CommandMatcher.fold(us) != CommandMatcher.fold(ua))
        #expect(CommandMatcher.score(Self.unitedStates, candidate(Self.ukraine)) == nil)
        #expect(CommandMatcher.score(Self.ukraine, candidate(Self.unitedStates)) == nil)
    }

    /// FIX: a decomposed e + U+0301 title still matches the query "é".
    @Test func astra346DecomposedAcuteStillMatchesPrecomposed() {
        #expect(CommandMatcher.score("\u{00E9}", candidate("e\u{0301}")) == 1079)
    }

    /// GUARD: "resume" still matches "Résumé".
    @Test func astra346ResumeStillMatchesAccentedResume() {
        #expect(CommandMatcher.score("resume", candidate("Résumé")) == 1114)
    }

    /// GUARD: width folding still matches a fullwidth letter.
    @Test func astra346WidthFoldingStillMatches() {
        #expect(CommandMatcher.score("RESUMEW", candidate("Résumé \u{FF37}ide")) == 1058)
    }

    /// GUARD: a single-scalar emoji still matches itself.
    @Test func astra346PlainEmojiStillMatchesItself() {
        #expect(CommandMatcher.score("\u{1F600}", candidate("\u{1F600}")) == 1079)
    }
}
