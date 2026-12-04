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

    /// Code the model suggests is its own work, not a quote of the document (review95-02).
    @Test func aSuggestedCodeSpanIsNotAQuote() {
        for a in ["Use `let total = items.reduce(0, +)` to sum them.",
                  "Replace it with `if (count > limit) { return nil }` instead.",
                  "Call `items.filter { $0.isActive }.count` for that.",
                  "Try `try await fetchRows(limit: 20)` here.",
                  "Run `rm -rf build/ && swift build` first.",
                  "Wrap it as `Array<String>` or `[String: Int]`.",
                  "The line becomes `total += price * quantity;` in C."] {
            let r = OwlGrounding.check(a, source: Self.source, facts: false)
            #expect(!r.changed, "\(a)")
            #expect(!r.text.contains(OwlGrounding.notePrefix), "\(a)")
        }
    }

    /// Only code-like spans are exempt: a made-up quote of the document is still listed, in any quote mark.
    @Test func aFabricatedQuoteOfTheDocumentIsStillListed() {
        let backtick = OwlGrounding.check("The report says `Acme Corp closed the Oslo office`.", source: Self.source, facts: false)
        #expect(backtick.missing == ["Acme Corp closed the Oslo office"])
        let straight = OwlGrounding.check("The report says \"Acme Corp closed the Oslo office\".", source: Self.source, facts: false)
        #expect(straight.missing == ["Acme Corp closed the Oslo office"])
        let curly = OwlGrounding.check("The report says \u{201C}Acme Corp closed the Oslo office\u{201D}.", source: Self.source, facts: false)
        #expect(curly.missing == ["Acme Corp closed the Oslo office"])
        // A made-up code line in double quotes is a quote of the document, so it is checked.
        let code = OwlGrounding.check("The file has \"let total = items.reduce(0, +)\" on line 3.", source: Self.source, facts: false)
        #expect(code.missing == ["let total = items.reduce(0, +)"])
        // A code span the document really holds passes, and a made-up prose span in backticks is listed next to a suggestion.
        let both = OwlGrounding.check("Use `let total = items.reduce(0, +)`; the text has `Revenue was 99 million euros`.", source: Self.source, facts: false)
        #expect(both.missing == ["Revenue was 99 million euros"])
    }

    @Test func shortCodeSpansDoNotPairWithTheNextOne() {
        // `parseConfig` and `nil` close before the words between them can open a span.
        let a = "The `parseConfig` function returns `nil` when the text has no equals sign, because the `guard` fails."
        #expect(!OwlGrounding.check(a, source: Self.source, facts: false).changed)
    }

    @Test func summaryNumbersMustBeInTheSource() {
        let ok = OwlGrounding.check("Acme sold 4200 units in 2025 for 12.5 million euros.", source: Self.source, facts: true)
        #expect(!ok.changed, "\(ok.missing)")
        let bad = OwlGrounding.check("Acme sold 5,100 units in 2025, and 4,2001 more.", source: Self.source, facts: true)
        #expect(bad.missing == ["5,100", "4,2001"])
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

    // Summaries that paraphrase must not earn a note (HK-47's condition): every answer here is right.
    static let report = OwlGrounding.Source(["""
        # Case report
        Dr. Smith reported 1,187 cases in Norway during March.
        St. Olaf Hospital treated 62 patients; the Smith team also met Anne-Marie Dupont.
        Revenue was 1 187 euros.
        """, "Summarize this document."])
    static let faithful = [
        "Dr. Smith reported 1,187 cases in Norway.",
        "About 1,200 cases were reported by Smith in Norway.",
        "Roughly 1,200 cases, around 1.2 thousand, were reported; nearly 40% were treated at St. Olaf Hospital.",
        "The Norwegian report by Professor Smith lists 62 patients.",
        "Smith's team and the Smiths' report: St. Olaf Hospital's 62 patients met Anne-Marie Dupont.",
        "## Key Findings\n**Main Themes**: cases in Norway.\n- Over 1,000 cases\n- 62 patients",
        "Revenue was 1,187 euros, as the report says.",
        "Mr. Smith, Ms. Dupont and the doctor met in March, in Norway.",
    ]

    @Test func paraphrasedSummariesGetNoNote() {
        for a in Self.faithful {
            let r = OwlGrounding.check(a, source: Self.report, facts: true)
            #expect(!r.changed, "\(a) -> \(r.missing)")
        }
    }

    @Test func aMadeUpFigureOrNameInTheSameSummariesIsStillFlagged() {
        #expect(OwlGrounding.check("Dr. Smith reported 1,417 cases in Norway.", source: Self.report, facts: true).missing == ["1,417"])
        #expect(OwlGrounding.check("Dr. Smith met Hannah Brandt in Norway.", source: Self.report, facts: true).missing == ["Hannah", "Brandt"])
    }
}
