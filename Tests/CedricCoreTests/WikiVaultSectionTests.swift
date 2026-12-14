import Foundation
import Testing
@testable import CedricCore

/// `WikiVault.section(of:fragment:)` returns the lines of one heading.
/// A setext heading is a single text line directly over a line of `=`
/// (level 1) or `-` (level 2). These tests pin that, and the ATX, block,
/// frontmatter, and rule cases that must stay as they are.
@Suite struct WikiVaultSectionTests {
    /// "Public" over dashes, up to but not including the next setext heading.
    @Test func setextSectionOfPublicStopsBeforeTheNextSetextHeading() {
        let text = "Intro\n\nPublic\n------\nbody\n\nOther\n=====\nelse\n"
        let got = WikiVault.section(of: text, fragment: "Public")
        #expect(got == "Public\n------\nbody\n")
        #expect(got.components(separatedBy: "\n") == ["Public", "------", "body", ""])
        #expect(!got.contains("else"))
        #expect(!got.contains("Intro"))
        // Same level (dashes under a level-2 heading) ends the section too.
        let same = "Intro\n\nPublic\n------\nbody\n\nOther\n------\nelse\n"
        #expect(WikiVault.section(of: same, fragment: "Public") == "Public\n------\nbody\n")
        // The fragment matches the heading text without regard to case, as ATX does.
        #expect(WikiVault.section(of: text, fragment: "public") == "Public\n------\nbody\n")
    }

    /// A `###` under a setext level-2 heading stays in the section. The next
    /// heading of the same level ends it.
    @Test func setextSectionKeepsADeeperAtxHeading() {
        let text = "Intro\n\nPublic\n------\nbody\n\n### Deep\nstays\n\n## Next\nout\n"
        let got = WikiVault.section(of: text, fragment: "Public")
        #expect(got == "Public\n------\nbody\n\n### Deep\nstays\n")
        #expect(got.contains("### Deep") && got.contains("stays"))
        #expect(!got.contains("out"))
        #expect(!got.contains("Intro"))
    }

    /// A setext level-1 heading keeps a deeper setext level 2 and a `###`.
    @Test func setextLevelOneKeepsDeeperHeadings() {
        let text = "Intro\n\nTop\n=====\nkeep\n\nSub\n-----\nalso\n\n### Deep\nstill\n\nNext\n=====\nout\n"
        let got = WikiVault.section(of: text, fragment: "Top")
        #expect(got == "Top\n=====\nkeep\n\nSub\n-----\nalso\n\n### Deep\nstill\n")
        #expect(got.contains("also") && got.contains("still"))
        #expect(!got.contains("out"))
        #expect(!got.contains("Intro"))
    }

    /// An ATX section ends at a following setext heading of the same or higher level.
    @Test func setextAtxSectionStopsAtAFollowingSetextHeading() {
        let same = "## Public\nbody\n\nOther\n-----\nelse\n"
        #expect(WikiVault.section(of: same, fragment: "Public") == "## Public\nbody\n")
        let higher = "## Public\nbody\n\nOther\n=====\nelse\n"
        #expect(WikiVault.section(of: higher, fragment: "Public") == "## Public\nbody\n")
        let h1 = "# Public\nbody\n\nOther\n=====\nelse\n"
        #expect(WikiVault.section(of: h1, fragment: "Public") == "# Public\nbody\n")
    }

    /// One underline character is enough, and trailing spaces on the underline stay.
    @Test func setextUnderlineOfOneCharacterOrTrailingSpacesStillCounts() {
        let one = "Intro\n\nPublic\n-\nbody\n\nOther\n=\nelse\n"
        #expect(WikiVault.section(of: one, fragment: "Public") == "Public\n-\nbody\n")
        let spaced = "Intro\n\nPublic\n---   \nbody\n\nOther\n===  \nelse\n"
        #expect(WikiVault.section(of: spaced, fragment: "Public") == "Public\n---   \nbody\n")
        let padded = "Intro\n\n  Public  \n------\nbody\n\nOther\n=====\nelse\n"
        #expect(WikiVault.section(of: padded, fragment: "Public") == "  Public  \n------\nbody\n")
    }

    /// CRLF is normalized before the heading scan, including a setext heading.
    @Test func setextSectionMatchesWhenTheNoteUsesCrlf() {
        let text = "Intro\r\n\r\nPublic\r\n------\r\nbody\r\n\r\nOther\r\n=====\r\nelse\r\n"
        let got = WikiVault.section(of: text, fragment: "Public")
        #expect(got == "Public\n------\nbody\n")
        #expect(!got.contains("else"))
        #expect(!got.contains("Intro"))
    }

