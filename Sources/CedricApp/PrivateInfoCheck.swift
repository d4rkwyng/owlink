import AppKit
import CedricCore

/// CEDRIC_CHECK=privateinfo: Cedric › Check for Private Info… lists what is in the file, Show Me selects it, Hide All
/// is one undo step that leaves possible names, and a text that changed meanwhile isn't touched.
@MainActor
extension DevChecks {
    static func privateInfoCheck(_ app: AppDelegate) {
        let text = """
        Patient John Okafor was seen on Monday.
        Mail priya@example.com or call (415) 555-0132.
        Ship to 1600 Example Avenue, Springfield, IL 62701.
        Card 4111 1111 1111 1111, SSN 078-05-1120.
        password = "tr0ub4dor&3"

        """
        let tab = app.open(write("private.txt", text))!
        sized(tab)
        let tv = tab.textView
        var c: CheckDocumentController { tab.privateInfoPanel! }
        let listed = until("the check ends") { tab.privateInfoPanel.map { $0.checking == nil } ?? false }
        run([
            sync {
                focus(tab)
                NSApp.sendAction(#selector(AppDelegate.privateInfoMenu(_:)), to: nil, from: nil)
                expect(tab.privateInfoPanel?.panel.isVisible == true, "the menu opens the panel")
                expect(!c.fixAllButton.isEnabled, "nothing to hide while it checks")
            },
            listed,
            sync {
                let ids = c.findings.map { $0.id.replacingOccurrences(of: "private.", with: "") }
                expect(ids == ["name", "email", "phone", "address", "card", "socialSecurity", "secret"], "what is listed", "\(ids)")
                expect(c.fixAllButton.title == "Hide All (6)", "Hide All counts all but the name", c.fixAllButton.title)
                c.showMe(nil)
                expect((tv.string as NSString).substring(with: tv.selectedRange()) == "John Okafor", "Show Me selects the finding")
            },
            { next in snapshot("privateinfo", window: c.panel)(next) },
            sync {
                c.fixAllSafe(nil)
                expect(tv.string.contains("John Okafor") && tv.string.contains("Mail [email] or call [phone].")
                    && tv.string.contains("Card [card number], SSN [social security number].") && tv.string.contains("password = \"[secret]\""),
                       "Hide All", tv.string)
            },
            listed,
            sync {
                expect(c.findings.map(\.id) == ["private.name"], "only the name is left")
                tv.undoManager?.undo()
                expect(tv.string == text, "one undo brings everything back", tv.string)
                c.refresh()
            },
            listed,
            sync {
                tv.insertText("Dear all, ", replacementRange: NSRange(location: 0, length: 0))
                let before = tv.string
                c.fixIt(nil)
                expect(tv.string == before, "a finding that moved is not replaced")
            },
            listed,
            sync {
                expect(c.findings.first?.range?.location == 18, "the list is made again", "\(String(describing: c.findings.first?.range))")
                c.done(nil)
                expect(tab.privateInfoPanel == nil, "Done closes it")
            },
        ])
    }
}
