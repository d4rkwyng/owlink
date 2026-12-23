import Testing
@testable import CedricCore

/// After Apply the panel says "⌘Z undoes it" while its question field has the keyboard.
@Suite struct OwlPanelUndoTests {
    private func target(_ document: String?, panelCan: Bool = false, latest: OwlPanelUndo.Target = .document,
                        composing: Bool = false) -> OwlPanelUndo.Target {
        OwlPanelUndo.target(documentAction: document, editAction: "Cedric’s Edit", panelCan: panelCan,
                            latest: latest, composing: composing)
    }

    @Test func undoAfterApplyGoesToTheDocument() {
        #expect(target("Cedric’s Edit") == .document)
        // Words typed in the question field before Apply came earlier.
        #expect(target("Cedric’s Edit", panelCan: true) == .document)
        // The field was typed in after Apply, but has nothing left to undo.
        #expect(target("Cedric’s Edit", latest: .panel) == .document)
    }

    @Test func wordsTypedAfterApplyAreUndoneFirst() {
        #expect(target("Cedric’s Edit", panelCan: true, latest: .panel) == .panel)
    }

    /// The panel promises only its own edit: ⌘Z there never undoes the user's typing in the document.
    @Test func theUsersOwnEditsAreLeftAlone() {
        #expect(target("Typing") == .panel)
        #expect(target("") == .panel)
        #expect(target(nil) == .panel)
    }

    @Test func anInputMethodKeepsTheKey() {
        #expect(target("Cedric’s Edit", composing: true) == .panel)
    }
}
