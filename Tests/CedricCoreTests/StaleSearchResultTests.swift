import Foundation
import Testing
@testable import CedricCore

/// astra-183: clicking an old result selected whatever was now at its place.
@Suite struct StaleSearchResultTests {
    private let result = FileSearchResult(url: URL(fileURLWithPath: "/tmp/a.txt"), relativePath: "a.txt", line: 2, column: 5,
                                          text: "the needle here", ranges: [NSRange(location: 4, length: 6)])

    @Test func onlyTheTextThatWasFoundIsSelected() {
        let range = NSRange(location: 10, length: 6)
        #expect(result.isStill(at: range, in: "first\nthe needle here\n"))
        #expect(!result.isStill(at: range, in: "first\nsome other words\n"))
        #expect(!result.isStill(at: range, in: "short"))
    }

    @Test func aMatchOverSeveralLinesIsCheckedByItsFirst() {
        let long = FileSearchResult(url: URL(fileURLWithPath: "/tmp/a.txt"), relativePath: "a.txt", line: 1, column: 1,
                                    text: "begin", ranges: [NSRange(location: 0, length: 5)], primaryRange: NSRange(location: 0, length: 9))
        #expect(long.isStill(at: NSRange(location: 0, length: 9), in: "begin\nend"))
        #expect(!long.isStill(at: NSRange(location: 0, length: 9), in: "other\nend"))
    }

    /// a2-04
    @Test func aSheetTooLargeForTextSaysSo() {
        let text = OfficeLimitError.tooLarge(.text).asTextMessage(name: "big.xlsx")
        #expect(text.contains("big.xlsx") && text.contains("too large to open as text"))
        #expect(!text.contains("tooLarge"))
    }
}
