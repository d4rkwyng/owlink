import Foundation
import Testing
@testable import CedricCore

/// astra-653: an answer that says the document holds a quote that isn't in it starts with the note, so a wrong answer
/// doesn't read as a sure one. The answers are from recorded runs with the built-in model.
@Suite struct OwlGroundingClaimTests {
    static let sql = OwlGrounding.Source(["SELECT id FROM jobs\nWHERE queue = 'mail'\n  AND sent_at = NULL;\nUPDATE jobs SET retry_at = NULL;\n"])
    static let letter = OwlGrounding.Source(["""
        The customer wrote: "The visit was very long, and at the end of the day we were tired."
        The bus home was the 47, and we were back by 15:40.
        The works ceased in the November of 1984.
        { "enabled": true, "name": "Orion" }
        let watch = StreamWatch(firstByte: timeout, idle: 30)
        """])

    static func check(_ a: String, _ s: OwlGrounding.Source, code: Bool = false) -> OwlGrounding.Checked {
        OwlGrounding.check(a, source: s, facts: false, codeDocument: code, claimsFirst: true)
    }

    @Test func aClaimedQuoteThatIsNotThereLeadsTheAnswer() {
        for a in ["The query selects rows where `queue = 'mail'` and `sent_at IS NULL`, but updates all rows.",
                  "The query on line 4 selects rows where `queue = 'mail'` AND `sent_at IS NULL`.",
                  "Line 3: \"sent_at IS NULL\" is right.",
                  "It says \"sent_at IS NULL\" there."] {
            let r = Self.check(a, Self.sql, code: true)
            #expect(r.missing == ["sent_at IS NULL"], "\(a)")
            #expect(r.text == "\(OwlGrounding.claimPrefix) \"sent_at IS NULL\".\n\n\(a)", "\(r.text)")
            // Checked once, and only where the caller asked for it.
            #expect(!Self.check(r.text, Self.sql, code: true).changed)
            let part = OwlGrounding.check(a, source: Self.sql, facts: false, codeDocument: true)
            #expect(part.text == "\(a)\n\n(\(OwlGrounding.notePrefix) \"sent_at IS NULL\".)")
        }
    }

    /// What the text could become is the model's own words: the note stays after the answer.
    @Test func adviceKeepsItsNoteAfterTheAnswer() {
        for a in ["Line 3 should use \"in November 1984\" without \"of\".",
                  "The sentence on line 3 is unclear; try \"The mill closed that winter\".",
                  "The letter would be clearer as \"The March rent is still outstanding\".",
                  "Here is a draft: \"The March rent is still outstanding\".",
                  "It doesn't say \"The March rent is still outstanding\"."] {
            let r = Self.check(a, Self.letter)
            #expect(r.text.hasPrefix(a), "\(r.text)")
        }
    }

    /// Quotes the document does hold, but for a capital, quote marks or words left out: no note at all.
    @Test func aQuoteThatDiffersOnlyInFormIsFound() {
        for a in ["Line 2: \"the bus home was the 47\" is unclear.",
                  "It mentions \"the visit was very long\" but not why.",
                  "All others are enabled with `enabled: true`.",
                  "It is called in `StreamWatch(firstByte: timeout, ...)`.",
                  "It is called in `StreamWatch(firstByte: timeout, …)`."] {
            #expect(!Self.check(a, Self.letter, code: true).changed, "\(Self.check(a, Self.letter, code: true).text)")
        }
        // Still not found: other words, or a made-up part around the dots.
        #expect(Self.check("It says \"the bus home was the 48\".", Self.letter).missing == ["the bus home was the 48"])
        #expect(Self.check("It says \"the bus home was the 47 ... we slept until noon\".", Self.letter).missing.count == 1)
        #expect(Self.check("It says `disabled: true`.", Self.letter).missing == ["disabled: true"])
    }

    /// Parts around the dots come in the document's order, and a part doesn't start inside a word or number.
    @Test func partsOfAQuoteKeepTheirOrder() {
        let release = OwlGrounding.Source(["version 1.2.3 is the current release\n"])
        #expect(Self.check("It says \"version 1...3 is the current release\".", release).missing.count == 1)
        #expect(Self.check("It says \"version … is the current release\".", release).missing.isEmpty)
        #expect(Self.check("It says \"we were back by 15:40 … the bus home was the 47\".", Self.letter).missing.count == 1)
        #expect(Self.check("It says \"the bus home was the 47 … back by 15:40\".", Self.letter).missing.isEmpty)
    }

    @Test func anOpeningWordOrAQuoteFirstIsStillAClaim() {
        for a in ["No, the letter says \"we were back by 16:40\" at the end.",
                  "For example, the file says \"we were back by 16:40\" there.",
                  "According to line 2, \"we were back by 16:40\" is the time.",
                  "\"we were back by 16:40\" is what line 2 says.",
                  "- \"we were back by 16:40\" appears on line 2."] {
            #expect(Self.check(a, Self.letter).text.hasPrefix(OwlGrounding.claimPrefix), "\(a)")
        }
        for a in ["Note: \"The March rent is still outstanding\" is clearer.",
                  "Include \"The March rent is still outstanding\" in the reply.",
                  "Here is a draft that has \"The March rent is still outstanding\" as the opening.",
                  "\"The March rent is still outstanding\" is clearer than what line 2 says."] {
            #expect(Self.check(a, Self.letter).text.hasPrefix(a), "\(a)")
        }
    }

    @Test func aSummarysNumbersStayAfterTheAnswer() {
        let r = OwlGrounding.check("It says \"the bus was very late\", and lists 62 patients.", source: Self.letter, facts: true, claimsFirst: true)
        #expect(r.text.hasPrefix("\(OwlGrounding.claimPrefix) \"the bus was very late\"."))
        #expect(r.text.hasSuffix("(\(OwlGrounding.notePrefix) 62.)"), "\(r.text)")
    }
}
