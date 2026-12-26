import AppKit
import CedricCore

/// CEDRIC_CHECK=bigselection (Scripts/tools-check.sh): typing with a very
/// large selection. On macOS 15, NSTextView's typing statistics go through
/// the replaced text one character at a time, so Select All and one key in
/// a 5 MB log froze the app for over half a minute. The large selection must
/// be quick, and must type, undo and redo as a small one does.
@MainActor
extension DevChecks {
    static func bigSelectionCheck(_ app: AppDelegate) {
        func log(_ bytes: Int) -> String {
            var s = "", i = 0
            s.reserveCapacity(bytes + 100)
            while s.utf8.count < bytes { s += "2026-11-24T10:00:00Z INFO worker-\(i % 16) finished job \(i) in \(i % 97) ms\n"; i += 1 }
            return s
        }
        func open(_ name: String, _ text: String) -> EditorWindowController? {
            guard let tab = app.open(write(name, text)) else { expect(false, "\(name) opens"); return nil }
            tab.window?.makeKeyAndOrderFront(nil)
            tab.window?.makeFirstResponder(tab.textView)
            return tab
        }
        /// One run on `text` from `range`: what the text, the selection and Undo's name are after each step.
        func trace(_ name: String, _ text: String, _ keys: [String], from: Int, done: @escaping ([String], Double) -> Void) -> [Step] {
            var tab: EditorWindowController?
            var seen: [String] = [], worst = 0.0
            let count = (text as NSString).length
            func note(_ what: String) {
                guard let tv = tab?.textView else { return }
                let s = tv.string as NSString, sel = tv.selectedRange()
                // Places are counted from the end past the start, so that both sizes give the same words.
                func place(_ n: Int) -> String { n > count / 2 ? "end\(n - count)" : "\(n)" }
                let head = s.substring(to: min(24, s.length)), body = s as String == text ? "as opened" : head
                seen.append("\(what): \(body) length \(place(s.length)) caret \(place(sel.location)) to \(place(NSMaxRange(sel))) undo \(tv.undoManager?.undoActionName ?? "-")")
            }
            var steps: [Step] = [sync {
                tab = open(name, text)
                tab?.textView.setSelectedRange(NSRange(location: from, length: count - from))
            }]
            for k in keys {
                steps.append(sync {
                    let t0 = DevHooks.now()
                    type(k)
                    worst = max(worst, (DevHooks.now() - t0) * 1000)
                    note("type \(k)")
                })
            }
            for i in 1...2 {
                steps.append(sync { tab?.textView.undoManager?.undo(); note("undo \(i)") })
            }
            for i in 1...2 {
                steps.append(sync { tab?.textView.undoManager?.redo(); note("redo \(i)") })
            }
            steps.append(sync { done(seen, worst) })
            return steps
        }
        let small = log(1024), large = log(2 * 1024 * 1024)
        var steps: [Step] = []
        for (what, ext, keys, from) in [("typing over it", "log", ["x", "y"], 0), ("typing over all but the first line", "log", ["x", "y"], 30),
                                        ("a bracket around it", "swift", ["("], 0)] {
            var want: [String] = []
            steps += trace("small-\(from)\(keys[0] == "(" ? "b" : "").\(ext)", small, keys, from: from) { seen, _ in want = seen }
            steps += trace("large-\(from)\(keys[0] == "(" ? "b" : "").\(ext)", large, keys, from: from) { seen, ms in
                print(String(format: "check: \(what), 2 MB: %.0f ms", ms))
                expect(ms < 1000, "\(what): a 2 MB selection takes well under a second", String(format: "%.0f ms", ms))
                expect(seen == want && !want.isEmpty, "\(what): text, caret, Undo and Redo as with 1 KB", "\n  small \(want)\n  large \(seen)")
            }
        }
        run(steps)
    }
}
