import Foundation
import Testing
@testable import CedricCore

/// Reflow Paragraph leaves an ATX heading on its own line. A tab after the
/// hashes is a heading, the same as a space. Expectations are the whole
/// reflowed string.
@Suite(.offPool) struct Astra219TabHeadingReflowTests {
    func reflow(_ text: String) -> String { HardWrap.reflow(text, columns: 80) }

    // FIX: "#<TAB>Title" stays a heading; the body does not join it.
    @Test func astra219ATabAfterTheHashesKeepsTheHeadingOnItsOwnLine() {
        #expect(reflow("#\tTitle\nsome body text that follows") == "#\tTitle\nsome body text that follows")
    }

    // FIX: a deeper tab heading is left alone too.
    @Test func astra219ADeeperTabHeadingIsAlsoLeftAlone() {
        #expect(reflow("###\tDeep heading\nbody") == "###\tDeep heading\nbody")
    }

    // FIX: a tab heading between paragraphs stays untouched. The paragraphs
    // reflow as they do for the same text with a space after the hash.
    @Test func astra219ATabHeadingBetweenParagraphsDoesNotMergeEitherSide() {
        let space = reflow("first para line one\nfirst para line two\n\n# Head\nsecond para")
        #expect(space == "first para line one first para line two\n\n# Head\nsecond para")
        #expect(reflow("first para line one\nfirst para line two\n\n#\tHead\nsecond para")
                == space.replacingOccurrences(of: "# Head", with: "#\tHead"))
    }

    // GUARD: a space after the hashes is still a heading.
    @Test func astra219ASpaceHeadingStillLeftAlone() {
        #expect(reflow("# Title\nsome body text that follows") == "# Title\nsome body text that follows")
    }

    // GUARD: no space or tab is not a heading, and seven hashes are not one either.
    @Test func astra219AHashesWithNoSpaceOrTabAreNotAHeading() {
        #expect(reflow("#Title\nbody") == "#Title body")
        #expect(reflow("#######\tx") == "####### x")
    }

    // GUARD: four spaces of indent is code, not a heading.
    @Test func astra219AnIndentedFourSpaceTabHeadingIsNotAHeading() {
        #expect(reflow("    #\tTitle\nbody") == "    # Title body")
    }
}
