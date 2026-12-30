import AppKit
import CedricCore
import CedricAI

/// CEDRIC_CHECK=onlineai: an online service is turned on only by Allow in its setup, a question with private info
/// asks before anything is sent, and Cancel and Stop send nothing. The service is a closed port on this Mac, and the
/// key is kept in memory (`ServerLogins.usesKeychain` is false in a check).
@MainActor
extension DevChecks {
    static func onlineAICheck(_ app: AppDelegate) {
        guard DevEnvironment.values["CEDRIC_AI_DEFAULTS"]?.hasPrefix("cedric-check-") == true else {
            expect(false, "isolated run: CEDRIC_AI_DEFAULTS isn't a check's own suite")
            finish()
            return
        }
        LocalAISettings(enabled: false, backend: .builtIn).save(to: AIStore.defaults)
        AskCedricEngine.invalidate()
        let restore = keepDefaults(["owlHintSource", "owlChat", SettingsPane.defaultsKey])
        Settings.shared.owlChat = true
        let tab = app.open(write("letter.txt", "Dear Priya,\nmail priya@example.com or call (415) 555-0132.\n"))!
        sized(tab)
        var ai: AISettingsSection { SettingsWindowController.shared!.ai! }
        var window: NSWindow { SettingsWindowController.shared!.window! }
        func press(_ title: String, in sheet: NSWindow?) {
            func all(_ v: NSView) -> [NSView] { v.subviews + v.subviews.flatMap { all($0) } }
            let b = sheet?.contentView.map(all)?.compactMap { $0 as? NSButton }.first { $0.title == title }
            expect(b != nil, "the sheet has \(title)")
            b?.performClick(nil)
        }
        func pick(_ b: LocalAISettings.Backend) {
            ai.presetPopup.selectItem(at: LocalAISettings.Backend.allCases.firstIndex(of: b)!)
            ai.presetPopup.sendAction(ai.presetPopup.action, to: ai.presetPopup.target)
        }
        var chat: OwlChatPanel { tab.chatPanel() }
        var last: OwlChatEntry? { chat.docID.flatMap { OwlChatStore.shared.history($0).last } }
        let sheetUp = until("the settings sheet") { window.attachedSheet != nil }
        let sheetGone = until("the settings sheet closes") { window.attachedSheet == nil }
        let review = until("Cedric shows what he found") { chat.panel.attachedSheet != nil }
        let ended = until("the question ends") { !chat.running && chat.panel.attachedSheet == nil }
        run([
            sync { SettingsWindowController.show(pane: .cedric); pick(.online) },
            sheetUp,
            { next in snapshot("onlineai-setup.png", window: window.attachedSheet)(next) },
            sync { press("Allow", in: window.attachedSheet) },
            until("without a key it asks for one") { window.attachedSheet != nil && ai.setUpSheet?.problem.stringValue.isEmpty == false },
            sync { press("Cancel", in: window.attachedSheet) },
            sheetGone,
            sync {
                expect(ai.settings.backend == .builtIn && AIStore.load().backend == .builtIn, "Cancel changes nothing")
                expect(ai.presetPopup.indexOfSelectedItem == 0, "the menu goes back")
                pick(.online)
            },
            sheetUp,
            sync {
                let s = ai.setUpSheet!
                s.servicePopup.selectItem(at: OnlineService.allCases.firstIndex(of: .other)!)
                s.servicePopup.sendAction(s.servicePopup.action, to: s.servicePopup.target)
                s.addressField.stringValue = "https://127.0.0.1:9/v1"
                s.keyField.stringValue = "check-key"
            },
            { next in snapshot("onlineai-setup-other.png", window: window.attachedSheet)(next) },
            sync { press("Allow", in: window.attachedSheet) },
            sheetGone,
            until("Test Connection ends") { !ai.testing },
            sync {
                let s = AIStore.load()
                expect(s.enabled && s.backend == .online && !s.automaticChecks, "Allow turns it on, never automatic")
                expect(!OwlHub.shared.ai.isActive, "no hints from it")
                expect(ai.statusLabel.stringValue.contains("127.0.0.1"), "the status says it wasn't reached", ai.statusLabel.stringValue)
                expect(ai.lastAnnouncement == ai.statusLabel.stringValue, "VoiceOver hears it", ai.lastAnnouncement ?? "nil")
                // Apple Intelligence may become ready while Settings is open: opening the menu asks again.
                let apple = ai.presetPopup.item(at: LocalAISettings.Backend.allCases.firstIndex(of: .apple)!)!
                let now = apple.isEnabled
                apple.isEnabled = !now
                NotificationCenter.default.post(name: NSPopUpButton.willPopUpNotification, object: ai.presetPopup)
                expect(apple.isEnabled == now, "opening the engine menu shows what can be chosen now")
            },
            { next in snapshot("onlineai-settings.png", window: window)(next) },
            sync {
                var s = AIStore.load()
                s.model = "check-model"
                s.save(to: AIStore.defaults)
                AskCedricEngine.invalidate()
                window.close()
                focus(tab)
                expect(!tab.grammar.mayCheckWithAI, "no grammar check with it")
                tab.openAskCedric()
                expect(chat.footer.stringValue.hasPrefix("Online · 127.0.0.1"), "the panel says it is online", chat.footer.stringValue)
                expect(chat.transcript.string.contains("an online service"), "and where questions go", chat.transcript.string)
                chat.ask(question: "Who is this for?", action: nil)
            },
            review,
            { next in snapshot("onlineai-review.png", window: chat.panel.attachedSheet)(next) },
            sync { press("Cancel", in: chat.panel.attachedSheet) },
            ended,
            sync {
                expect(last?.text == "Canceled; nothing was sent.", "Cancel sends nothing", last?.text ?? "-")
                chat.ask(question: "Who is this for?", action: nil)
            },
            review,
            sync { chat.stop(nil) },
            ended,
            sync {
                expect(last?.text == "Stopped.", "Stop closes the sheet and sends nothing", last?.text ?? "-")
                chat.ask(question: "Who is this for?", action: nil)
            },
            review,
            sync { press("Hide and Send", in: chat.panel.attachedSheet) },
            ended,
            sync {
                expect(last?.text.contains("couldn’t reach 127.0.0.1") == true, "Hide and Send sends", last?.text ?? "-")
                // The section notes under an answer, by keyboard, and still in view after a long set of notes opens.
                let notes = OwlChatSection(first: 1, last: 40, text: (1...80).map { "Note \($0)." }.joined(separator: "\n"))
                OwlChatStore.shared.append(OwlChatEntry(role: .owl, text: "In short.", sections: [notes]), to: chat.docID!)
                chat.refresh()
                expect(chat.panel.makeFirstResponder(chat.transcript), "the conversation takes the keyboard")
                OwlCheck.key(chat.panel, "\r", code: 36, [])
                expect(chat.transcriptText.contains("▾ Section notes (1)") && chat.transcriptText.contains("Note 80."), "Return opens the section notes")
                let line = (chat.transcriptText as NSString).range(of: "▾ Section notes (1)")
                if line.location != NSNotFound, let lm = chat.transcript.layoutManager, let box = chat.transcript.textContainer {
                    let r = lm.boundingRect(forGlyphRange: lm.glyphRange(forCharacterRange: line, actualCharacterRange: nil), in: box)
                    expect(chat.transcript.visibleRect.intersects(r), "and their heading stays in view")
                }
                OwlCheck.key(chat.panel, " ", code: 49, [])
                expect(chat.transcriptText.contains("▸ Section notes (1)") && !chat.transcriptText.contains("Note 80."), "Space closes them")
                chat.panel.close()
                // Quiet ends by itself as Resume Hints ends it, so open files are looked at again.
                OwlHub.shared.startQuiet(for: 1)
                expect(OwlHub.shared.coordinator.isQuiet, "Quiet is on")
            },
            until("Quiet ended by itself") { OwlHub.shared.coordinator.quietUntil == nil },
            sync { restore() },
        ])
    }
}
