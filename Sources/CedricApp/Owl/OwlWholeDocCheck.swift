import AppKit
import CedricCore
import CedricAI

/// CEDRIC_OWL_CHECK_CHAT=wholedoc (with CEDRIC_OWL_CHECK and the fake
/// engine, CEDRIC_AI_FAKE): Summarise on a Markdown file too long for one
/// request. The chip says "Whole document (N lines)", never "trimmed to
/// fit"; every line is read in parts; one answer shows first, with the
/// parts' notes collapsed under it ("▸ Section notes (n)"), which open and
/// close.
@MainActor
enum OwlWholeDocCheck {
    static func check(_ ok: Bool, _ what: String) { OwlCheck.check(ok, what) }

    static func run(_ tab: EditorWindowController, out: String) {
        guard let window = tab.window else { OwlCheck.finish(out); return }
        let total = (tab.text as NSString).components(separatedBy: "\n").filter { !$0.isEmpty }.count
        OwlCheck.key(window, "/", code: 44, [.command, .option])
        OwlCheck.after(0.3) {
            guard let chat = tab.owlChat, chat.isShown else { check(false, "⌥⌘/ opens Ask Cedric"); OwlCheck.finish(out); return }
            chat.selectScope(.wholeDocument)
            chat.refresh()
            let chip = chat.scopePopup.selectedItem?.title ?? ""
            check(chip.hasPrefix("Whole document (") && !chip.contains("trimmed"), "the chip before asking: \(chip)")
            guard let b = chat.actionButtons[.summarise], !b.isHidden else {
                check(false, "Summarise is offered for Markdown"); OwlCheck.finish(out); return
            }
            OwlCheck.click(b)
            OwlChatCheck.waitDone(chat, timeout: 60) { _ in
                OwlCheck.after(0.3) {
                    let text = chat.transcriptText
                    let chipAfter = chat.scopePopup.selectedItem?.title ?? ""
                    check(chipAfter == "Whole document (\(total) lines)", "the chip after: \(chipAfter)")
                    check(!text.contains("not reviewed") && !text.contains("trimmed to fit"), "no truncation note")
                    check(text.contains("▸ Section notes ("), "the section notes are collapsed under the answer")
                    check(!text.contains("Lines 1–"), "and closed: no part's notes show")
                    OwlCheck.snapshot(chat.panel, "\(out)/wholedoc-1-collapsed.png") {
                        let index = OwlChatStore.shared.history(chat.docID!).count - 1
                        chat.toggleSectionNotes(index)
                        let open = chat.transcriptText
                        check(open.contains("▾ Section notes (") && open.contains("Lines 1–"), "Section notes open, part by part")
                        let answerAt = (open as NSString).range(of: "Cedric\n").location
                        let notesAt = (open as NSString).range(of: "▾ Section notes").location
                        check(answerAt != NSNotFound && answerAt < notesAt, "the one answer comes first")
                        OwlCheck.snapshot(chat.panel, "\(out)/wholedoc-2-expanded.png") {
                            chat.toggleSectionNotes(index)
                            check(chat.transcriptText.contains("▸ Section notes ("), "and close again")
                            chat.close()
                            OwlCheck.finish(out)
                        }
                    }
                }
            }
        }
    }

    /// CEDRIC_OWL_CHECK_CHAT=wholedoc-cap (fable-08b): Summarize on a file over the pass limit asks first, in a sheet on
    /// the panel, after the large-file question. Escape sends nothing; Continue reads the first parts, and the answer says which lines were left out.
    static func runCap(_ tab: EditorWindowController, out: String) {
        guard let window = tab.window else { OwlCheck.finish(out); return }
        OwlCheck.key(window, "/", code: 44, [.command, .option])
        OwlCheck.after(0.3) {
            guard let chat = tab.owlChat, chat.isShown else { check(false, "⌥⌘/ opens Ask Cedric"); OwlCheck.finish(out); return }
            chat.selectScope(.wholeDocument)
            chat.refresh()
            askOverCap(chat, out: out) { sheet in
                check(texts(sheet).contains { $0.contains("passes") && $0.contains("will not be reviewed") }, "the question names the passes and the lines left out")
                OwlCheck.snapshot(sheet, "\(out)/wholedoc-cap-1-ask.png") {
                    OwlCheck.key(sheet, "\u{1b}", code: 53, [])
                    OwlChatCheck.waitDone(chat, timeout: 5) { _ in
                        check(chat.panel.attachedSheet == nil, "Escape closes it")
                        check(chat.transcriptText.contains("nothing was sent"), "and says nothing was sent")
                        check(!chat.transcriptText.contains("not reviewed"), "with no review")
                        askOverCap(chat, out: out) { sheet in
                            guard let go = buttons(sheet).first(where: { $0.title == String(localized: "Continue") }) else {
                                check(false, "Continue is offered"); OwlCheck.finish(out); return
                            }
                            OwlCheck.click(go)
                            OwlChatCheck.waitDone(chat, timeout: 60) { _ in
                                OwlCheck.after(0.3) {
                                    check(chat.transcriptText.contains("not reviewed (the review is limited to"), "the answer says which lines were not reviewed")
                                    OwlCheck.snapshot(chat.panel, "\(out)/wholedoc-cap-2-answer.png") { OwlCheck.finish(out) }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private static func askOverCap(_ chat: OwlChatPanel, out: String, _ then: @escaping @MainActor (NSWindow) -> Void) {
        guard let b = chat.actionButtons[.summarise], !b.isHidden else {
            check(false, "Summarize is offered for Markdown"); OwlCheck.finish(out); return
        }
        OwlCheck.click(b)
        let deadline = Date().addingTimeInterval(10)
        func poll() {
            // The large-file question comes first, once per tab.
            if let sheet = chat.panel.attachedSheet, let ask = buttons(sheet).first(where: { $0.title == String(localized: "Ask Anyway") }) {
                OwlCheck.click(ask)
                OwlCheck.after(0.5) { poll() }
                return
            }
            if let sheet = chat.panel.attachedSheet { check(true, "over the limit, a sheet asks first"); OwlCheck.after(0.3) { then(sheet) }; return }
            if Date() > deadline || !chat.running { check(false, "over the limit, a sheet asks first"); OwlCheck.finish(out); return }
            OwlCheck.after(0.05) { poll() }
        }
        OwlCheck.after(0.05) { poll() }
    }

    private static func views(_ v: NSView?) -> [NSView] { v.map { [$0] + $0.subviews.flatMap { views($0) } } ?? [] }
    private static func buttons(_ w: NSWindow) -> [NSButton] { views(w.contentView).compactMap { $0 as? NSButton } }
    private static func texts(_ w: NSWindow) -> [String] { views(w.contentView).compactMap { ($0 as? NSTextField)?.stringValue } }
}
