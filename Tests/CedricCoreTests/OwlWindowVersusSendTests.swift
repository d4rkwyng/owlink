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

    /// FIX (astra-467): a Japanese file under 8,192 characters was a whole window, and the cut to 8 KB for the AI
    /// then kept the top of the file, whatever was on screen.
    @Test func whatIsSentIsAroundTheVisibleText() throws {
        let lines = (0..<200).map { String(format: "%03d ", $0) + String(repeating: "漢字かな", count: 8) }
        let ns = lines.joined(separator: "\n") as NSString
        #expect(ns.length < 8192)
        let visible = ns.range(of: lines[150] + "\n" + lines[151])
        let w = OwlContextWindow(text: ns, visible: visible, selection: nil, fileName: "a.txt", language: "plain",
                                 documentID: UUID(), editGeneration: 1, maxUTF8: OwlContextWindow.byteCap)
        #expect(w.context.text.utf8.count <= 8192 && w.context.text.utf8.count > 7000, "\(w.context.text.utf8.count)")
        #expect(!w.isWholeDocument)
        #expect(w.context.text.contains(lines[150]) && w.context.text.contains(lines[151]))
        #expect(ns.substring(with: NSRange(location: w.offset, length: (w.context.text as NSString).length)) == w.context.text)
        #expect((w.context.text as NSString).substring(with: w.context.visibleRange) == lines[150] + "\n" + lines[151])
    }

    /// One long line, all of it visible: cut between whole characters, never inside an emoji.
    @Test func aLongLineIsCutBetweenCharacters() {
        for pad in 0..<4 {
            let text = String(repeating: "a", count: pad) + String(repeating: "漢👨‍👩‍👧", count: 900)
            let ns = text as NSString
            let w = OwlContextWindow(text: ns, visible: NSRange(location: 0, length: ns.length), selection: nil, fileName: nil,
                                     language: "plain", documentID: UUID(), editGeneration: 1, maxUTF8: 8192)
            #expect(w.context.text.utf8.count <= 8192 && w.context.text.utf8.count > 8100)
            #expect(text.hasPrefix(w.context.text), "a whole character at the cut, pad \(pad)")
        }
    }

    /// GUARD: for ASCII text the two limits are the same window.
    @Test func asciiTextIsSentAsBefore() {
        let ns = (0..<1000).map { "line \($0) ......" }.joined(separator: "\n") as NSString
        func window(_ maxUTF8: Int?) -> OwlContextWindow {
            OwlContextWindow(text: ns, visible: NSRange(location: 9000, length: 100), selection: nil, fileName: nil, language: "plain",
                             documentID: UUID(), editGeneration: 1, maxUTF8: maxUTF8)
        }
        #expect(window(nil).context.text == window(8192).context.text && window(nil).offset == window(8192).offset)
    }
}
