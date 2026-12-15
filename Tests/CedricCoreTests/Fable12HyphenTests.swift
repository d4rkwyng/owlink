import Testing
@testable import CedricCore

/// A past-tense verb glued to a letter or digit by a hyphen is a compound word,
/// not a claim that an edit already happened, unless the word after the hyphen
/// is a function word ("Fixed-the typo"); see `Fable12ClaimShapeTests`.
@Suite struct Fable12HyphenTests {
    /// "Fixed-width" at a sentence start is a compound adjective, so the line stays as written.
    @Test func fable12SentenceStart_FIX() {
        #expect(OwlProposalWording.guardClaims("Fixed-width fonts are easier to read.", proposals: 1)
                == "Fixed-width fonts are easier to read.")
    }

    /// The claims are reworded ("Fixed the", "Updated-at" as on main); "Fixed-width" stays a compound.
    @Test func fable12MultiMatch_FIX() {
        #expect(OwlProposalWording.guardClaims(
            "Fixed-width text here. Fixed the typo. Updated-at is a column.",
            proposals: 1
        ) == "Fixed-width text here. Proposed fix: the typo. Proposed update: -at is a column.")
    }

    /// A hyphenated list item stays; the next item's bare "Fixed" is still a claim.
    @Test func fable12ListItem_FIX() {
        #expect(OwlProposalWording.guardClaims(
            "Notes:\n- Fixed-width fonts\n- Fixed the bound",
            proposals: 1
        ) == "Notes:\n- Fixed-width fonts\n- Proposed fix: the bound")
    }

    /// A compound at the end of the text, with no trailing newline, stays put.
    @Test func fable12EndOfText_FIX() {
        #expect(OwlProposalWording.guardClaims("Fixed the loop.\nFixed-width", proposals: 1)
                == "Proposed fix: the loop.\nFixed-width")
    }

    /// "is now fixed-width" is a compound adjective, not a passive edit claim.
    @Test func fable12Passive_FIX() {
        #expect(OwlProposalWording.guardClaims("The font is now fixed-width.", proposals: 1)
                == "The font is now fixed-width.")
    }

    /// A non-breaking hyphen (U+2011) also glues a compound word, so it is not a claim.
    @Test func fable12NonBreakingHyphen_FIX() {
        #expect(OwlProposalWording.guardClaims("Fixed\u{2011}width fonts.", proposals: 1)
                == "Fixed\u{2011}width fonts.")
    }

    /// A bare past-tense claim is still reworded as a proposal.
    @Test func fable12PlainFixed_GUARD() {
        #expect(OwlProposalWording.guardClaims("Fixed the typo.", proposals: 1)
                == "Proposed fix: the typo.")
    }

    /// A hyphen with spaces around it is not a compound, so the space after the verb is still consumed.
    @Test func fable12SpacedHyphen_GUARD() {
        #expect(OwlProposalWording.guardClaims("Fixed - the loop", proposals: 1)
                == "Proposed fix: - the loop")
    }

    /// A first-person past-tense claim is still reworded as a proposal.
    @Test func fable12FirstPerson_GUARD() {
        #expect(OwlProposalWording.guardClaims("I updated the header.", proposals: 1)
                == "I propose updating the header.")
    }

    /// Rewriting a bare claim and a first-person claim is stable on a second pass.
    @Test func fable12IdempotentMixed_GUARD() {
        let mixed = "Fixed the typo. I updated the header."
        let once = OwlProposalWording.guardClaims(mixed, proposals: 1)
        #expect(once == "Proposed fix: the typo. I propose updating the header.")
        #expect(OwlProposalWording.guardClaims(once, proposals: 1) == once)
    }
}
