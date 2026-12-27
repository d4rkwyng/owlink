import Testing
@testable import CedricCore

@Suite struct CountsTextTests {
    private let full = "1,234 words · 56 lines · 7,890 characters"
    private func fit(_ s: String, _ room: Double) -> String? { CountsText.fitting(s, room: room) { Double($0.count) } }

    @Test func wholePartsAreDroppedFromTheEnd() {
        #expect(fit(full, 41) == full)
        #expect(fit(full, 40) == "1,234 words · 56 lines")
        #expect(fit(full, 21) == "1,234 words")
        #expect(fit("Selected: " + full, 21) == "Selected: 1,234 words")
    }

    @Test func aNumberIsNeverCut_GUARD() {
        for room in 1..<11 { #expect(fit(full, Double(room)) == "…", "room \(room)") }
        #expect(fit("70,000 lines", 5) == "…")
        #expect(fit(full, 0) == "" && fit(full, -4) == "")
    }

    @Test func textWithoutANumberIsCutAsText() {
        #expect(fit("Extracting text…", 5) == nil)
        #expect(fit("", 0) == "")
    }
}
