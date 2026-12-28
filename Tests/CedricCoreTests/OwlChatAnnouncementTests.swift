import Foundation
import Testing
@testable import CedricCore

/// astra-720: Ask Cedric finished without a word to VoiceOver, and took the keyboard back from whatever was being read.
@Suite struct OwlChatAnnouncementTests {
    @Test func theAnswerIsSaid() {
        #expect(OwlChatAnnouncement.text(" It is a list of owls.\n", proposals: 0) == "It is a list of owls.")
        #expect(OwlChatAnnouncement.text("Fixed.", proposals: 1) == "Fixed. 1 proposed edit.")
        #expect(OwlChatAnnouncement.text("", proposals: 3) == "3 proposed edits.")
        #expect(OwlChatAnnouncement.text("", proposals: 0) == "")
    }

    @Test func aHintIsReadWithItsDetailAsSentences() {
        func said(_ title: String, _ detail: String?) -> String {
            OwlHint(id: "h", kind: .tip, title: title, detail: detail, source: "rules").spoken
        }
        #expect(said("5 lines end in spaces. Trim?", "Removes spaces.") == "5 lines end in spaces. Trim? Removes spaces.")
        #expect(said("Mixed indentation", "Tabs and spaces.") == "Mixed indentation. Tabs and spaces.")
        #expect(said("Mixed indentation", "") == "Mixed indentation" && said("Mixed indentation", nil) == "Mixed indentation")
    }

    @Test func aLongAnswerIsCutBetweenWords() {
        let said = OwlChatAnnouncement.text(String(repeating: "word ", count: 500), proposals: 0)
        #expect(said.hasSuffix("word… The rest is in Ask Cedric."), "\(said.suffix(60))")
        #expect(said.count < OwlChatAnnouncement.limit + 40)
    }

    /// CedricApp has no test target: read from the source.
    @Test func thePanelSaysItAndKeepsTheReadersPlace() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Sources/CedricApp/Owl/OwlChatPanel.swift"), encoding: .utf8)
        #expect(source.contains("if !isReadingElsewhere { panel.makeFirstResponder(input) }"))
        #expect(source.contains("[.announcement: said,"))
    }
}
