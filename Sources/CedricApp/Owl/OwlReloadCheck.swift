import AppKit
import CedricCore
import CedricAI

/// CEDRIC_OWL_CHECK_CHAT=reload (with CEDRIC_OWL_CHECK, the fake engine and
/// tools on, as the chat check): a buffer replaced under Ask Cedric.
///
///   (a) a selection-scoped proposal card, the file changes on disk, a
///       reload (`reloadFromDisk`, as Revert to Saved, the Changed on disk
///       bar and the owl's Reload run it): no card is left, the tab is
///       clean, one undo brings the old text back and the tab is unsaved,
///       and that was the only undo step (astra-795);
///   (b) an Ask in flight, the buffer replaced (the same reload), then the
///       answer arrives: no card, and the panel says the text was replaced
///       (astra-796).
/// The fake engine answers "Add Comments" with a propose_edit, after
/// CEDRIC_OWL_CHAT_FAKE_DELAY seconds a step, so the reload lands in flight.
@MainActor
enum OwlReloadCheck {
    static func check(_ ok: Bool, _ what: String) { OwlCheck.check(ok, what) }
    static func after(_ s: Double, _ f: @escaping @MainActor () -> Void) { OwlCheck.after(s, f) }

    static let note = "The text was replaced while Cedric was answering; ask again."

    static func run(_ tab: EditorWindowController, out: String) {
        guard let window = tab.window, tab.doc.fileURL != nil else {
            check(false, "a file-backed tab"); OwlCheck.finish(out); return
        }
        OwlView.reduceMotion = false
        tab.owl?.reduceMotionChanged()
        OwlCheck.key(window, "/", code: 44, [.command, .option])
        after(0.3) {
            guard let chat = tab.owlChat, chat.isShown else {
                check(false, "⌥⌘/ opens Ask Cedric"); OwlCheck.finish(out); return
            }
            cardThenReload(tab, chat, out: out)
        }
    }

    /// Selects line 2 and asks for comments on the selection.
    private static func askAboutLine2(_ tab: EditorWindowController, _ chat: OwlChatPanel) {
        let ns = tab.text as NSString
        let line2 = ns.lineRange(for: NSRange(location: ns.range(of: "\n").location + 1, length: 0))
        tab.textView.setSelectedRange(NSRange(location: line2.location, length: line2.length - 1))
        chat.refresh()
        chat.selectScope(.selection)
        if let b = chat.actionButtons[.addComments] { OwlCheck.click(b) } else { check(false, "Add Comments is offered") }
    }

    static func cardThenReload(_ tab: EditorWindowController, _ chat: OwlChatPanel, out: String) {
        guard let url = tab.doc.fileURL, let window = tab.window else { check(false, "the check could not go on"); OwlCheck.finish(out); return }
        let original = tab.text
        askAboutLine2(tab, chat)
        OwlChatCheck.waitDone(chat) { _ in
            check(chat.cards.count == 1, "a selection-scoped proposal card (\(chat.cards.count))")
            // The file changes on disk, above the selected line.
            let changed = "// added on disk\n" + original
            do { try changed.write(to: url, atomically: true, encoding: .utf8) } catch { check(false, "the file was rewritten: \(error)") }
            let reloaded = tab.reloadFromDisk()
            check(reloaded && tab.text == changed, "the reload brought in the new text")
            check(chat.cards.isEmpty, "no card is left after the reload (\(chat.cards.count))")
            check(chat.transcriptText.contains(OwlBufferReplacement.cardsDroppedNote), "and the panel says why (astra-793)")
            check(!tab.doc.isDirty, "the tab is clean after the reload")
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(tab.textView)
            tab.textView.undoManager?.undo()
            check(tab.text == original, "one undo gives back the old text")
            // macOS 27 reports an undo's change a run-loop turn later.
            after(0.1) {
                check(tab.doc.isDirty, "and the tab is unsaved after that undo")
                check(!(tab.textView.undoManager?.canUndo ?? true), "the reload was a single undo step")
                chat.discardProposal(nil)
                inFlight(tab, chat, out: out)
            }
        }
    }

    static func inFlight(_ tab: EditorWindowController, _ chat: OwlChatPanel, out: String) {
        askAboutLine2(tab, chat)
        check(chat.running, "the Ask is in flight")
        // The buffer is replaced while Cedric is answering.
        let reloaded = tab.reloadFromDisk()
        check(reloaded, "the reload ran while the answer was pending")
        OwlChatCheck.waitDone(chat) { _ in
            check(chat.cards.isEmpty, "no card from an Ask that began before the reload (\(chat.cards.count))")
            check(chat.transcriptText.contains(note), "the panel says the text was replaced while Cedric was answering")
            chat.close()
            OwlCheck.finish(out)
        }
    }
}
