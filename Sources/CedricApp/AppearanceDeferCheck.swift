import AppKit
import CedricCore

/// Counts the whole-text attribute edits a text storage gets (an edit of
/// attributes only, over all of the text): the seam for the check below.
@MainActor
final class FullAttributeEditCounter {
    private(set) var count = 0
    init(_ storage: NSTextStorage) {
        nonisolated(unsafe) let watched = storage
        NotificationCenter.default.addObserver(forName: NSTextStorage.didProcessEditingNotification, object: watched, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated {
                let s = watched
                guard s.length > 0, s.editedMask.contains(.editedAttributes), !s.editedMask.contains(.editedCharacters),
                      s.editedRange.length >= s.length - 1 else { return }
                self?.count += 1
            }
        }
    }
}

/// CEDRIC_CHECK=appearancedefer (0.6.5): a theme or font change reaching a
/// tab that is not on screen waits (no whole-text attribute rewrite on a
/// hidden 20,000+ line log, whose TextKit element index that invalidated)
/// and is applied synchronously as the tab is shown, before the first frame.
/// Light/dark flips and a font size change; syntax colours, selection,
/// Writing Mode focus, split panes and the palette-driven view colours are
/// right after the flip, for the visible tab and for the deferred ones.
@MainActor
extension DevChecks {
    static func appearanceDeferCheck(_ app: AppDelegate) {
        let saved = Settings.shared.themeOverride
        Settings.shared.themeOverride = .light
        var log = ""
        log.reserveCapacity(30_000_000)
        for i in 0..<420_000 { log += "2026-12-02T07:00:00Z INFO worker-\(i % 32) request id=\(i) status=200\n" }
        let swiftBody = (0..<400).map { "let value\($0) = \"text\" // note \($0)" }.joined(separator: "\n") + "\n"
        let visible = app.open(write("visible.swift", swiftBody))!
        let bigTab = app.open(write("big.log", log))!
        let swiftHidden = app.open(write("hidden.swift", swiftBody))!
        let md = app.open(write("focus.md", "First paragraph, one line.\n\nSecond paragraph here.\n\nThird paragraph.\n"))!
        let others = (0..<6).map { app.open(write("small\($0).txt", "small tab \($0)\n"))! }
        for t in [visible, bigTab, swiftHidden, md] + others { sized(t) }
        let bigCounter = FullAttributeEditCounter(bigTab.textView.textStorage!)
        let swiftCounter = FullAttributeEditCounter(swiftHidden.textView.textStorage!)
        let visibleCounter = FullAttributeEditCounter(visible.textView.textStorage!)
        /// What a click on the tab does: select it in its group, then it becomes key.
        func show(_ tab: EditorWindowController) {
            if let w = tab.window, let g = w.tabGroup { g.selectedWindow = w }
            focus(tab)
            print("check: note: show \(tab.doc.displayName) selected=\(tab.window?.tabGroup?.selectedWindow === tab.window) key=\(tab.window?.isKeyWindow ?? false) shown=\(tab.isShownTab) tabs=\(tab.window?.tabGroup?.windows.count ?? -1) stale=\(tab.appearanceStale)")
        }
        func theme(_ t: EditorTheme?) {
            Settings.shared.themeOverride = t
            NotificationCenter.default.post(name: .cedricAppearanceChanged, object: nil)
        }
        func fg(_ tab: EditorWindowController, at i: Int = 0) -> NSColor? {
            tab.textView.textStorage?.attribute(.foregroundColor, at: i, effectiveRange: nil) as? NSColor
        }
        func samePaint(_ a: NSColor?, _ b: NSColor) -> Bool {
            guard let a = a?.usingColorSpace(.sRGB), let b = b.usingColorSpace(.sRGB) else { return false }
            return abs(a.redComponent - b.redComponent) + abs(a.greenComponent - b.greenComponent) + abs(a.blueComponent - b.blueComponent) < 0.02
        }
        let darkP = EditorTheme.dark.palette(systemIsDark: true)
        let lightP = EditorTheme.light.palette(systemIsDark: false)
        var visibleApplies0 = 0, visibleFull0 = 0, applies0 = 0, hiddenSwiftApplies0 = 0, bigFull0 = 0
        let steps: [Step] = [
            sync {
                show(visible)
                expect(bigTab.largeReason != nil, "the log is a large document", "\(String(describing: bigTab.largeReason))")
                expect(!bigTab.isShownTab && visible.isShownTab, "the log is a hidden tab, the swift file is shown")
                expect(!bigTab.appearanceStale, "nothing stale to start")
                swiftHidden.textView.setSelectedRange(NSRange(location: 4, length: 6))
                var w = md.editing.writing; w.focus = true; md.setWriting(w)
            },
            sync {
                applies0 = bigTab.appearanceApplies
                hiddenSwiftApplies0 = swiftHidden.appearanceApplies
                bigFull0 = bigCounter.count
                visibleApplies0 = visible.appearanceApplies
                visibleFull0 = visibleCounter.count
                theme(.dark)
            },
            sync {
                expect(bigTab.appearanceStale && bigTab.appearanceApplies == applies0, "flip: the hidden log's appearance is deferred",
                       "stale \(bigTab.appearanceStale) applies \(bigTab.appearanceApplies)/\(applies0)")
                expect(bigCounter.count == bigFull0, "flip: zero whole-text attribute rewrites on the hidden log", "\(bigCounter.count - bigFull0)")
                expect(swiftHidden.appearanceStale && swiftCounter.count == 0, "flip: the hidden swift tab did no rewrite either", "\(swiftCounter.count)")
                expect(!visible.appearanceStale && visible.appearanceApplies > 1, "flip: the visible tab applied it")
                expect(samePaint(visible.textView.backgroundColor, NSColor(hex: darkP.background)), "flip: the visible tab is dark")
                let passes = visibleCounter.count - visibleFull0, runs = visible.appearanceApplies - visibleApplies0
                print("check: note: visible tab: \(passes) whole-text attribute passes in \(runs) applyAppearance runs")
                expect(runs > 0 && passes <= runs, "flip: the visible tab makes at most one whole-text pass per apply (was two)", "\(passes) in \(runs)")
                expect(!visible.doc.isDirty && visible.appearanceWholePassesSkipped >= 1, "flip: the visible tab stays clean and skipped the duplicate pass",
                       "dirty \(visible.doc.isDirty) skipped \(visible.appearanceWholePassesSkipped)")
                expect(bigTab.window?.appearance == Settings.shared.windowAppearance, "flip: the hidden tab's window appearance is set")
            },
            sync { show(bigTab) },
            sync {
                expect(!bigTab.appearanceStale && bigTab.appearanceApplies == applies0 + 1, "showing the log applies the appearance once",
                       "stale \(bigTab.appearanceStale) applies \(bigTab.appearanceApplies)")
                expect(samePaint(fg(bigTab), NSColor(hex: darkP.foreground)), "the log's text is the dark text colour")
                expect(samePaint(bigTab.textView.backgroundColor, NSColor(hex: darkP.background)), "the log's background is dark")
                print("check: note: log whole-text attribute edits at show: \(bigCounter.count - bigFull0)")
                theme(.light)
            },
            sync {
                expect(!bigTab.appearanceStale && samePaint(fg(bigTab), NSColor(hex: lightP.foreground)), "the shown log follows a flip back at once")
                show(swiftHidden)
            },
            sync {
                // swiftHidden: dark (flip 1), light (flip 3) both while hidden: one apply on show.
                expect(!swiftHidden.appearanceStale && swiftHidden.appearanceApplies > hiddenSwiftApplies0, "showing the swift tab applies the appearance")
                expect(samePaint(fg(swiftHidden, at: 0), NSColor(hex: lightP.color(for: .keyword))), "syntax: the keyword has the keyword colour after a deferred flip")
                expect(samePaint(fg(swiftHidden, at: 12), NSColor(hex: lightP.foreground)) || !samePaint(fg(swiftHidden, at: 12), NSColor(hex: lightP.color(for: .keyword))),
                       "syntax: plain text is not painted as a keyword")
                expect(swiftHidden.textView.selectedRange() == NSRange(location: 4, length: 6), "the selection is kept", "\(swiftHidden.textView.selectedRange())")
                expect(samePaint(swiftHidden.textView.selectedTextAttributes[.backgroundColor] as? NSColor, NSColor(hex: lightP.selection)),
                       "the selection colour is the theme's")
                theme(.dark)
            },
            sync { show(md) },
            sync {
                expect(!md.appearanceStale, "the markdown tab applied when shown")
                expect(!md.focusDimmedRanges(in: md.textView).isEmpty, "focus mode still dims after a deferred flip", "\(md.focusDimmedRanges(in: md.textView))")
                expect(samePaint(fg(md), NSColor(hex: darkP.foreground)), "the markdown text is the dark colour")
            },
            sync {
                show(visible)
                applies0 = bigTab.appearanceApplies
                bigFull0 = bigCounter.count
                Settings.shared.fontSizeOverride = 19
            },
            sync {
                expect(bigTab.appearanceStale && bigTab.appearanceApplies == applies0, "font size: the hidden log defers")
                expect(bigCounter.count == bigFull0, "font size: zero whole-text attribute rewrites on the hidden log", "\(bigCounter.count - bigFull0)")
                show(bigTab)
            },
            sync {
                let f = bigTab.textView.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
                expect(!bigTab.appearanceStale && f?.pointSize == 19, "font size: showing the log applies the new size", "\(String(describing: f?.pointSize))")
                Settings.shared.fontSizeOverride = nil
            },
            sync {
                show(visible)
                visible.splitPanes(sideBySide: true, ratio: 0.5, focusSecond: false)
                theme(.light)
            },
            sync {
                let bgs = visible.panes.map { $0.textView.backgroundColor }
                expect(visible.panes.count == 2 && bgs.allSatisfy { samePaint($0, NSColor(hex: lightP.background)) }, "split: both panes have the new background")
                expect(visible.panes.allSatisfy { samePaint($0.textView.insertionPointColor, NSColor(hex: lightP.caret)) }, "split: both carets")
                visible.unsplit()
                swiftHidden.splitPanes(sideBySide: true, ratio: 0.5, focusSecond: false)
                show(visible)
                theme(.dark)
            },
            sync {
                expect(swiftHidden.appearanceStale, "a hidden tab split while stale stays stale")
                show(swiftHidden)
            },
            sync {
                expect(!swiftHidden.appearanceStale && swiftHidden.panes.count == 2
                       && swiftHidden.panes.allSatisfy { samePaint($0.textView.backgroundColor, NSColor(hex: darkP.background)) },
                       "split + stale: shown, both panes dark")
                swiftHidden.unsplit()
                theme(saved)
            },
        ]
        run(steps)
    }
}
