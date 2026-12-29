import Foundation
import Testing
@testable import CedricCore

/// The citation filter removes only real citations. "- 1981: the year it
/// shipped" and "- 443: HTTPS" are ordinary bullets: a listed finding
/// ("- 31: setup") names a line of the document, so a number past the
/// document's last line cannot be one.
@Suite struct OwlCitationBulletTests {
    /// "It is called in:" and no more: every item cited a line the model had not been shown, and all were dropped.
    @Test func aListIsNotLeftWithOnlyItsFirstWords() {
        let text = "`retry` is called in:\n\n- `run` (line 728)\n- `absence` (line 1008)"
        let f = OwlCitations.filter(text, allowed: IndexSet(1...60), keepsLists: true)
        #expect(OwlCitations.displayText(f.text) == text)
        #expect(f.flagged == [728...728, 1008...1008] && f.dropped.isEmpty)
        // One item about lines it saw is enough of an answer; and a part of a long review drops them all, as before.
        #expect(OwlCitations.filter(text + "\n- `go` (line 12)", allowed: IndexSet(1...60), keepsLists: true).text == "`retry` is called in:\n\n- `go` (line 12)")
        #expect(OwlCitations.filter(text, allowed: IndexSet(1...60)).dropped.count == 2)
    }

    /// A 282-line document of which the model was shown lines 1-18.
    let allowed = IndexSet(integersIn: 1...18)
    let total = 282

    func filtered(_ text: String) -> OwlCitations.Filtered {
        OwlCitations.filter(text, allowed: allowed, documentLines: total)
    }

    @Test func ordinaryBulletsWithNumbersPassThrough() {
        let answers = [
            "- 1981: the year it shipped\n- 443: HTTPS\n- 8080: the dev server",
            "Ports it uses:\n- 443: HTTPS\n- 1883: MQTT\n- 2049: NFS\n\nThat is all.",
            "Timeline:\n* 1999: first release\n* 2004: rewrite\n• 2026: this one",
            "- 1000-2000: the range of ids\n- 300: items per page",
        ]
        for a in answers {
            let r = filtered(a)
            #expect(r.text == a, "changed: \(a)")
            #expect(!r.changed)
        }
    }

    @Test func answersWithoutCitationsAreUntouched() {
        let answers = [
            "It meets at 12:30 and costs 3 items.\n\n#2 is the best.",
            "L2 regularization and an L1 cache.",
            "Version 2.0 shipped in 1981.",
        ]
        for a in answers { #expect(filtered(a).text == a) }
    }

    /// Real citations are still removed or flagged, next to the ordinary bullets.
    @Test func realCitationsAreStillFilteredBesideOrdinaryBullets() {
        let r = filtered("- 31: setup is wrong\n- 443: HTTPS\n- 5: given line")
        #expect(r.text == "- 443: HTTPS\n- 5: given line")
        #expect(r.dropped == [31...31])
        let prose = filtered("See line 31 for the setup.")
        #expect(prose.text == "See line 31\(OwlCitations.flag) for the setup.")
    }

    /// What cannot be told apart: a number that is also a line of the document
    /// is read as a listed finding for that line (here line 80 was not shown).
    @Test func aNumberThatIsALineOfTheDocumentStaysACitation() {
        #expect(filtered("- 80: HTTP is redirected").changed)
    }

    /// A number past the last line is not a listed finding, in any form.
    @Test func listedFindingMustBeALineOfTheDocument() {
        #expect(OwlCitations.find("- 283: x", documentLines: 282).isEmpty)
        #expect(OwlCitations.find("- 282: x", documentLines: 282).count == 1)
        #expect(OwlCitations.find("- 12-400: x", documentLines: 282).isEmpty)
        #expect(OwlCitations.find("- 31: x").count == 1, "length unknown: as before")
        // Quoted lines and "line N" are unaffected.
        #expect(OwlCitations.find("line 900", documentLines: 282).count == 1)
    }

    /// The same text through the stream, in small pieces, comes out as written.
    @Test func streamPassesOrdinaryBulletsThrough() {
        let text = "Ports it uses:\n- 443: HTTPS\n- 1981: the year it shipped\n- 8080: the dev server\n"
        for size in [1, 2, 3, 7, 1000] {
            var stream = OwlCitations.Stream()
            var out = ""
            var rest = Substring(text)
            while !rest.isEmpty {
                let piece = rest.prefix(size)
                rest = rest.dropFirst(size)
                out += stream.feed(String(piece), allowed: allowed, documentLines: total)
            }
            out += stream.finish(allowed: allowed, documentLines: total)
            #expect(out == text, "piece size \(size)")
        }
    }
}