    /// ATX boundaries, case folding, closing hashes, and indent are unchanged.
    @Test func setextAtxSectionsAreUnchanged() {
        let marked = "intro\n\n## Part\u{E002}\nsection text\n\n## Other\nelse\n"
        #expect(WikiVault.section(of: marked, fragment: "Part\u{E002}") == "## Part\u{E002}\nsection text\n")
        let nested = "## Part\nsection\n\n### Sub\ndeep\n\n## Other\nelse\n"
        #expect(WikiVault.section(of: nested, fragment: "Part") == "## Part\nsection\n\n### Sub\ndeep\n")
        let folded = "## Public\nbody\n\n## Other\nelse\n"
        #expect(WikiVault.section(of: folded, fragment: "public") == "## Public\nbody\n")
        let indented = "    ## Part\nsection text\n\n## Other\nelse\n"
        #expect(WikiVault.section(of: indented, fragment: "Part") == "    ## Part\nsection text\n")
        let h1 = "# Part\nsection\n\n## Sub\ndeep\n\n# Other\nelse\n"
        #expect(WikiVault.section(of: h1, fragment: "Part") == "# Part\nsection\n\n## Sub\ndeep\n")
        // Closing hashes stay part of the title.
        let closed = "## Part ##\nbody\n\n## Other\nelse\n"
        #expect(WikiVault.section(of: closed, fragment: "Part ##") == "## Part ##\nbody\n")
        let crlf = "## Public\r\nbody\r\n\r\n## Other\r\nelse\r\n"
        #expect(WikiVault.section(of: crlf, fragment: "Public") == "## Public\nbody\n")
    }

    /// A deeper setext heading stays inside an ATX section; the next ATX of
    /// the same level still ends it.
    @Test func setextDeeperSetextStaysInsideAnAtxSection() {
        let text = "# Public\nbody\n\nOther\n-----\ndeep\n\n# Next\nout\n"
        #expect(WikiVault.section(of: text, fragment: "Public") == "# Public\nbody\n\nOther\n-----\ndeep\n")
    }

    /// A line of dashes after a blank line is a rule. The paragraph above it
    /// is not a heading, so the fragment is not found and the whole text comes back.
    @Test func setextRuleAfterABlankLineIsNotAHeading() {
        let text = "Public\n\n---\nbody\n"
        let got = WikiVault.section(of: text, fragment: "Public")
        #expect(got == text)
        #expect(got.contains("body"))
    }

    /// A list item directly over dashes is not a setext heading.
    @Test func setextListItemFollowedByDashesIsNotAHeading() {
        let dash = "- item\n---\nbody\n"
        #expect(WikiVault.section(of: dash, fragment: "item") == dash)
        #expect(WikiVault.section(of: dash, fragment: "- item") == dash)
        let star = "* item\n---\nrest\n"
        #expect(WikiVault.section(of: star, fragment: "item") == star)
        let plus = "+ item\n---\nrest\n"
        #expect(WikiVault.section(of: plus, fragment: "item") == plus)
        let numbered = "1. item\n---\nrest\n"
        #expect(WikiVault.section(of: numbered, fragment: "item") == numbered)
        let longer = "12. item\n---\nrest\n"
        #expect(WikiVault.section(of: longer, fragment: "item") == longer)
    }

    /// A quote line directly over dashes is not a setext heading.
    @Test func setextQuoteFollowedByDashesIsNotAHeading() {
        let text = "> Public\n---\nbody\n"
        #expect(WikiVault.section(of: text, fragment: "Public") == text)
        #expect(WikiVault.section(of: text, fragment: "> Public") == text)
    }

    /// Leading spaces, or a character other than the mark, keep the line from
    /// being an underline.
    @Test func setextIndentedOrMixedUnderlineIsNotAHeading() {
        let indented = "Public\n  ------\nbody\n"
        #expect(WikiVault.section(of: indented, fragment: "Public") == indented)
        let mixed = "Public\n---=\nbody\n"
        #expect(WikiVault.section(of: mixed, fragment: "Public") == mixed)
    }

    /// No matching heading: the whole note, with frontmatter removed.
    @Test func setextMissingFragmentReturnsTheTextWithoutFrontmatter() {
        let text = "---\ntitle: Note\n---\nHello\n\n## Real\nbody\n"
        #expect(WikiVault.section(of: text, fragment: "Missing") == "Hello\n\n## Real\nbody\n")
        let plain = "Hello\n\nno heading\n"
        #expect(WikiVault.section(of: plain, fragment: "Missing") == plain)
    }

    /// A `^block` id still selects the paragraph that ends with it.
    @Test func setextBlockReferencesAreUnchanged() {
        let text = "keep\nthis ^abc\n\nPublic\n------\nbody\n"
        #expect(WikiVault.section(of: text, fragment: "^abc") == "keep\nthis")
        let alone = "paragraph\n^bid\n\nnext\n"
        #expect(WikiVault.section(of: alone, fragment: "^bid") == "paragraph\n")
        let missing = "---\nk: v\n---\npara\n"
        #expect(WikiVault.section(of: missing, fragment: "^nope") == "para\n")
    }

    /// The opening `---` pair is still frontmatter, whether or not a fragment is asked for.
    @Test func setextFrontmatterStrippingIsUnchanged() {
        let text = "---\ntitle: Note\n---\n## Public\nbody\n\n## Other\nelse\n"
        #expect(WikiVault.section(of: text, fragment: "Public") == "## Public\nbody\n")
        #expect(WikiVault.section(of: text, fragment: nil) == "## Public\nbody\n\n## Other\nelse\n")
        #expect(WikiVault.section(of: "---\na: b\n---\n\nHello\n", fragment: nil) == "\nHello\n")
    }
}
