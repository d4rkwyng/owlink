import Foundation
import Testing
@testable import CedricAI
import CedricCore

@Suite struct OwlAbsenceAnchorTests {
    @Test func aShortKeyInTheQuestionIsAnAnchorTerm() {
        #expect(OwlAbsence.anchorTerms(question: "Which image does the db service use?") == ["db"])
        #expect(OwlAbsence.anchorTerms(question: "Does it mention a refund policy?").isEmpty)
        #expect(OwlAbsence.anchorTerms(question: "What is the id of the user?") == ["id"])
    }
}
