import Foundation
import Testing
@testable import CedricCore

/// Return at the end of an ordered item renumbers the whole list region,
/// and an indented fenced code sample inside it is not part of the list.
@Suite struct MarkdownListsFenceTests {
    func ret(_ s: String) -> String? {
        let (t, sel) = caretText(s)
        return shown(t, MarkdownLists.newline(in: t, selection: sel, language: .markdown))
    }

    @Test func aNumberedLineInAnEarlierBacktickSampleIsLeftAlone() {
        let doc = "1. First\n   ```\n   42. Answer\n   ```\n2. Second‸"
        #expect(ret(doc) == "1. First\n   ```\n   42. Answer\n   ```\n2. Second\n3. ‸")
    }

    @Test func blankLinesInsideTheSampleDoNotExposeIt() {
        let doc = "1. First\n   ```\n   7. Seven\n\n   42. Answer\n   ```\n2. Second‸"
        #expect(ret(doc) == "1. First\n   ```\n   7. Seven\n\n   42. Answer\n   ```\n2. Second\n3. ‸")
    }

    @Test func aTildeSampleIsLeftAloneToo() {
        let doc = "1. First\n   ~~~\n   42. Answer\n   ~~~\n2. Second‸"
        #expect(ret(doc) == "1. First\n   ~~~\n   42. Answer\n   ~~~\n2. Second\n3. ‸")
    }

    @Test func aNumberedLineInAnEarlierTildeSampleIsLeftAloneAndTheListAfterItRenumbers() {
        let doc = "1. First\n   ~~~\n   42. Answer\n   ~~~\n2. Second\n5. Third‸"
        #expect(ret(doc) == "1. First\n   ~~~\n   42. Answer\n   ~~~\n2. Second\n3. Third\n4. ‸")
    }

    @Test func aListContinuingAfterAClosedFenceWithNoNumberedLineStillRenumbers() {
        let doc = "1. First\n   ~~~\n   plain code\n   ~~~\n2. Second\n5. Third‸"
        #expect(ret(doc) == "1. First\n   ~~~\n   plain code\n   ~~~\n2. Second\n3. Third\n4. ‸")
    }
}
