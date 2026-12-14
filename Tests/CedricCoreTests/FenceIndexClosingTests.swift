import Foundation
import Testing
@testable import CedricCore

/// CommonMark: while a fence is open, a closing line is the same character
/// in a run at least as long as the opener, and only spaces or tabs may
/// follow that run. An info string belongs on the opening line.
@Suite struct FenceIndexClosingTests {
    private func inside(_ lines: [String]) -> [Bool] {
        let text = lines.joined(separator: "\n") as NSString
        let index = LineIndex(text)
        let fences = FenceIndex()
        return lines.indices.map { fences.isInFence(text, index: index, line: $0) }
    }

    /// ```example does not end the fence, so the next line stays inside
    /// and the real closer lets the prose out.
    @Test func trailingTextDoesNotCloseAnOpenFence() {
        let text = "```\ncode\n```example\nstill code\n```\nprose" as NSString
        let index = LineIndex(text)
        let fences = FenceIndex()
        #expect(text.substring(with: index.contentRange(ofLine: 3)) == "still code")
        #expect(text.substring(with: index.contentRange(ofLine: 5)) == "prose")
        #expect(fences.isInFence(text, index: index, line: 3))
        #expect(!fences.isInFence(text, index: index, line: 5))
    }

    /// Closers that CommonMark accepts still end the fence.
    @Test func plainAndPaddedClosersStillClose() {
        #expect(inside(["```", "code", "```", "prose"]) == [true, true, true, false])
        #expect(inside(["```", "code", "```   ", "prose"]) == [true, true, true, false])
        #expect(inside(["```", "code", "```\t", "prose"]) == [true, true, true, false])
        #expect(inside(["```", "code", "```\t  \t", "prose"]) == [true, true, true, false])
        #expect(inside(["```", "code", "  ```", "prose"]) == [true, true, true, false])
        #expect(inside(["```", "code", "   ``` \t", "prose"]) == [true, true, true, false])

        // Spaces or tabs only, including a tail longer than the 64-unichar read.
        let spaces = "```" + String(repeating: " ", count: 80)
        let tabs = "```" + String(repeating: "\t", count: 80)
        let mixed = "```" + String(repeating: " \t", count: 50)
        let atBufferEnd = "```" + String(repeating: " ", count: 61)
        #expect(atBufferEnd.utf16.count == 64)
        #expect(inside(["```", "code", spaces, "prose"]) == [true, true, true, false])
        #expect(inside(["```", "code", tabs, "prose"]) == [true, true, true, false])
        #expect(inside(["```", "code", mixed, "prose"]) == [true, true, true, false])
        #expect(inside(["```", "code", atBufferEnd, "prose"]) == [true, true, true, false])

        // A longer run of the same character closes a shorter opener.
        #expect(inside(["```", "code", "````", "prose"]) == [true, true, true, false])
        #expect(inside(["```", "code", "````  \t", "prose"]) == [true, true, true, false])

        // A run that fills the read, then only spaces or tabs, still closes.
        let filledSpaces = String(repeating: "`", count: 64) + String(repeating: " ", count: 10)
        let filledTabs = String(repeating: "`", count: 70) + "\t"
        #expect(inside(["```", "code", filledSpaces, "prose"]) == [true, true, true, false])
        #expect(inside(["```", "code", filledTabs, "prose"]) == [true, true, true, false])

        #expect(inside(["~~~", "code", "~~~", "prose"]) == [true, true, true, false])
        #expect(inside(["~~~", "code", "~~~~", "prose"]) == [true, true, true, false])
        #expect(inside(["~~~", "code", "~~~ \t", "prose"]) == [true, true, true, false])
        let tildeSpaces = "~~~" + String(repeating: " ", count: 80)
        #expect(inside(["~~~", "code", tildeSpaces, "prose"]) == [true, true, true, false])
    }

    /// A shorter run, or the other fence character, leaves the fence open.
    @Test func shorterRunOrDifferentCharacterDoesNotClose() {
        #expect(inside(["````", "code", "```", "still", "````", "prose"]) == [true, true, true, true, true, false])
        #expect(inside(["```", "code", "``", "still", "```", "prose"]) == [true, true, true, true, true, false])
        #expect(inside(["```", "code", "~~~", "still", "```", "prose"]) == [true, true, true, true, true, false])
        #expect(inside(["~~~", "code", "```", "still", "~~~", "prose"]) == [true, true, true, true, true, false])
        // Four spaces of indent is not a fence line.
        #expect(inside(["```", "code", "    ```", "still", "```", "prose"]) == [true, true, true, true, true, false])
    }

