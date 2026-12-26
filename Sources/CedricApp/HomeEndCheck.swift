import AppKit
import CedricCore

/// CEDRIC_CHECK=homeend: Home and End in a 20,000-line file reach the text's start and end when the text's height changes
/// on the way (astra-908). In an active app AppKit scrolls there in steps and TextKit corrects its estimates meanwhile;
/// the check's app is inactive and jumps at once, a moment after the key, so the stop partway and the new height are made
/// here right after that jump.
@MainActor
extension DevChecks {
    static func homeEndCheck(_ app: AppDelegate) {
        let tab = app.open(write("homeend.swift", (0..<20_000).map { "func f\($0)(_ a: Int) -> Int { return a + \($0) } // note\n" }.joined()))!
        sized(tab)
        let tv = tab.textView, pane = tab.primaryPane
        func wait(_ s: Double) -> Step { { next in DispatchQueue.main.asyncAfter(deadline: .now() + s) { next() } } }
        func partway(_ part: CGFloat) {
            tv.scroll(NSPoint(x: 0, y: tv.frame.height * part))
            tv.setFrameSize(NSSize(width: tv.frame.width, height: tv.frame.height - 20_000))
        }
        func place() -> String { "line \(tab.topLine(in: pane)), y \(Int(tv.visibleRect.minY)) of \(Int(tv.frame.height))" }
        /// Presses End or Home and does `then` just after AppKit's jump, before the scroll counts as over (0.2 s).
        func press(_ end: Bool, then: @escaping @MainActor () -> Void) -> Step {
            { next in
                if end { tv.scrollToEndOfDocument(nil) } else { tv.scrollToBeginningOfDocument(nil) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { then(); next() }
            }
        }
        var kept = 0
        run([
            sync { focus(tab) }, wait(1),
            press(true) { partway(0.3) }, wait(1),
            sync {
                expect(tv.visibleRect.maxY >= tv.frame.height - 1 && tab.topLine(in: pane) > 19_800, "End reaches the text's end", place())
            },
            press(false) { partway(0.9) }, wait(1),
            sync {
                expect(tv.visibleRect.minY < 1, "Home reaches the text's start", place())
            },
            // Another key, a click or a jump on the way: the view stays where that puts it.
            press(true) {
                tv.doCommand(by: #selector(NSResponder.scrollPageUp(_:)))
                tv.scroll(NSPoint(x: 0, y: 5_000))
                kept = tab.topLine(in: pane)
            },
            wait(1),
            sync {
                expect(kept > 0 && abs(tab.topLine(in: pane) - kept) <= 1, "a key after End ends its scroll", "\(kept), \(place())")
            },
            sync { tv.setSelectedRange(NSRange(location: 0, length: 0)); tv.scrollRangeToVisible(NSRange(location: 0, length: 0)) },
            press(true) { key("x") },
            wait(1),
            sync { expect(tv.visibleRect.minY < 1_000 && tv.string.hasPrefix("x"), "typing after End shows the caret", place()) },
            press(true) { tab.scrollToLine(300) },
            wait(1),
            sync {
                expect(abs(tab.topLine(in: pane) - 300) <= 1, "so does a jump to a line", place())
            },
            press(true) {
                NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: pane.scrollView)
                tv.scroll(NSPoint(x: 0, y: 5_000))
            },
            wait(1),
            sync {
                expect(tv.visibleRect.minY < 10_000, "and the wheel", place())
                // Not under way any more: a new height or width keeps the top line.
                tab.scrollToLine(9_000)
            },
            wait(0.5),
            sync {
                guard let w = tab.window else { return }
                w.setContentSize(NSSize(width: (w.contentView?.frame.width ?? 900) - 250, height: w.contentView?.frame.height ?? 600))
            },
            wait(1),
            sync { expect(abs(tab.topLine(in: pane) - 9_000) <= 1, "resizing the window keeps the top line", place()) },
        ])
    }
}
