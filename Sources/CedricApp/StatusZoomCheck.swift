import AppKit
import CedricCore

/// CEDRIC_CHECK=statuszoom (Scripts/tools-check.sh, 0.2.1): the status
/// bar's zoom is a pull-down (Zoom In, Zoom Out, Actual Size, 75–200 %)
/// that zooms the editor, and with the preview docked the editor's status
/// items stay under the editor column, a split editor's two panes too
/// (0.3.0). The Preview eye at the right end of the title bar, for every
/// language with a preview, in one place with the preview open or closed;
/// in full screen, which hides the title bar, in the status bar before the
/// language pull-down. Off at first; a click,
/// VoiceOver's press, ⌥⌘P, Detach, Attach and closing the detached window
/// all keep it in step; label, value and tooltip; both themes.
@MainActor
extension DevChecks {
    static func statusZoomCheck(_ app: AppDelegate) {
        let tab = app.open(write("zoom.md", "# Zoom\n\nText.\n"))!
        sized(tab)
        let bar = tab.statusBar
        let start = Settings.shared.fontSize
        func item(_ title: String) -> NSMenuItem? { bar.zoom.itemArray.dropFirst().first { $0.title == title } }
        /// Runs a pop-up item as a click does: its action up the responder chain.
        func choose(_ title: String) {
            guard let i = item(title), let a = i.action else { expect(false, "zoom item \(title)", "missing"); return }
            NSApp.sendAction(a, to: i.target, from: i)
        }
        var steps: [Step] = [], eyePlace: NSRect?
        let steps1: [Step] = [
            sync {
                focus(tab)
                Settings.shared.fontSize = Settings.defaultFontSize
                let titles = bar.zoom.itemArray.dropFirst().map(\.title)
                expect(titles == ["Zoom In", "Zoom Out", "Actual Size", "", "75%", "90%", "100%", "110%", "125%", "150%", "200%"],
                       "the zoom is a pull-down with Zoom In / Out, Actual Size and 75–200 %", "\(titles)")
                expect(!bar.zoom.isHidden && bar.zoom.titleOfSelectedItem == "100%" && bar.zoom.stringValue == "100%", "titled 100%",
                       bar.zoom.titleOfSelectedItem ?? "-")
                let keys = ["Zoom In", "Zoom Out", "Actual Size"].map { item($0).map { "\($0.keyEquivalent)\($0.keyEquivalentModifierMask == .command)" } ?? "-" }
                expect(keys == ["=true", "-true", "0true"], "showing ⌘+ ⌘− ⌘0", "\(keys)")
                expect(item("100%")?.state == .on && item("110%")?.state == .off, "a tick on the current size")
                choose("125%")
                expect(Settings.shared.fontSize == Settings.defaultFontSize * 1.25 && bar.zoom.stringValue == "125%",
                       "125% zooms the editor", "\(Settings.shared.fontSize) \(bar.zoom.stringValue)")
                choose("Zoom In")
                expect(Settings.shared.fontSize == Settings.defaultFontSize * 1.25 + 1, "Zoom In", "\(Settings.shared.fontSize)")
                choose("Zoom Out"); choose("Zoom Out")
                expect(Settings.shared.fontSize == Settings.defaultFontSize * 1.25 - 1, "Zoom Out", "\(Settings.shared.fontSize)")
                choose("Actual Size")
                expect(Settings.shared.fontSize == Settings.defaultFontSize && bar.zoom.stringValue == "100%", "Actual Size")
                // ⌘= is the View menu's, once: the pop-up only shows the shortcut.
                let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: tab.window?.windowNumber ?? 0,
                                         context: nil, characters: "=", charactersIgnoringModifiers: "=", isARepeat: false, keyCode: 24)
                expect(e.map { !bar.zoom.performKeyEquivalent(with: $0) } == true, "the pop-up leaves ⌘= to the View menu")
                tab.window?.layoutIfNeeded()
                expect(abs(bar.itemsFrame.maxX - bar.bounds.maxX) < 1, "no preview: the items reach the right edge",
                       "\(bar.itemsFrame) in \(bar.bounds)")
                tab.togglePreview()
            },
            snapshot("titleeye-markdown-on.png"),
            snapshot("statuszoom-docked.png"),
            sync {
                tab.window?.layoutIfNeeded()
                let column = tab.editorArea.frame
                let items = bar.itemsFrame
                expect(tab.previewVisible && column.maxX < bar.bounds.width - 100, "the preview is docked beside the editor", "\(column)")
                expect(abs(items.maxX - column.maxX) < 1 && items.minX >= column.minX - 1,
                       "the status items sit under the editor column, not under the preview", "items \(items) column \(column)")
                let zoom = bar.zoom.convert(bar.zoom.bounds, to: bar)
                expect(zoom.maxX <= column.maxX, "the zoom too", "\(zoom)")
                // 0.3.0: a split editor is one column for the status bar.
                tab.splitPanes(sideBySide: true, ratio: 0.5, focusSecond: true)
            },
            snapshot("statuszoom-split.png"),
            sync {
                tab.window?.layoutIfNeeded()
                let column = tab.editorArea.frame
                let items = bar.itemsFrame
                expect(tab.isSplit && tab.previewVisible && tab.editorArea !== tab.editorContainer, "split side by side, preview docked")
                expect(abs(items.maxX - column.maxX) < 1 && items.minX >= column.minX - 1 && column.maxX > tab.primaryPane.container.frame.maxX + 100,
                       "split: the status items span both panes, not the first pane or the preview", "items \(items) column \(column)")
                tab.unsplit()
            },
            sync {
                tab.window?.layoutIfNeeded()
                let column = tab.editorArea.frame
                expect(!tab.isSplit && abs(bar.itemsFrame.maxX - column.maxX) < 1, "unsplit: still under the editor column",
                       "items \(bar.itemsFrame) column \(column)")
                tab.togglePreview()
            },
        ]
        steps += steps1
        let steps2: [Step] = [
            sync {
                tab.window?.layoutIfNeeded()
                expect(abs(bar.itemsFrame.maxX - bar.bounds.maxX) < 1, "preview closed: back to the full width", "\(bar.itemsFrame)")
                Settings.shared.fontSize = start
                expect(tab.previewEye?.isHidden == false && bar.previewButton.isHidden, "Markdown: the eye is in the title bar, not the status bar")
                // Hidden for a language without a preview.
                let other = app.open(write("other.txt", "plain\n"))!
                sized(other)
                for l in [Language.plain, .swift, .json] {
                    other.setLanguage(l)
                    expect(other.previewEye?.isHidden != false && other.statusBar.previewButton.isHidden, "\(l.rawValue): no eye")
                }
                for l in Language.allCases where l.hasPreview {
                    other.setLanguage(l)
                    expect(other.previewEye?.isHidden == false && other.statusBar.previewButton.isHidden, "\(l.rawValue): the eye in the title bar")
                }
                other.setLanguage(.html)
                expect(other.previewEye?.isHidden == false, "a tab switched to HTML shows the eye")
                other.setLanguage(.csv)
                expect(other.previewEye?.isHidden == false, "a tab switched to CSV / TSV shows the eye")
                other.setLanguage(.swift)
                expect(other.previewEye?.isHidden == true, "and back in Swift it goes")
                other.doc.markSaved()
                other.window?.performClose(nil)
                TypingCheck.apply(TypingCheck.ThemeCase(name: "dark", theme: .dark, system: nil))
                let csv = app.open(write("status.csv", "name,city\nAnn,Oslo\nBo,Rome\n"))!
                sized(csv)
                focus(csv)
                csv.window?.layoutIfNeeded()
                expectCSVEye(csv, on: false, "CSV, dark")
                guard let eye = csv.previewEye?.eye else { return }
                expectEyePlace(csv, "CSV")
                eyePlace = eye.convert(eye.bounds, to: nil)
                expect(eye.toolTip == "Preview (⌥⌘P)", "tooltip with the menu's shortcut", eye.toolTip ?? "-")
                expect(csv.window?.appearance?.name == .darkAqua || csv.palette.isDark, "dark theme")
            },
            snapshot("statusbar-csv-dark-off.png"),
            sync {
                guard let csv = namedTab(app, "status.csv") else { return }
                guard let eye = csv.previewEye?.eye else { return }
                click(eye, at: NSPoint(x: eye.bounds.midX, y: eye.bounds.midY))
            },
            { next in DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { next() } },
            sync {
                guard let csv = namedTab(app, "status.csv") else { return }
                expect(csv.previewVisible && !csv.previewDetached && csv.previewPane?.renderer is CSVPreview, "CSV: a click on the eye docks the grid")
                expectCSVEye(csv, on: true, "CSV, dark, after a click")
                csv.window?.layoutIfNeeded()
                expectEyePlace(csv, "CSV docked")
                let now = csv.previewEye.map { $0.eye.convert($0.eye.bounds, to: nil) }
                expect(now == eyePlace, "the eye stays in one place when the preview opens", "\(String(describing: now)) \(String(describing: eyePlace))")
            },
            snapshot("statusbar-csv-dark-on.png"),
            sync {
                TypingCheck.apply(TypingCheck.ThemeCase(name: "light", theme: .light, system: nil))
                guard let csv = namedTab(app, "status.csv") else { return }
                csv.window?.layoutIfNeeded()
                expect(!csv.palette.isDark, "light theme")
                expectCSVEye(csv, on: true, "CSV, light")
            },
        ]
        steps += steps2
        let steps3: [Step] = [
            snapshot("statusbar-csv-light-on.png"),
            sync {
                guard let csv = namedTab(app, "status.csv") else { return }
                guard let eye = csv.previewEye?.eye else { return }
                click(eye, at: NSPoint(x: eye.bounds.midX, y: eye.bounds.midY))
                expect(!csv.previewVisible, "CSV: a second click hides the grid")
                expectCSVEye(csv, on: false, "CSV, light, second click")
                csv.window?.layoutIfNeeded()
            },
            snapshot("statusbar-csv-light-off.png"),
            sync {
                TypingCheck.apply(TypingCheck.ThemeCase(name: "dark", theme: .dark, system: nil))
                // TSV: VoiceOver's press, ⌥⌘P, Detach, Attach, closing the detached window.
                let tsv = app.open(write("status.tsv", "a\tb\n1,5\t2\n"))!
                sized(tsv)
                focus(tsv)
                tsv.window?.layoutIfNeeded()
                expect(tsv.doc.language == .csv, "a .tsv file is CSV / TSV", tsv.doc.language.rawValue)
                expectCSVEye(tsv, on: false, "TSV")
                _ = tsv.previewEye?.eye.accessibilityPerformPress()
                expect(tsv.previewVisible, "TSV: VoiceOver's press shows the grid")
                expectCSVEye(tsv, on: true, "TSV, VoiceOver press")
            },
            { next in DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { next() } },
            sync {
                guard let tsv = namedTab(app, "status.tsv") else { return }
                let grid = tsv.previewPane?.renderer as? CSVPreview
                expect(grid?.data.delimiter == 9, "TSV: the grid is tab-separated", "\(String(describing: grid?.data.delimiter))")
                focus(tsv)
                key("p", [.command, .option])
                expect(!tsv.previewVisible, "TSV: ⌥⌘P hides it")
                expectCSVEye(tsv, on: false, "TSV, ⌥⌘P")
                key("p", [.command, .option])
                expectCSVEye(tsv, on: true, "TSV, ⌥⌘P again")
                key("p", [.command, .option, .shift])
                expect(tsv.previewDetached, "TSV: ⇧⌥⌘P detaches it")
                expectCSVEye(tsv, on: true, "TSV, detached")
                tsv.attachPreview()
                expect(tsv.previewVisible && !tsv.previewDetached, "TSV: Attach docks it again")
                expectCSVEye(tsv, on: true, "TSV, attached")
                tsv.detachPreview()
                tsv.previewWindow?.window?.performClose(nil)
                expect(!tsv.previewVisible, "TSV: closing the detached window closes the preview")
                expectCSVEye(tsv, on: false, "TSV, detached window closed")
                for t in app.tabs where ["status.csv", "status.tsv"].contains(t.doc.fileURL?.lastPathComponent ?? "") {
                    t.doc.markSaved()
                    t.window?.performClose(nil)
                }
            },
        ]
        steps += steps3
        steps += pictureEyeSteps(app)
        // astra-883: both side panels open leave the counts little room.
        var narrow: EditorWindowController!
        steps.append(sync {
            narrow = app.open(write("counts.txt", String(repeating: "word word\n", count: 1200)))
            sized(narrow)
            focus(narrow)
        })
        steps.append { next in DispatchQueue.main.asyncAfter(deadline: .now() + 1) { MainActor.assumeIsolated { next() } } }
        let whole = "2,400 words · 1,200 lines · 12,000 characters"
        for (column, want) in [(CGFloat(700), whole), (450, "2,400 words"), (380, "…"), (365, "")] {
            steps.append(sync {
                let bar = narrow.statusBar
                bar.setInsets(left: bar.bounds.width - column, right: 0)
                bar.layoutSubtreeIfNeeded()
                expect(bar.counts.stringValue == whole && bar.counts.drawnText == want, "\(Int(column)) points: the counts in whole parts",
                       "\(bar.counts.drawnText) in \(bar.counts.bounds.width) of \(bar.counts.stringValue)")
            })
            steps.append(snapshot("statuszoom-counts-\(Int(column)).png"))
        }
        steps += narrowEyeSteps(app)
        steps += fullScreenEyeSteps(app)
        run(steps)
    }

    /// SVG and HTML files, in the dark theme: the text opens alone, and the
    /// eye shows the picture or page on white (a black drawing on the
    /// editor's dark color can't be seen), whole, and back to the text.
    private static func pictureEyeSteps(_ app: AppDelegate) -> [Step] {
        let svg = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"1600\" height=\"1600\" viewBox=\"0 0 16 16\">\n"
            + "  <circle cx=\"8\" cy=\"8\" r=\"6\"/>\n  <circle cx=\"6\" cy=\"7\" r=\"1.5\" fill=\"#fff\"/>\n  <circle cx=\"10\" cy=\"7\" r=\"1.5\" fill=\"#fff\"/>\n</svg>\n"
        let html = "<!doctype html>\n<title>Trip</title>\n<h1>Lantern Ridge</h1>\n<p>Bring a lamp.</p>\n"
        var steps: [Step] = []
        for (name, text, selector) in [("eye.svg", svg, "svg circle"), ("eye.html", html, "h1")] {
            steps += [
                sync {
                    TypingCheck.apply(TypingCheck.ThemeCase(name: "dark", theme: .dark, system: nil))
                    let t = app.open(write(name, text))!
                    sized(t)
                    focus(t)
                    t.window?.layoutIfNeeded()
                    expect(!t.previewVisible, "\(name): the text opens first")
                    expectCSVEye(t, on: false, name)
                    guard let eye = t.previewEye?.eye else { return }
                    if eye.isHidden { key("p", [.command, .option]) } else { click(eye, at: NSPoint(x: eye.bounds.midX, y: eye.bounds.midY)) }
                    expectCSVEye(t, on: true, "\(name), after a click")
                },
                { next in DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { next() } },
                { next in
                    guard let t = namedTab(app, name) else { next(); return }
                    previewJS(t, "(e => e ? [e.getBoundingClientRect().width > 0, document.documentElement.scrollWidth <= innerWidth].join() : 'none')(document.querySelector('\(selector)'))") { v in
                        expect((v as? String)?.hasPrefix("true") == true, "\(name): the preview draws it", "\(v ?? "nil")")
                        expect(v as? String == "true,true", "\(name): whole, nothing off the side", "\(v ?? "nil")")
                        expect(t.preview?.webView.value(forKey: "drawsBackground") as? Bool == true, "\(name): on white in the dark theme")
                        expect(t.preview?.allowJavaScript == false && t.preview?.allowNetwork == false, "\(name): scripts and network off")
                        next()
                    }
                },
                snapshot("titleeye-\(name.replacingOccurrences(of: ".", with: "-")).png"),
                sync {
                    guard let t = namedTab(app, name) else { return }
                    guard let eye = t.previewEye?.eye else { return }
                    if !eye.isHidden { click(eye, at: NSPoint(x: eye.bounds.midX, y: eye.bounds.midY)) }
                    expectCSVEye(t, on: false, "\(name), second click")
                    expect(t.text == text && !t.doc.isDirty, "\(name): the text is untouched")
                    t.doc.markSaved()
                    t.window?.performClose(nil)
                },
            ]
        }
        return steps
    }

    private static func namedTab(_ app: AppDelegate, _ name: String) -> EditorWindowController? {
        let t = app.tabs.first { $0.doc.fileURL?.lastPathComponent == name }
        if t == nil { expect(false, "the \(name) tab") }
        return t
    }

    /// The title bar's eye: shown, on or off with the preview,
    /// labelled Preview for VoiceOver with on/off as its value, tinted
    /// secondary (off) or label (on).
    private static func expectCSVEye(_ t: EditorWindowController, on: Bool, _ what: String) {
        guard let eye = t.previewEye?.eye else { expect(false, "\(what): the eye"); return }
        let value = eye.accessibilityValue() as? String
        expect(t.previewEye?.isHidden == false && !eye.isHiddenOrHasHiddenAncestor && eye.isEnabled, "\(what): the eye is shown")
        expect(t.previewVisible == on && (eye.state == .on) == on, "\(what): the eye is \(on ? "on" : "off")",
               "state \(eye.state.rawValue) preview \(t.previewVisible)")
        expect(eye.accessibilityLabel() == "Preview" && value == (on ? "on" : "off"), "\(what): VoiceOver hears Preview, \(on ? "on" : "off")",
               "\(eye.accessibilityLabel() ?? "-") \(value ?? "-")")
        expect(eye.contentTintColor == (on ? NSColor.labelColor : .secondaryLabelColor), "\(what): the eye's tint", "\(String(describing: eye.contentTintColor))")
    }

    /// The eye at the right end of the title bar: over no text, and nothing of the title's.
    private static func expectEyePlace(_ t: EditorWindowController, _ what: String) {
        guard let eye = t.previewEye?.eye, let w = t.window else { expect(false, "\(what): the eye"); return }
        expect(t.previewEye?.showsWord == true && eye.title == "Preview", "\(what): the word Preview beside the eye")
        if let c = eye.cell as? NSButtonCell {
            let image = c.imageRect(forBounds: eye.bounds), word = c.titleRect(forBounds: eye.bounds)
            expect(!image.isEmpty && image.maxX <= word.minX + 1, "\(what): the eye isn't drawn over the word", "\(image) \(word)")
        }
        let f = eye.convert(eye.bounds, to: nil), title = w.frame.height - 28
        expect(f.minY >= title - 1 && f.maxY <= w.frame.height && f.width >= 28 && f.height >= 20, "\(what): the eye is in the title bar", "\(f) in \(w.frame.size)")
        expect(w.frame.width - f.maxX < 14 && w.frame.width - f.maxX >= 4, "\(what): at its right end", "\(f) in \(w.frame.size)")
        expect(!f.intersects(w.contentLayoutRect), "\(what): it covers nothing of the text", "\(f) \(w.contentLayoutRect)")
    }

    /// A window too narrow for the file's name and the word: only the eye.
    private static func narrowEyeSteps(_ app: AppDelegate) -> [Step] {
        let name = "a rather long name for a small page.html"
        return [
            sync {
                let t = app.open(write(name, "<h1>Narrow</h1>\n"))!
                focus(t)
                t.window?.setContentSize(NSSize(width: 440, height: 400))
                t.window?.layoutIfNeeded()
                guard let a = t.previewEye, let w = t.window else { expect(false, "narrow: the eye"); return }
                let f = a.eye.convert(a.eye.bounds, to: nil)
                expect(!a.showsWord && a.eye.imagePosition == .imageOnly, "narrow: only the eye")
                expect(f.width < 50 && w.frame.width - f.maxX < 14, "narrow: still at the right end", "\(f) in \(w.frame.size)")
            },
            snapshot("titleeye-narrow.png"),
            sync {
                guard let t = namedTab(app, name) else { return }
                t.window?.setContentSize(NSSize(width: 900, height: 600))
                t.window?.layoutIfNeeded()
                expect(t.previewEye?.showsWord == true, "wide again: the word is back")
                t.doc.markSaved()
                t.window?.performClose(nil)
            },
        ]
    }

    /// Full screen hides the title bar: the status bar has the eye there.
    private static func fullScreenEyeSteps(_ app: AppDelegate) -> [Step] {
        [
            sync {
                let t = app.open(write("full.html", "<h1>Full</h1>\n"))!
                focus(t)
                t.window?.toggleFullScreen(nil)
            },
            { next in DispatchQueue.main.asyncAfter(deadline: .now() + 4) { next() } },
            sync {
                guard let t = namedTab(app, "full.html") else { return }
                expect(t.window?.styleMask.contains(.fullScreen) == true, "full screen")
                let low = t.statusBar.previewButton
                expect(!low.isHidden && low.state == .off, "full screen: the status bar shows the eye")
                click(low, at: NSPoint(x: low.bounds.midX, y: low.bounds.midY))
                expect(t.previewVisible && low.state == .on, "full screen: a click opens the preview")
            },
            snapshot("titleeye-fullscreen.png"),
            sync {
                guard let t = namedTab(app, "full.html") else { return }
                t.window?.toggleFullScreen(nil)
            },
            { next in DispatchQueue.main.asyncAfter(deadline: .now() + 4) { next() } },
            sync {
                guard let t = namedTab(app, "full.html") else { return }
                expect(t.statusBar.previewButton.isHidden && t.previewEye?.isHidden == false, "out of full screen: only the title bar's eye")
                expect(t.previewEye?.eye.state == .on, "and it is on")
                t.doc.markSaved()
                t.window?.performClose(nil)
            },
        ]
    }
}
