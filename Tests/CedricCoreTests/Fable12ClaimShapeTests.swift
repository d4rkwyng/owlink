import Testing
@testable import CedricCore

/// A hyphen before a function word is still an edit claim. A hyphen before
/// a content word stays a compound.
@Suite struct Fable12ClaimShapeTests {
    /// "Fixed-the" is a claim: "the" is a function word, so the hyphen is not a compound.
    @Test func fable12cBareThe_FIX() {
        #expect(OwlProposalWording.guardClaims("Fixed-the typo", proposals: 1)
                == "Proposed fix: -the typo")
    }

    /// "Fixed-a" is a claim: "a" is a function word, and the noun is still "fix".
    @Test func fable12cBareA_FIX() {
        #expect(OwlProposalWording.guardClaims("Fixed-a typo", proposals: 1)
                == "Proposed fix: -a typo")
    }

    /// "Updated-please" is a claim: "please" is a function word, and the noun is "update".
    @Test func fable12cBarePlease_FIX() {
        #expect(OwlProposalWording.guardClaims("Updated-please review", proposals: 1)
                == "Proposed update: -please review")
    }

    /// The first-person match stops at the verb, so the hyphenated function word stays after the gerund.
    @Test func fable12cFirstPersonThe_FIX() {
        #expect(OwlProposalWording.guardClaims("I fixed-the typo.", proposals: 1)
                == "I propose fixing-the typo.")
    }

    /// The passive match stops at the verb, so the hyphenated function word stays after the Apply wording.
    @Test func fable12cPassivePlease_FIX() {
        #expect(OwlProposalWording.guardClaims("The typo has been fixed-please review.", proposals: 1)
                == "The typo would be fixed (once you press Apply)-please review.")
    }

    /// Three claims are reworded ("Fixed-the", "Updated-at" as on main, "I fixed-it"); "Fixed-width" is a compound and stays.
    @Test func fable12cMultiMatch_FIX() {
        #expect(OwlProposalWording.guardClaims(
            "Fixed-width text. Fixed-the typo. Updated-at is a column. I fixed-it too.",
            proposals: 1
        ) == "Fixed-width text. Proposed fix: -the typo. Proposed update: -at is a column. I propose fixing-it too.")
    }

    /// A bullet at the start of the text is not a lead, and "width" is not a function word, so neither item changes.
    @Test func fable12cListItem_GUARD() {
        #expect(OwlProposalWording.guardClaims(
            "- Fixed-the bound\n- Fixed-width fonts",
            proposals: 1
        ) == "- Fixed-the bound\n- Fixed-width fonts")
    }

    /// A real list: after a newline the bullet is a lead, so the first item's "Fixed-the" is reworded and "Fixed-width" stays.
    @Test func fable12cListItemAfterNewline_FIX() {
        #expect(OwlProposalWording.guardClaims(
            "Notes:\n- Fixed-the bound\n- Fixed-width fonts",
            proposals: 1
        ) == "Notes:\n- Proposed fix: -the bound\n- Fixed-width fonts")
    }

    /// The opening compound stays; the function-word claim on the last line, with no trailing newline, is reworded.
    @Test func fable12cEndOfText_FIX() {
        #expect(OwlProposalWording.guardClaims("Fixed-width.\nFixed-the", proposals: 1)
                == "Fixed-width.\nProposed fix: -the")
    }

    /// Matching is case-insensitive, and the replacement noun is the lowercased verb's table entry.
    @Test func fable12cUpperThe_FIX() {
        #expect(OwlProposalWording.guardClaims("FIXED-THE typo", proposals: 1)
                == "Proposed fix: -THE typo")
    }

    /// U+2011 before a function word is a claim, and the non-breaking hyphen is left in place.
    @Test func fable12cNonBreakingThe_FIX() {
        #expect(OwlProposalWording.guardClaims("Fixed\u{2011}the typo", proposals: 1)
                == "Proposed fix: \u{2011}the typo")
    }

    /// "at" is glue, as on main: "I updated-at the field" is a first-person claim and is reworded.
    @Test func fable12cFirstPersonAt_GUARD() {
        #expect(OwlProposalWording.guardClaims("I updated-at the field", proposals: 1)
                == "I propose updating-at the field")
    }

    /// "width" is not a function word, so "I fixed-width" stays a compound adjective.
    @Test func fable12cFirstPersonWidth_GUARD() {
        #expect(OwlProposalWording.guardClaims("I fixed-width the font.", proposals: 1)
                == "I fixed-width the font.")
    }

    /// "is now fixed-width" stays a compound: "width" is not a function word, so the passive pattern does not match.
    @Test func fable12cPassiveWidth_GUARD() {
        #expect(OwlProposalWording.guardClaims("The font is now fixed-width.", proposals: 1)
                == "The font is now fixed-width.")
    }

    /// A bare claim with a space after the verb is still reworded, and that space is consumed.
    @Test func fable12cPlainFixed_GUARD() {
        #expect(OwlProposalWording.guardClaims("Fixed the typo.", proposals: 1)
                == "Proposed fix: the typo.")
    }

    /// A first-person claim with a space after the verb is still reworded, and that space stays.
    @Test func fable12cPlainUpdated_GUARD() {
        #expect(OwlProposalWording.guardClaims("I updated the header.", proposals: 1)
                == "I propose updating the header.")
    }

    /// False negative: a hyphen before a content word is still treated as a compound, so it stays unreworded.
    @Test func fable12cContentWord_PIN() {
        #expect(OwlProposalWording.guardClaims("Updated-docs", proposals: 1)
                == "Updated-docs")
    }

    /// False negative: a hyphen before a digit is still a compound, because a digit is not a function word.
    @Test func fable12cDigit_PIN() {
        #expect(OwlProposalWording.guardClaims("Fixed-3 typos", proposals: 1)
                == "Fixed-3 typos")
    }

    /// False positive: "all" is a function word, so this compound is reworded and the hyphen stays.
    @Test func fable12cFunctionWordCompound_PIN() {
        #expect(OwlProposalWording.guardClaims("Replaced-all is a counter name.", proposals: 1)
                == "Proposed replacement: -all is a counter name.")
    }

    /// U+2010 is not one of the two compound hyphens, so \b matches and the dash stays after the new wording.
    @Test func fable12cHyphenU2010_PIN() {
        #expect(OwlProposalWording.guardClaims("Fixed\u{2010}width fonts.", proposals: 1)
                == "Proposed fix: \u{2010}width fonts.")
    }

    /// U+2013 is not one of the two compound hyphens, so \b matches and the en dash stays after the new wording.
    @Test func fable12cEnDashU2013_PIN() {
        #expect(OwlProposalWording.guardClaims("Fixed\u{2013}width fonts.", proposals: 1)
                == "Proposed fix: \u{2013}width fonts.")
    }

    /// U+2014 is not one of the two compound hyphens, so \b matches and the em dash stays after the new wording.
    @Test func fable12cEmDashU2014_PIN() {
        #expect(OwlProposalWording.guardClaims("Fixed\u{2014}width fonts.", proposals: 1)
                == "Proposed fix: \u{2014}width fonts.")
    }

    /// U+2212 is a math symbol, not a compound hyphen, so \b matches and the minus stays after the new wording.
    @Test func fable12cMinusU2212_PIN() {
        #expect(OwlProposalWording.guardClaims("Fixed\u{2212}width fonts.", proposals: 1)
                == "Proposed fix: \u{2212}width fonts.")
    }

    /// U+FF0D is not one of the two compound hyphens, so \b matches and the fullwidth hyphen stays.
    @Test func fable12cFullwidthUFF0D_PIN() {
        #expect(OwlProposalWording.guardClaims("Fixed\u{FF0D}width fonts.", proposals: 1)
                == "Proposed fix: \u{FF0D}width fonts.")
    }

    /// "as" is a function word: a hyphen before it is a claim, so "Fixed-as requested." is reworded like "Fixed-the typo".
    @Test func fable12cAsRequested_FIX() {
        #expect(OwlProposalWording.guardClaims("Fixed-as requested.", proposals: 1)
                == "Proposed fix: -as requested.")
    }

    /// "as" is a whole-word match: "ask" and "assets" after the hyphen stay compounds.
    @Test func fable12cAsPrefixWords_PIN() {
        #expect(OwlProposalWording.guardClaims("Fixed-ask later.", proposals: 1) == "Fixed-ask later.")
        #expect(OwlProposalWording.guardClaims("Fixed-assets list.", proposals: 1) == "Fixed-assets list.")
    }

    /// U+00AD is invisible and ICU's \b does not break at it (measured), so the verb is not matched and the line is untouched, as before the compound rule.
    @Test func fable12cSoftHyphenU00AD_PIN() {
        #expect(OwlProposalWording.guardClaims("Fixed\u{00AD}width fonts.", proposals: 1)
                == "Fixed\u{00AD}width fonts.")
    }

    /// "per" is a function word here: "Fixed-per your request." is a claim, as it was before the compound rule (r43 regression).
    @Test func fable12dPerRequest_FIX() {
        #expect(OwlProposalWording.guardClaims("Fixed-per your request.", proposals: 1)
                == "Proposed fix: -per your request.")
    }

    /// "by" after a passive claim: "has been fixed-by removing ..." is still reworded (r43 regression).
    @Test func fable12dPassiveBy_FIX() {
        #expect(OwlProposalWording.guardClaims("The typo has been fixed-by removing the extra comma.", proposals: 1)
                == "The typo would be fixed (once you press Apply)-by removing the extra comma.")
    }

    /// "with", "via" and "using" join a claim to its method: reworded.
    @Test func fable12dWithViaUsing_FIX() {
        #expect(OwlProposalWording.guardClaims("Fixed-with a guard.", proposals: 1) == "Proposed fix: -with a guard.")
        #expect(OwlProposalWording.guardClaims("Updated-via the helper.", proposals: 1) == "Proposed update: -via the helper.")
        #expect(OwlProposalWording.guardClaims("Corrected-using a regex.", proposals: 1) == "Proposed correction: -using a regex.")
    }

    /// "after" and "for" join a claim to its reason: reworded.
    @Test func fable12dAfterFor_FIX() {
        #expect(OwlProposalWording.guardClaims("Fixed-after review.", proposals: 1) == "Proposed fix: -after review.")
        #expect(OwlProposalWording.guardClaims("Changed-for clarity.", proposals: 1) == "Proposed change: -for clarity.")
    }

    /// First-person and passive shapes with a preposition after the hyphen are reworded too.
    @Test func fable12dFirstPersonPreposition_FIX() {
        #expect(OwlProposalWording.guardClaims("I fixed-per the config.", proposals: 1) == "I propose fixing-per the config.")
        #expect(OwlProposalWording.guardClaims("The bug is now fixed-via the patch.", proposals: 1)
                == "The bug would be fixed (once you press Apply)-via the patch.")
    }

    /// Capitalisation does not matter, and neither does U+2011 as the hyphen.
    @Test func fable12dPrepositionCase_FIX() {
        #expect(OwlProposalWording.guardClaims("FIXED-PER your request.", proposals: 1) == "Proposed fix: -PER your request.")
        #expect(OwlProposalWording.guardClaims("fixed-By your request.", proposals: 1) == "Proposed fix: -By your request.")
        #expect(OwlProposalWording.guardClaims("Changed\u{2011}per request.", proposals: 1) == "Proposed change: \u{2011}per request.")
    }

    /// "at", "in" and "on" are glue, as on main (6e9667f1 reworded every one of these): reworded.
    @Test func fable12dAtInOn_FIX() {
        #expect(OwlProposalWording.guardClaims("Updated-at is a column.", proposals: 1) == "Proposed update: -at is a column.")
        #expect(OwlProposalWording.guardClaims("Updated-on is a column.", proposals: 1) == "Proposed update: -on is a column.")
        #expect(OwlProposalWording.guardClaims("Fixed-in is a field.", proposals: 1) == "Proposed fix: -in is a field.")
        #expect(OwlProposalWording.guardClaims("I fixed-at the config.", proposals: 1) == "I propose fixing-at the config.")
        #expect(OwlProposalWording.guardClaims("The bug is now fixed-on the patch.", proposals: 1)
                == "The bug would be fixed (once you press Apply)-on the patch.")
    }

    /// The prepositions are whole-word matches: longer words after the hyphen stay compounds.
    @Test func fable12dPrepositionPrefixWords_PIN() {
        #expect(OwlProposalWording.guardClaims("Fixed-bypass list.", proposals: 1) == "Fixed-bypass list.")
        #expect(OwlProposalWording.guardClaims("Fixed-performance data.", proposals: 1) == "Fixed-performance data.")
        #expect(OwlProposalWording.guardClaims("Fixed-format text.", proposals: 1) == "Fixed-format text.")
        #expect(OwlProposalWording.guardClaims("Fixed-without help.", proposals: 1) == "Fixed-without help.")
        #expect(OwlProposalWording.guardClaims("Fixed-index list.", proposals: 1) == "Fixed-index list.")
        #expect(OwlProposalWording.guardClaims("Fixed-only list.", proposals: 1) == "Fixed-only list.")
        #expect(OwlProposalWording.guardClaims("Fixed-atlas list.", proposals: 1) == "Fixed-atlas list.")
    }
}
