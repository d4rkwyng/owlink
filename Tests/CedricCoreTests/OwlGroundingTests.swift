import Foundation
import Testing
@testable import CedricCore

/// C026 / C037: quoted spans, numbers and names in an answer must be in the text given.
@Suite struct OwlGroundingTests {
    static let doc = """
    # Annual report

    Acme Corp sold 4,200 units in Oslo during 2025.
    Revenue was 12.5 million euros.
    The board said "we will expand next spring" in March.
      Spacing   is   odd here.
    """
    static var source: OwlGrounding.Source { OwlGrounding.Source([doc, "Summarize it"]) }

    @Test func aQuoteInTheDocumentPasses() {
        let a = "The board said \"we will expand next spring\" and `Acme Corp sold 4,200 units`."
        #expect(!OwlGrounding.check(a, source: Self.source, facts: false).changed)
        // Whitespace differs only.
        #expect(!OwlGrounding.check("It says `Spacing is odd here`.", source: Self.source, facts: false).changed)
        // A curly quote for a straight one, and a quoted numbered row.
        #expect(!OwlGrounding.check("The board said “we will expand next spring”.", source: Self.source, facts: false).changed)
        #expect(!OwlGrounding.check("Line 4: `4| Revenue was 12.5 million euros.`", source: Self.source, facts: false).changed)
    }

    @Test func aQuoteNotInTheDocumentIsListed() {
        let a = "The board said \"we will close the Oslo office\" last week."
        let r = OwlGrounding.check(a, source: Self.source, facts: false)
        #expect(r.missing == ["we will close the Oslo office"])
        #expect(r.text.hasPrefix(a))
        #expect(r.text.hasSuffix("(\(OwlGrounding.notePrefix) \"we will close the Oslo office\".)"))
        // Checked once: an answer already carrying the note is left as it is.
        #expect(!OwlGrounding.check(r.text, source: Self.source, facts: false).changed)
    }

    @Test func shortSpansCodeBlocksAndTheQuestionAreNotClaims() {
        #expect(!OwlGrounding.check("Use `swift build` here.", source: Self.source, facts: false).changed)
        #expect(!OwlGrounding.check("```\nlet answer = \"something that is not in it\"\n```", source: Self.source, facts: false).changed)
        let q = OwlGrounding.Source([Self.doc, "Does it say \"the quick brown fox\"?"])
        #expect(!OwlGrounding.check("No, it never says \"the quick brown fox\".", source: q, facts: false).changed)
    }

    @Test func shortCodeSpansDoNotPairWithTheNextOne() {
        // `parseConfig` and `nil` close before the words between them can open a span.
        let a = "The `parseConfig` function returns `nil` when the text has no equals sign, because the `guard` fails."
        #expect(!OwlGrounding.check(a, source: Self.source, facts: false).changed)
    }

    @Test func summaryNumbersMustBeInTheSource() {
        let ok = OwlGrounding.check("Acme sold 4200 units in 2025 for 12.5 million euros.", source: Self.source, facts: true)
        #expect(!ok.changed, "\(ok.missing)")
        let bad = OwlGrounding.check("Acme sold 5,100 units in 2025, and 4,2000 more.", source: Self.source, facts: true)
        #expect(bad.missing == ["5,100", "4,2000"])
        // Not for a typed question: numbers there may be computed.
        #expect(!OwlGrounding.check("Acme sold 5,100 units.", source: Self.source, facts: false).changed)
        // Single digits, list markers and cited lines are not facts.
        #expect(!OwlGrounding.check("1. Sales rose (line 3).\n2. Revenue grew in 3 places, see lines 3-4.", source: Self.source, facts: true).changed)
        // A number inside another is not a match: 42 is not in 4,200 or 2025.
        #expect(OwlGrounding.check("They sold 42 units.", source: Self.source, facts: true).missing == ["42"])
    }

    @Test func summaryNamesMustBeInTheSource() {
        let ok = OwlGrounding.check("The report says Acme Corp sold units in Oslo. Overall, the board spoke in March.", source: Self.source, facts: true)
        #expect(!ok.changed, "\(ok.missing)")
        let bad = OwlGrounding.check("The report says Globex sold units in Oslo and Bergen.", source: Self.source, facts: true)
        #expect(bad.missing == ["Globex", "Bergen"])
        // A name that starts a sentence is not judged; the file name and language are free.
        #expect(!OwlGrounding.check("Globex is not named here. See report.md in Markdown.", source: Self.source, facts: true, ignoring: ["report.md"]).changed)
        // Case differs only.
        #expect(!OwlGrounding.check("It names ACME in Oslo.", source: Self.source, facts: true).changed)
    }

    @Test func theNoteListsAtMostFive() {
        let a = "It names Aaa, Bbb, Ccc, Ddd, Eee and Fff."
        let r = OwlGrounding.check(a, source: Self.source, facts: true)
        #expect(r.missing.count == 6)
        #expect(r.text.hasSuffix(", ….)"))
    }
}
