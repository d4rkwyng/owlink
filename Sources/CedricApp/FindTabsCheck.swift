import AppKit
import CedricCore

/// CEDRIC_CHECK=findtabs (Scripts/tools-check.sh): a slow search in one tab
/// doesn't hold up Find in another (each tab has its own find queue).
@MainActor
extension DevChecks {
    static func findTabsCheck(_ app: AppDelegate) {
        // 600,000 characters: the slow pattern may run for 3.5 s (FindEngine.timeLimit).
        let trap = String(repeating: "a", count: 60) + "!\n"
        guard let slow = app.open(write("slow.txt", trap + String(repeating: "filler line\n", count: 50_000))),
              let quick = app.open(write("quick.txt", "one\ntwo\none\n")) else { expect(false, "two tabs open"); finish(); return }
        func search(_ tab: EditorWindowController, _ pattern: String, regex: Bool) {
            tab.window?.makeKeyAndOrderFront(nil)
            tab.showFindBar(replace: false)
            tab.findBar.regexBox.state = regex ? .on : .off
            tab.findBar.findField.stringValue = pattern
            tab.findChanged()
        }
        run([
            sync { search(slow, "(a+)+$", regex: true) },
            // It starts after a pause in typing: wait for that, up to 3 s.
            { next in
                var n = 0
                @MainActor func poll() {
                    if slow.findToken != nil || n > 60 { next(); return }
                    n += 1
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { MainActor.assumeIsolated { poll() } }
                }
                poll()
            },
            sync {
                expect(slow.findToken != nil, "the slow search is running")
                search(quick, "one", regex: false)
            },
            { next in DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { MainActor.assumeIsolated { next() } } },
            sync {
                expect(slow.findToken != nil, "and still is")
                expect(quick.findBar.status.stringValue == "2 matches", "Find in another tab doesn't wait for it",
                       quick.findBar.status.stringValue.debugDescription)
                slow.cancelFind()
            },
        ])
    }
}
