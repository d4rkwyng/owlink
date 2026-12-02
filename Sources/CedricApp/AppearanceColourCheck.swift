import AppKit
import CedricCore

/// CEDRIC_CHECK=appearancecolour (0.6.5): after a VISIBLE Light/Dark flip the
/// text's foreground colour is the new theme's at the start, middle and end
/// of the text, so the applyAppearance skip of the whole-text setAttributes
/// (font kept, colorizer unpaused: recolorAll paints everything) never leaves
/// the old colour behind. Cases: a 27 MB many-line log and a 4.5 MB single-line
/// JSON (both large mode: colorizer paused, so no skip), a plain-text file
/// with no grammar, files just under and just over the large-mode line limit,
/// a large file with the extras turned on anyway (unpaused), and a flip that
/// lands while the colorizer has a viewport pass queued after an edit.
@MainActor
extension DevChecks {
    static func appearanceColourCheck(_ app: AppDelegate) {
        let saved = Settings.shared.themeOverride
        Settings.shared.themeOverride = .light
        var log = ""
        log.reserveCapacity(30_000_000)
        for i in 0..<420_000 { log += "2026-12-02T07:00:00Z INFO worker-\(i % 32) request id=\(i) status=200\n" }
        var json = "[" 
        json.reserveCapacity(4_700_000)
        var n = 0
        while json.utf8.count < 4_500_000 { json += "{\"id\":\(n),\"name\":\"item \(n)\",\"ok\":true},"; n += 1 }
        json += "{\"end\":null}]"
        func lines(_ count: Int) -> String { (0..<count).map { "plain line \($0) of some text" }.joined(separator: "\n") + "\n" }
        let bigLog = app.open(write("big.log", log))!
        let bigJSON = app.open(write("one-line.json", json))!
        let plain = app.open(write("plain.txt", lines(5_000)))!
        /// Short lines up to `chars` UTF-16 units in all (the size limit is 25,000,000).
        func chars(_ n: Int) -> String {
            let line = "plain line of some ordinary text, 0123456789\n"   
            var s = String(repeating: line, count: n / line.utf16.count)
            let rest = n - s.utf16.count
            if rest > 1 { s += String(repeating: "x", count: rest - 1) + "\n" }
            return s
        }
        let under = app.open(write("under.txt", chars(24_990_000)))!
        let over = app.open(write("over.txt", chars(25_010_000)))!
        let longUnder = app.open(write("long-under.txt", lines(50) + String(repeating: "y", count: 19_990) + "\n" + lines(50)))!
        let longOver = app.open(write("long-over.txt", lines(50) + String(repeating: "z", count: 20_010) + "\n" + lines(50)))!
        let anyway = app.open(write("anyway.txt", chars(25_010_000)))!
        let edit = app.open(write("edit.txt", lines(300)))!
        let all = [bigLog, bigJSON, plain, under, over, longUnder, longOver, anyway, edit]
        for t in all { sized(t) }
        let darkP = EditorTheme.dark.palette(systemIsDark: true)
        let lightP = EditorTheme.light.palette(systemIsDark: false)
        func show(_ tab: EditorWindowController) {
            if let w = tab.window, let g = w.tabGroup { g.selectedWindow = w }
            focus(tab)
        }
        func theme(_ t: EditorTheme?) {
            Settings.shared.themeOverride = t
            NotificationCenter.default.post(name: .cedricAppearanceChanged, object: nil)
        }
        func same(_ a: NSColor?, _ b: NSColor) -> Bool {
            guard let a = a?.usingColorSpace(.sRGB), let b = b.usingColorSpace(.sRGB) else { return false }
            return abs(a.redComponent - b.redComponent) + abs(a.greenComponent - b.greenComponent) + abs(a.blueComponent - b.blueComponent) < 0.02
        }
        /// The foreground at the start, middle and end of the whole text, and a few more spots.
        func assertFg(_ tab: EditorWindowController, _ p: EditorPalette, _ what: String) {
            guard let s = tab.textView.textStorage, s.length > 10 else { expect(false, "\(what): has text"); return }
            let spots = [0, 1, s.length / 4, s.length / 2, 3 * s.length / 4, s.length - 2, s.length - 1]
            var bad: [Int] = []
            for i in spots where !same(s.attribute(.foregroundColor, at: i, effectiveRange: nil) as? NSColor, NSColor(hex: p.foreground)) { bad.append(i) }
            expect(bad.isEmpty, "\(what): foreground is the theme's at start, middle and end", "wrong at \(bad) of \(s.length)")
        }
        var steps: [Step] = [sync { theme(.light) }]
        for (name, tab) in [("27 MB log", bigLog), ("4.5 MB one-line JSON", bigJSON), ("plain 5,000-line txt", plain),
                            ("24.99M-char txt", under), ("25.01M-char txt", over),
                            ("19,990-char line", longUnder), ("20,010-char line", longOver)] {
            steps += [
                sync {
                    show(tab)
                    print("check: note: \(name): large=\(String(describing: tab.largeReason)) paused=\(tab.colorizer.paused) chunks=\(tab.textView.contentStorage?.chunkLimit != nil) len=\(tab.textView.textStorage?.length ?? 0)")
                    assertFg(tab, lightP, "\(name) light, before")
                    theme(.dark)
                },
                sync { assertFg(tab, darkP, "\(name) visible Light to Dark"); theme(.light) },
                sync { assertFg(tab, lightP, "\(name) visible Dark to Light"); theme(.dark) },
                sync { assertFg(tab, darkP, "\(name) visible Light to Dark again"); theme(.light) },
                sync { assertFg(tab, lightP, "\(name) back to light") },
            ]
        }
        steps += [
            sync {
                expect(bigLog.largeReason != nil && bigLog.colorizer.paused, "the 27 MB log is large and paused")
                expect(bigJSON.largeReason != nil && bigJSON.colorizer.paused, "the 4.5 MB one-line JSON is large and paused")
                expect(!plain.colorizer.paused && plain.largeReason == nil, "plain.txt is not large")
                expect(under.largeReason == nil && !under.colorizer.paused, "24.99M chars is under the size limit", "\(String(describing: under.largeReason))")
                expect(over.largeReason == .size && over.colorizer.paused, "25.01M chars is over the size limit", "\(String(describing: over.largeReason))")
                expect(longUnder.largeReason == nil && !longUnder.colorizer.paused, "a 19,990-char line is under the line limit", "\(String(describing: longUnder.largeReason))")
                expect(longOver.largeReason == .longLine && longOver.colorizer.paused, "a 20,010-char line is over the line limit", "\(String(describing: longOver.largeReason))")
            },
            // Large file, extras turned on anyway: colorizer unpaused, so the skip applies.
            sync { show(anyway); theme(.light); anyway.turnOnExtras() },
            sync { expect(!anyway.colorizer.paused, "anyway: extras on, colorizer running"); assertFg(anyway, lightP, "anyway light"); theme(.dark) },
            sync { assertFg(anyway, darkP, "anyway (unpaused large) Light to Dark"); theme(.light) },
            sync { assertFg(anyway, lightP, "anyway (unpaused large) Dark to Light") },
            // A flip landing with a colouring pass still queued after an edit.
            sync {
                show(edit)
                let tv = edit.textView
                tv.setSelectedRange(NSRange(location: tv.textStorage!.length, length: 0))
                tv.insertText("typed just before the flip\n", replacementRange: tv.selectedRange())
                theme(.dark)   // the viewport pass from the edit is still queued
                assertFg(edit, darkP, "edit then flip, same turn")
            },
            sync { assertFg(edit, darkP, "edit then flip, after the queued pass"); theme(.light); tvType(edit) },
            sync { assertFg(edit, lightP, "flip then edit, after the queued pass"); theme(saved) },
        ]
        func tvType(_ tab: EditorWindowController) {
            let tv = tab.textView
            tv.setSelectedRange(NSRange(location: 0, length: 0))
            tv.insertText("more ", replacementRange: tv.selectedRange())
        }
        run(steps)
    }
}
