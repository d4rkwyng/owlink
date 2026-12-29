import Foundation
import Testing
@testable import CedricCore

/// C026 / C037: quoted spans, numbers and names in an answer must be in the text given.
@Suite struct OwlGroundingTests {
    /// "change line 3 to `…`" is a change to make, although it names a line: not "Not found in the document".
    @Test func codeToChangeALineToIsASuggestion() {
        let source = OwlGrounding.Source(["import re\n\nDAILY = re.compile(r\"daily-\\d{4}.csv\")\n"])
        func check(_ a: String) -> OwlGrounding.Checked { OwlGrounding.check(a, source: source, facts: false, codeDocument: true) }
        let change = check("Escape the dot: change line 3 to `r\"daily-\\d{4}\\.csv\"`.")
        #expect(change.missing.isEmpty)
        #expect(change.suggested == ["r\"daily-\\d{4}\\.csv\""])
        // A claim about the line is still checked.
        let claim = check("Line 3 has `r\"daily-\\d{4}\\.csv\"`.")
        #expect(claim.missing == ["r\"daily-\\d{4}\\.csv\""] && claim.suggested.isEmpty)
    }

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

    /// cedric-use-03: the comma or full stop of the sentence sits inside the quote marks; it is not part of the quote.
    @Test func aQuoteCarryingTheSentencesPunctuationPasses() {
        let manual = OwlGrounding.Source(["## Licensing terms\n\nSee the license.\n", "Which section is about licensing?"])
        for a in ["Section 1503 contains \"Licensing terms,\" so it is line 1503.",
                  "The heading is \"Licensing terms.\"",
                  "It is `Licensing terms;` on line 1503.",
                  "It says “Licensing terms,” there.",
                  "It says \"Licensing terms\" there."] {
            let r = OwlGrounding.check(a, source: manual, facts: false)
            #expect(!r.changed, "\(a)")
            #expect(!r.text.contains(OwlGrounding.notePrefix), "\(a)")
        }
        // A quote that is not there is still listed.
        let r = OwlGrounding.check("It says \"Pricing and refunds,\" there.", source: manual, facts: false)
        #expect(r.missing == ["Pricing and refunds,"])
        // Punctuation the document really has inside the quote still matches as written.
        let withComma = OwlGrounding.Source(["Dear Ms. Lane, thank you for writing.\n"])
        #expect(!OwlGrounding.check("It opens \"Dear Ms. Lane,\" and goes on.", source: withComma, facts: false).changed)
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

    /// What the text should become isn't in it, and says so.
    @Test func aCorrectionIsNotAQuoteOfTheDocument() {
        let source = OwlGrounding.Source(["The council's budget were cut in May."])
        for a in [#"Line 1: "council's budget were cut" should be "council's budget was cut"."#,
                  #"Change "council's budget were cut" to "council's budget was cut"."#,
                  #""council's budget were cut" → "council's budget was cut""#] {
            #expect(OwlGrounding.check(a, source: source, facts: false).missing.isEmpty, "\(a)")
        }
        #expect(!OwlGrounding.check(#"It refers to "the mayor's new office"."#, source: source, facts: false).missing.isEmpty)
        #expect(!OwlGrounding.check(#""council's budget has been cut" should be "council's budget was cut"."#, source: source, facts: false).missing.isEmpty)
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

    // Code documents: a code-like backtick span is checked against the document (review95-02, refinement).
    static let codeDoc = """
    import Foundation

    let timeout = 30
    let items = loadItems()
    let total = items.reduce(0, +)
    """
    static var codeSource: OwlGrounding.Source { OwlGrounding.Source([codeDoc, "How does it work?"]) }
    static let suggestedLabel = OwlGrounding.suggestedPrefix

    /// (a) A prose document: a code suggestion is not flagged at all, in either mode of the check.
    @Test func proseDocumentSuggestionIsNotFlagged() {
        let a = "Try `max_retries = 3` for that."
        let r = OwlGrounding.check(a, source: Self.source, facts: false, codeDocument: false)
        #expect(!r.changed && r.text == a)
    }

    /// (b) A code document, the sentence cites a line and the span is not there: Not found.
    @Test func citedCodeNotInTheDocumentIsNotFound() {
        let r = OwlGrounding.check("Line 40 does `max_retries = 3` before it returns.", source: Self.codeSource, facts: false, codeDocument: true)
        #expect(r.missing == ["max_retries = 3"])
        #expect(r.suggested.isEmpty)
        #expect(r.text.hasSuffix("(\(OwlGrounding.notePrefix) \"max_retries = 3\".)"))
        let range = OwlGrounding.check("Lines 3–5 set `max_retries = 3` first.", source: Self.codeSource, facts: false, codeDocument: true)
        #expect(range.missing == ["max_retries = 3"])
    }

    /// (c) No citation and no claim about the document: a softer label.
    @Test func unattributedCodeNotInTheDocumentIsSuggested() {
        let r = OwlGrounding.check("You could add `max_retries = 3` near the top.", source: Self.codeSource, facts: false, codeDocument: true)
        #expect(r.missing.isEmpty)
        #expect(r.suggested == ["max_retries = 3"])
        #expect(r.text.hasSuffix("(\(Self.suggestedLabel) \"max_retries = 3\".)"), "\(r.text)")
        #expect(!r.text.contains(OwlGrounding.notePrefix))
        // An attribution in ANOTHER sentence does not carry over.
        let other = OwlGrounding.check("The code says hello. Add `max_retries = 3` near the top.", source: Self.codeSource, facts: false, codeDocument: true)
        #expect(other.suggested == ["max_retries = 3"] && other.missing.isEmpty)
        // Checked once: the note is not added twice.
        #expect(!OwlGrounding.check(r.text, source: Self.codeSource, facts: false, codeDocument: true).changed)
    }

    /// (d) A span the document really holds (exactly, or up to whitespace) gets no flag, cited or not.
    @Test func matchingCodeGetsNoFlag() {
        for a in ["Line 5 does `let total = items.reduce(0, +)` already.", "It has `let total = items.reduce(0,   +)`.",
                  "The code says `let items = loadItems()` first."] {
            let r = OwlGrounding.check(a, source: Self.codeSource, facts: false, codeDocument: true)
            #expect(!r.changed && r.text == a, "\(a)")
        }
    }

    /// (e) "is defined as", "the code says" and the like attribute the span to the document.
    @Test func definedAsAndTheCodeSaysAttributeToTheDocument() {
        for a in ["The timeout is defined as `let timeout = 60` in this file.", "The code says `let timeout = 60` there.",
                  "The document says `let timeout = 60`.", "The code sets `let timeout = 60` early."] {
            let r = OwlGrounding.check(a, source: Self.codeSource, facts: false, codeDocument: true)
            #expect(r.missing == ["let timeout = 60"], "\(a)")
            #expect(r.suggested.isEmpty, "\(a)")
        }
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
