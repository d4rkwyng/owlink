import Testing
@testable import CedricAI

/// astra-850: two swapped letters are one mistake, so "teh" keeps its Fix button.
@Suite struct RespellingSwapTests {
    @Test func swappedLettersAreOneEdit() {
        for (a, b) in [("teh", "the"), ("adn", "and"), ("Teh cat", "The cat"), ("recieve", "receive"), ("definately", "definitely"), ("alot", "a lot")] {
            #expect(HintPrompt.isRespelling(a, b), "\(a) → \(b)")
        }
        #expect(HintPrompt.similarity("teh", "the") > 0.66 && HintPrompt.similarity("abc", "abc") == 1 && HintPrompt.similarity("", "ab") == 0)
        for (a, b) in [("was", "is"), ("cat", "dog"), ("on", "no"), ("not", "ton"), ("t(e)", "the")] {
            #expect(!HintPrompt.isRespelling(a, b), "\(a) → \(b)")
        }
    }
}
