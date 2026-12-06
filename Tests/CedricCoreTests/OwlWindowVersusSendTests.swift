import Foundation
import Testing
@testable import CedricCore

/// The offline rules' window is measured in characters (UTF-16 units), as it always was.
/// Only what is SENT to a model has the 8,192-byte UTF-8 cap (see AutomaticSendCapTests).
@Suite struct OwlWindowVersusSendTests {
    /// A JSON file with a duplicate key and 5,000 CJK characters: 5,000 UTF-16 units
    /// (under the 8,192 window) but about 15,000 bytes of UTF-8.
    static let cjkJSON: String = {
        let pad = String(repeating: "漢字かな", count: 1250)
        return "{\"name\":\"a\",\"pad\":\"\(pad)\",\"name\":\"b\"}\n"
    }()

    @Test func aFiveThousandCharacterCjkDocumentGetsTheWholeFileOfflineRules() throws {
        let text = Self.cjkJSON
        #expect((text as NSString).length < 8192 && text.utf8.count > 8192)
        let w = OwlContextWindow(text: text as NSString, visible: NSRange(location: 0, length: 50), selection: nil,
                                 fileName: "a.json", language: "json", documentID: UUID(), editGeneration: 1)
        #expect(w.isWholeDocument, "under the character cap: the window is the whole document")
        #expect(w.context.text == text)
        let hints = RulesHintProvider().check(w.context, facts: OwlDocumentFacts(isWholeDocument: w.isWholeDocument))
        let dup = hints.first { $0.id == ConfigRules.jsonDuplicateID }
        #expect(dup != nil, "the whole-file duplicate-key rule runs: \(hints.map(\.id))")
    }
}
