import Foundation
import Testing
@testable import CedricCore

/// astra-492: the checks' list for a model named another file of the folder.
@Suite struct ModelSeesOnlyTheDocumentTests {
    private func snapshot() -> OwlDocumentSnapshot {
        let text = "# Notes\n\nSee [the plan](plann.md) for more.\n"
        let facts = OwlDocumentFacts(fileExists: OwlFileProbe(exists: { _ in false }, files: { ["private/plan.md", "zebra.md"] }))
        return OwlDocumentSnapshot(text: text, generation: 1, selection: NSRange(location: 0, length: 0),
                                   visible: NSRange(location: 0, length: (text as NSString).length), fileName: "notes.md", language: "markdown",
                                   facts: facts)
    }

    @Test func aBrokenLinksSuggestionStaysOnTheMac() {
        // GUARD: the user's own list still suggests the file.
        let own = OwlChecks.listing(OwlChecks.run(snapshot()))
        #expect(own.contains("plan.md”?"), "\(own)")
        let model = OwlChecks.listing(OwlChecks.run(snapshot(), forModel: true))
        #expect(!model.contains("private") && !model.contains("plan.md”?"), "\(model)")
        #expect(model.contains("No file at “plann.md”"), "still said to be broken: \(model)")
    }

    @Test func theToolGivesTheModelTheSameList() {
        let r = OwlTools.run(OwlToolCall(name: OwlToolName.checkDocument.rawValue), on: snapshot())
        #expect(r.text.contains("No file at “plann.md”"), "\(r.text)")
        #expect(!r.text.contains("private"))
    }
}
