import Testing
@testable import CedricCore

@Suite struct TranscriptTextTests {
    typealias S = TranscriptText.Segment

    @Test func keepsTheRecognizersOwnSpacing() {
        #expect(TranscriptText.join([S(text: "Hello there.", start: 0, end: 1), S(text: " How are you?", start: 1.2, end: 2)]) == "Hello there. How are you?\n")
        #expect(TranscriptText.join([S(text: "こんにちは。", start: 0, end: 1), S(text: "元気ですか。", start: 1, end: 2)]) == "こんにちは。元気ですか。\n")
    }

    @Test func aLongSilenceStartsAParagraph() {
        #expect(TranscriptText.join([S(text: "One.", start: 0, end: 1), S(text: " Two.", start: 3, end: 4), S(text: " Three.", start: 5.9, end: 6)])
                == "One.\n\nTwo. Three.\n")
    }

    @Test func nothingSaidIsEmpty() {
        #expect(TranscriptText.join([]) == "")
        #expect(TranscriptText.join([S(text: " ", start: 0, end: 1), S(text: "", start: 9, end: 10)]) == "")
    }

    @Test func unknownTimesNeverBreak() {
        #expect(TranscriptText.join([S(text: "A", start: .nan, end: .nan), S(text: " b", start: 50, end: .nan), S(text: " c", start: .nan, end: 1)]) == "A b c\n")
    }
}