    /// An opening line may carry an info string, however long.
    @Test func infoStringOpenerStillOpens() {
        #expect(inside(["```swift", "code", "```", "prose"]) == [true, true, true, false])
        #expect(inside(["~~~python", "code", "~~~", "prose"]) == [true, true, true, false])
        let longInfo = "```" + String(repeating: "s", count: 80)
        #expect(longInfo.utf16.count > 64)
        #expect(inside([longInfo, "code", "```", "prose"]) == [true, true, true, false])
    }

    /// Text after the run, including text that starts past the 64-unichar
    /// read, is not a closing fence.
    @Test func trailingTextPastTheBufferDoesNotClose() {
        let pastSpaces = "```" + String(repeating: " ", count: 61) + "example"
        #expect(pastSpaces.utf16.count > 64)
        #expect(inside(["```", "code", pastSpaces, "still code", "```", "prose"]) == [true, true, true, true, true, false])

        let pastTabs = "```" + String(repeating: "\t", count: 61) + "x"
        #expect(pastTabs.utf16.count > 64)
        #expect(inside(["```", "code", pastTabs, "still code", "```", "prose"]) == [true, true, true, true, true, false])

        let longText = "```" + String(repeating: "x", count: 70)
        #expect(inside(["```", "code", longText, "still code", "```", "prose"]) == [true, true, true, true, true, false])

        let filled = String(repeating: "`", count: 64) + "x"
        #expect(inside(["```", "code", filled, "still code", "```", "prose"]) == [true, true, true, true, true, false])

        let tilde = String(repeating: "~", count: 64) + "example"
        #expect(inside(["~~~", "code", tilde, "still code", "~~~", "prose"]) == [true, true, true, true, true, false])

        #expect(inside(["```", "code", "```example", "still code", "```", "prose"]) == [true, true, true, true, true, false])
        #expect(inside(["~~~", "code", "~~~example", "still code", "~~~", "prose"]) == [true, true, true, true, true, false])
        #expect(inside(["```", "code", "  ```swift", "still code", "```", "prose"]) == [true, true, true, true, true, false])
    }

    /// LineIndex splits on "\n" only, so a CRLF closer keeps its "\r" in
    /// the line. That CR is the line end when it is the last character,
    /// including after spaces or tabs and past the 64-unichar read.
    @Test func carriageReturnAtEndOfCloserStillCloses() {
        #expect(inside(["```", "code", "```\r", "prose"]) == [true, true, true, false])
        #expect(inside(["```", "code", "```  \r", "prose"]) == [true, true, true, false])
        #expect(inside(["```", "code", "```\t\r", "prose"]) == [true, true, true, false])
        #expect(inside(["```", "code", "```\t  \t\r", "prose"]) == [true, true, true, false])
        #expect(inside(["~~~", "code", "~~~\r", "prose"]) == [true, true, true, false])

        let atReadEnd = "```" + String(repeating: " ", count: 60) + "\r"
        #expect(atReadEnd.utf16.count == 64)
        #expect(inside(["```", "code", atReadEnd, "prose"]) == [true, true, true, false])

        let pastRead = "```" + String(repeating: " ", count: 61) + "\r"
        #expect(pastRead.utf16.count == 65)
        #expect(inside(["```", "code", pastRead, "prose"]) == [true, true, true, false])

        let longSpaces = "```" + String(repeating: " ", count: 80) + "\r"
        let longTabs = "```" + String(repeating: "\t", count: 80) + "\r"
        #expect(longSpaces.utf16.count > 64)
        #expect(inside(["```", "code", longSpaces, "prose"]) == [true, true, true, false])
        #expect(inside(["```", "code", longTabs, "prose"]) == [true, true, true, false])

        let filled = String(repeating: "`", count: 64) + "\r"
        #expect(inside(["```", "code", filled, "prose"]) == [true, true, true, false])
    }

    /// A CR that is not the last character of the line is content, so the
    /// fence stays open. "```x\r" fails for the "x", not for the CR.
    @Test func carriageReturnInsideTheTailDoesNotClose() {
        #expect(inside(["```", "code", "```x\r", "still code", "```", "prose"]) == [true, true, true, true, true, false])
        #expect(inside(["```", "code", "```\rx", "still code", "```", "prose"]) == [true, true, true, true, true, false])
        #expect(inside(["```", "code", "``` \r x", "still code", "```", "prose"]) == [true, true, true, true, true, false])

        let pastRead = "```" + String(repeating: " ", count: 70) + "\rx"
        #expect(pastRead.utf16.count > 64)
        #expect(inside(["```", "code", pastRead, "still code", "```", "prose"]) == [true, true, true, true, true, false])

        let crThenSpace = "```" + String(repeating: " ", count: 80) + "\r "
        #expect(inside(["```", "code", crThenSpace, "still code", "```", "prose"]) == [true, true, true, true, true, false])
    }
}
