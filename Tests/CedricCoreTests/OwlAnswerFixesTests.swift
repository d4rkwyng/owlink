import Foundation
import Testing
@testable import CedricCore

/// Cedric answers (iPad, 2026-12-01): verifier text never shown, and
/// specific citations only.
@Suite struct OwlAnswerFixesTests {
    static let visibleNote = "not among"

    // MARK: Bug 1: verifier text stays out of the answer

    @Test func theUnreadMarkerIsNeverInTheShownText() {
        let r = OwlCitations.filter("See line 31 for the setup.", allowed: IndexSet(integersIn: 1...18))
        // Kept inside, for the checks: no evidence for line 31.
        #expect(r.text.contains(OwlCitations.flag) && r.flagged == [31...31])
        #expect(!OwlCitations.evidence(in: r.text).contains(31))
        let shown = OwlCitations.displayText(r.text)
        #expect(shown == "See line 31 for the setup.")
        #expect(!shown.contains(Self.visibleNote) && !shown.contains("lines read"))
        #expect(OwlCitations.hidingFlags(r.text) == shown)
        // Limiting keeps the marker on the answer that is stored.
        #expect(OwlCitations.limit(r.text, whole: []) == r.text)
    }

    @Test func aRangeThatRunsPastTheLinesReadShowsNoNote() {
        let r = OwlCitations.filter("The setup (lines 1–174) is long.", allowed: IndexSet(integersIn: 1...18))
        #expect(r.text.contains(Self.visibleNote))
        #expect(OwlCitations.displayText(r.text) == "The setup (lines 1–174) is long.")
    }

    // MARK: Bug 2: specific citations only

    @Test func aWholeChunkRangeInBracketsIsDropped() {
        let out = OwlCitations.limit("This is the setup (lines 1–174). Line 40 sets the port.", whole: [1...174])
        #expect(out == "This is the setup. Line 40 sets the port.")
    }

    @Test func aWholeChunkRangeInASentenceBecomesTheDocument() {
        #expect(OwlCitations.limit("It is all described in lines 1–174.", whole: [1...174]) == "It is all described in the document.")
        #expect(OwlCitations.limit("It is all here, see lines 1–174.", whole: [1...174]) == "It is all here.")
    }

    @Test func aWholeChunkRangeInAListIsLeftOutOfIt() {
        let out = OwlCitations.limit("It starts at lines 5, 1–174 and 9.", whole: [1...174])
        #expect(out == "It starts at lines 5 and 9.")
    }

    @Test func atMostThreeCitationsRemain() {
        let text = "Opens (line 1). Sets up (line 2). Loops (line 3). Ends (line 4). Closes (lines 5 and 6)."
        let out = OwlCitations.limit(text, whole: [])
        #expect(out == "Opens (line 1). Sets up (line 2). Loops (line 3). Ends. Closes.")
        #expect(OwlCitations.find(out).count == 3)
    }

    @Test func limitingKeepsTheMarkerOfTheCitationsItKeeps() {
        let flag = OwlCitations.flag
        #expect(OwlCitations.limit("See line 31\(flag) for setup (lines 1–174\(flag)).", whole: [1...174])
                == "See line 31\(flag) for setup.")
        #expect(OwlCitations.limit("At lines 5\(flag) and 1–174.", whole: [1...174]) == "At lines 5\(flag) and 1–174.")
        #expect(OwlCitations.limit("At lines 5, 1–174 and 9\(flag).", whole: [1...174]) == "At lines 5 and 9\(flag).")
    }

    @Test func aWholeChunkRangeThatStartsASentenceIsLeftAsWritten() {
        let text = "Lines 1–174 are the setup."
        #expect(OwlCitations.limit(text, whole: [1...174]) == text)
    }

    @Test func aSpotInTheMiddleOfASentenceIsNeverWordedAway() {
        let text = "Line 1 opens. Line 2 sets up. Line 3 loops. Line 4 ends."
        #expect(OwlCitations.limit(text, whole: []) == text)
    }

    /// FIX (astra-167): a quotation was reworded ("described in the document"), and then listed as not found.
    @Test func wordsTheAnswerQuotesAreNeverReworded() {
        let whole = [1...174]
        for text in ["The note says \"it is all described in lines 1–174\" near the end.",
                     "The note says “the setup (lines 1–174) is long” near the end.",
                     "Use this:\n```\n# it is all described in lines 1–174\n```\nThat is it.",
                     "It cites \"a (line 1), b (line 2), c (line 3), d (line 4)\" in one row."] {
            #expect(OwlCitations.limit(text, whole: whole) == text)
        }
        // Its own citations around a quotation still are, and one only put in marks is no quotation.
        #expect(OwlCitations.limit("It says \"see lines 1–174 for it\" (lines 1–174).", whole: whole) == "It says \"see lines 1–174 for it\".")
        #expect(OwlCitations.limit("It is all described in `lines 1–174`.", whole: whole) == "It is all described in `the document`.")
    }

    @Test func aSingleLineThatIsTheWholeChunkStays() {
        #expect(OwlCitations.limit("Line 7 is the only one.", whole: [7...7]) == "Line 7 is the only one.")
    }

    @Test func listedFindingsAndQuotedRowsAreNeverLimited() {
        let findings = "- 31: a\n- 32: b\n- 33: c\n- 34: d\n- 35: e"
        #expect(OwlCitations.limit(findings, whole: [1...100]) == findings)
    }

    @Test func limitingIsLinearInTheAnswer() {
        let text = (1...20_000).map { "Line \($0) says x." }.joined(separator: " ")
        let start = Date()
        _ = OwlCitations.limit(text, whole: [1...20_000])
        #expect(Date().timeIntervalSince(start) < 5)
    }
}

/// Text that goes into the user's file (an edit proposal's replacement) never holds the unread-line marker.
@Suite struct OwlProposalMarkerTests {
    static func snap() -> OwlDocumentSnapshot {
        OwlDocumentSnapshot(text: "alpha\nbeta\ngamma\n", generation: 1, fileName: "a.txt", language: "plain")
    }

    @Test func aReplacementThatEchoesTheMarkerIsInsertedWithoutIt() throws {
        let s = Self.snap()
        let p = try #require(OwlEditProposal.lines(2, 2, with: "beta changed\(OwlCitations.flag)", in: s))
        #expect(!p.replacement.contains(OwlCitations.flag) && !p.replacement.contains("not among"))
        let after = (s.text as NSString).replacingCharacters(in: p.range, with: p.replacement)
        #expect(!after.contains("not among") && after.contains("beta changed"))
    }

    @Test func aFindReplaceEditAlsoLosesTheEchoedMarker() throws {
        let s = Self.snap()
        let p = try OwlEditProposal.anchored(find: "gamma", replace: "delta\(OwlCitations.flag)", in: s).get()
        #expect(p.replacement == "delta")
    }

    @Test func aMarkerTheDocumentAlreadyHadIsLeftAlone() throws {
        let text = "note\(OwlCitations.flag) here\n"
        let s = OwlDocumentSnapshot(text: text, generation: 1, fileName: "a.txt", language: "plain")
        let p = try #require(OwlEditProposal.lines(1, 1, with: "note\(OwlCitations.flag) there", in: s))
        #expect(p.replacement.contains(OwlCitations.flag))
    }
}
