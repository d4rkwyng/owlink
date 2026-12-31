import AppKit
import CedricCore

/// In-process checks of the editor tools (Open Recent, Text Tools, Find
/// in Files, Compare, Follow File). Each one builds its own files in a
/// temp folder, drives the app with real key and mouse NSEvents sent
/// through NSApp (so they go through the menus' key equivalents and the
/// responder chain), checks the result, writes PNG snapshots and exits 0
/// (all passed) or 1. Scripts/tools-check.sh runs them all.
///
///   CEDRIC_CHECK=texttool|findinfiles|compare|follow|recent|large|replaceinfiles|folder|multicaret|folding|split|palette|quickopen|readable|contextbar|settings|…
///   CEDRIC_CHECK_OUT=/dir      where snapshots go (default: the temp folder)
@MainActor
enum DevChecks {
    /// One check step: it does its work, then calls `next`.
    typealias Step = (@escaping () -> Void) -> Void

    static var passed = 0, failed = 0
    static var out = URL(fileURLWithPath: NSTemporaryDirectory())
    static var dir = URL(fileURLWithPath: NSTemporaryDirectory())

    static func expect(_ ok: Bool, _ name: String, _ detail: @autoclosure () -> String = "") {
        if ok { passed += 1; print("check: PASS \(name)") } else { failed += 1; print("check: FAIL \(name) \(detail())") }
        fflush(stdout)
    }

    /// As `finish`, but through a normal quit (the session is saved), for
    /// checks that relaunch on what this run left.
    static func finishAndQuit() {
        print("check: done \(passed) passed, \(failed) failed")
        fflush(stdout)
        NSApp.terminate(nil)
    }

    static func finish() {
        print("check: done \(passed) passed, \(failed) failed")
        fflush(stdout)
        exit(failed == 0 && passed > 0 ? 0 : 1)
    }

    // MARK: Events

    static let keyCodes: [Character: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13,
        "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "=": 24, "0": 29, "o": 31, "u": 32, "i": 34, "p": 35, "l": 37,
        "j": 38, "k": 40, "n": 45, "m": 46, "\r": 36, " ": 49, "/": 44, "`": 50, "-": 27, ",": 43, ".": 47, "(": 25, ")": 29, "{": 33, "}": 30,
        "[": 33, "]": 30, "\\": 42, "\"": 39, "'": 39, "\t": 48, "\u{7f}": 51, ";": 41,
        Character(UnicodeScalar(UInt16(NSUpArrowFunctionKey))!): 126, Character(UnicodeScalar(UInt16(NSDownArrowFunctionKey))!): 125,
        Character(UnicodeScalar(UInt16(NSLeftArrowFunctionKey))!): 123, Character(UnicodeScalar(UInt16(NSRightArrowFunctionKey))!): 124,
        Character(UnicodeScalar(UInt16(NSF2FunctionKey))!): 120,
    ]

    static var frontWindow: NSWindow? {
        // Cedric's own windows (not, say, the Writing Tools affordance window).
        NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.orderedWindows.first { $0.isVisible && $0.windowController != nil }
    }

    static var notedInactive = false

    /// The main-menu item with this key equivalent, as AppKit matches it.
    static func menuItem(_ ch: String, _ mods: NSEvent.ModifierFlags) -> NSMenuItem? {
        var hit: NSMenuItem?
        func walk(_ m: NSMenu) {
            m.update()
            for i in m.items where hit == nil {
                if i.keyEquivalent.lowercased() == ch.lowercased(),
                   i.keyEquivalentModifierMask.union(i.keyEquivalent != i.keyEquivalent.lowercased() ? .shift : []) == mods {
                    hit = i
                }
                if let s = i.submenu { walk(s) }
            }
        }
        if let m = NSApp.mainMenu { walk(m) }
        return hit
    }

    /// A key press. With modifiers: a key equivalent. When Cedric is the
    /// active app the NSEvent goes through NSApp.sendEvent (menus, then
    /// the responder chain). When it isn't (screen locked, launched from a
    /// script) there is no key window and AppKit won't route a synthetic
    /// chord, so the matching menu item (checked to exist, and validated
    /// like AppKit does) sends its action along the front window's
    /// responder chain, as it would if that window were key. Without
    /// modifiers: the event goes to the front window's first responder.
    @discardableResult
    static func key(_ ch: String, _ mods: NSEvent.ModifierFlags = []) -> Bool {
        let w = frontWindow
        let code = keyCodes[Character(ch.lowercased())] ?? 0
        func event(_ type: NSEvent.EventType) -> NSEvent? {
            NSEvent.keyEvent(with: type, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                             windowNumber: w?.windowNumber ?? 0, context: nil, characters: ch, charactersIgnoringModifiers: ch.lowercased(),
                             isARepeat: false, keyCode: code)
        }
        // A function key (F2…) with no modifiers is a menu key equivalent too.
        let functionKey = ch.utf16.first.map { $0 >= 0xF700 && $0 <= 0xF8FF } ?? false
        if mods.isEmpty && !functionKey {
            guard let w, let down = event(.keyDown) else { return false }
            // Return in a sheet or alert: its default button.
            if ch == "\r", w.performKeyEquivalent(with: down) { return true }
            w.sendEvent(down)
            if let up = event(.keyUp) { w.sendEvent(up) }
            return true
        }
        guard let item = menuItem(ch, mods) else { expect(false, "a menu item has this shortcut", "\(mods.rawValue)+\(ch)"); return false }
        if NSApp.isActive, NSApp.keyWindow != nil, let down = event(.keyDown) {
            NSApp.sendEvent(typed(ch, mods) ?? down)
            if let up = event(.keyUp) { NSApp.sendEvent(up) }
            return true
        }
        if !notedInactive {
            notedInactive = true
            print("check: note: Cedric isn't the active app (no key window); shortcuts are matched to their menu item and sent along the front window's responder chain")
        }
        guard let action = item.action else { return false }
        var r: NSResponder? = w?.firstResponder
        while let cur = r, !cur.responds(to: action) {
            r = cur.nextResponder
            if r == nil, cur === w { r = w?.delegate as? NSResponder ?? w?.windowController }
        }
        let target: AnyObject? = item.target ?? r ?? NSApp.target(forAction: action, to: nil, from: item) as AnyObject?
        // Validate against that target, as AppKit does for the key window.
        if let v = target as? NSMenuItemValidation, !v.validateMenuItem(item) { return false }
        if let v = target as? NSUserInterfaceValidations, !v.validateUserInterfaceItem(item) { return false }
        return NSApp.sendAction(action, to: target, from: item)
    }

    /// Return in a sheet or alert: the key equivalent of its default
    /// button; when the window can't be key, a click on that button.
    static func pressReturn(in w: NSWindow) {
        guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: w.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                                       isARepeat: false, keyCode: 36) else { return }
        if w.isKeyWindow, w.performKeyEquivalent(with: e) { return }
        var buttons: [NSButton] = []
        func collect(_ v: NSView) {
            if let b = v as? NSButton, !(b is NSPopUpButton), b.bezelStyle == .push || b.keyEquivalent == "\r" { buttons.append(b) }
            v.subviews.forEach(collect)
        }
        w.contentView.map(collect)
        // The default button (an NSAlert's first button: the one that isn't Escape, until the sheet has been key).
        if let b = buttons.first(where: { $0.keyEquivalent == "\r" }) ?? buttons.first(where: { $0.keyEquivalent != "\u{1b}" }) {
            click(b, at: NSPoint(x: b.bounds.midX, y: b.bounds.midY))
        }
    }

    /// A shortcut's key press as the keyboard makes it; nil for a key not in
    /// `keyCodes`. AppKit doesn't match a shortcut with Shift from an event
    /// put together from its parts.
    static func typed(_ ch: String, _ mods: NSEvent.ModifierFlags) -> NSEvent? {
        guard let code = keyCodes[Character(ch.lowercased())],
              let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true) else { return nil }
        e.flags = CGEventFlags(rawValue: UInt64(mods.rawValue))
        return NSEvent(cgEvent: e)
    }

    /// Hands out the events waiting in the app's queue, as its own loop would, before a check looks at the result.
    static func sendQueuedEvents() {
        let until = Date().addingTimeInterval(0.06)
        while let e = NSApp.nextEvent(matching: .any, until: until, inMode: .default, dequeue: true) { NSApp.sendEvent(e) }
    }

    /// Lets the app's event loop run until `ready`, for up to 2 seconds. For
    /// a shortcut while a web view has the keyboard: WebKit asks the page
    /// first and hands the key back to the app a moment later.
    static func wait(until ready: () -> Bool) {
        let end = Date().addingTimeInterval(2)
        while !ready(), Date() < end { sendQueuedEvents() }
    }

    static func type(_ s: String) { for c in s { key(String(c)) } }

    /// A left click at `point` (view coordinates). The mouse-up is queued
    /// first so a control's tracking loop finds it.
    static func click(_ view: NSView, at point: NSPoint) {
        guard let w = view.window else { return }
        let p = view.convert(point, to: nil)
        let t = ProcessInfo.processInfo.systemUptime
        guard let down = NSEvent.mouseEvent(with: .leftMouseDown, location: p, modifierFlags: [], timestamp: t, windowNumber: w.windowNumber,
                                            context: nil, eventNumber: 1, clickCount: 1, pressure: 1),
              let up = NSEvent.mouseEvent(with: .leftMouseUp, location: p, modifierFlags: [], timestamp: t + 0.05, windowNumber: w.windowNumber,
                                          context: nil, eventNumber: 2, clickCount: 1, pressure: 0) else { return }
        NSApp.postEvent(up, atStart: false)
        if NSApp.isActive && w.isKeyWindow {
            w.sendEvent(down)
        } else {
            // An inactive window takes the first click to become key, which
            // it can't while the app isn't active: give the event to the view
            // under the point, as the window would.
            let root = w.contentView?.superview ?? w.contentView
            let hit = root?.hitTest(p)
            (hit ?? view).mouseDown(with: down)
        }
        // On macOS 26 and later a button only starts tracking there, and the mouse-up still waits in the app's queue.
        if view is NSButton { sendQueuedEvents() }
    }

    private final class Turn: @unchecked Sendable {
        let go: () -> Void
        init(_ go: @escaping () -> Void) { self.go = go }
    }

    /// Runs `steps` one after another, `gap` seconds apart (each step may
    /// be async: it calls `next` when done).
    static func run(_ steps: [Step], gap: Double = 0.3, quit: Bool = false) {
        var i = 0
        func step() {
            guard i < steps.count else { if quit { finishAndQuit() } else { finish() }; return }
            let s = steps[i]
            i += 1
            // An event through the app's event loop between steps: AppKit
            // closes the undo group of the previous step after it, as it
            // does after each key press a user types.
            if let e = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                          context: nil, subtype: 0, data1: 0, data2: 0) {
                NSApp.postEvent(e, atStart: false)
            }
            // From a timer, not a main-queue block: inside one, no other
            // main-queue work runs, so a step couldn't wait for the app's.
            let turn = Turn { s(step) }
            RunLoop.main.add(Timer(timeInterval: gap, repeats: false) { _ in MainActor.assumeIsolated { turn.go() } }, forMode: .common)
        }
        step()
    }

    static func sync(_ f: @escaping () -> Void) -> (@escaping () -> Void) -> Void { { next in f(); next() } }

    static func snapshot(_ name: String, window: NSWindow? = nil) -> (@escaping () -> Void) -> Void {
        { next in
            guard let w = window ?? frontWindow else { expect(false, "snapshot \(name)", "no window"); next(); return }
            let path = out.appendingPathComponent(name).path
            DevHooks.write(window: w, to: path) {
                expect(FileManager.default.fileExists(atPath: path), "snapshot \(name)", path)
                print("check: snapshot \(path)")
                next()
            }
        }
    }

    static func write(_ name: String, _ s: String) -> URL {
        let u = dir.appendingPathComponent(name)
        try? FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? s.write(to: u, atomically: true, encoding: .utf8)
        return u
    }

    // MARK: Entry

    static func start(_ name: String, _ app: AppDelegate) {
        let env = DevEnvironment.values
        dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("cedric-check-\(name)-\(getpid())", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        out = env["CEDRIC_CHECK_OUT"].map { URL(fileURLWithPath: $0) } ?? dir
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        NSApp.activate(ignoringOtherApps: true)
        for t in app.tabs { t.window?.setContentSize(NSSize(width: 1200, height: 720)) }
        switch name {
        case "texttool": textTool(app)
        case "findinfiles": findInFiles(app)
        case "compare": compare(app)
        case "follow": follow(app)
        case "recent": recent(app)
        case "recentrestore": run([sync { _ = restoreRecentSnapshot() ; expect(!FileManager.default.fileExists(atPath: recentSnapshot.path), "no recent-documents snapshot left over") }])
        case "large": largeDocument(app)
        case "git": gitCheck(app)
        case "replaceinfiles": replaceInFilesCheck(app)
        case "folder": folderCheck(app)
        case "tabwidths": tabWidthsCheck(app)
        case "multicaret": multiCaretCheck(app)
        case "statuszoom": statusZoomCheck(app)
        case "folding": foldingCheck(app)
        case "split": splitCheck(app)
        case "defaulteditor": defaultEditorCheck(app)
        case "palette": paletteCheck(app)
        case "quickopen": quickOpenCheck(app)
        case "wikilinks": wikiLinksCheck(app)
        case "tags": tagsCheck(app)
        case "contextbar": contextBarCheck(app)
        case "layouthang": layoutHangCheck(app)
        case "homeend": homeEndCheck(app)
        case "privateinfo": privateInfoCheck(app)
        case "onlineai": onlineAICheck(app)
        case "terminalhere": terminalHereCheck(app)
        case "writing": writingCheck(app)
        case "readable": readableWidthCheck(app)
        case "reflow": reflowCheck(app)
        case "writingrestore": writingRestoreCheck(app)
        case "settings": settingsCheck(app)
        case "splittyping": splitTypingCheck(app)
        case "bigselection": bigSelectionCheck(app)
        case "barshortcuts": barShortcutsCheck(app)
        case "findtabs": findTabsCheck(app)
        case "perfsafe": perfSafeCheck(app)
        case "spell": spellTypesCheck(app)
        case "spellopen": spellOpenCheck(app)
        case "appearancedefer": appearanceDeferCheck(app)
        case "appearancetime": appearanceTimeCheck(app)
        case "appearancecolour": appearanceColourCheck(app)
        case "filewatch": fileWatchCheck(app)
        case "filewatchperf": fileWatchPerfCheck(app)
        case "reloadundo": reloadUndoCheck(app)
        case "reloadplist": reloadPlistCheck(app)
        default:
            if !editingCheck(name, app), !pdfCheck(name, app), !imageCheck(name, app), !modelCheck(name, app), !aliasRevealCheck(name, app), !binaryCheck(name, app), !hexWave12Check(name, app), !readOnlyCheck(name, app), !fileNoticesCheck(name, app), !bigFileCheck(name, app), !bigOpenCheck(name, app), !sidebarClickCheck(name, app), !explorerCheck(name, app), !explorerPerfCheck(name, app) { print("check: unknown check \(name)"); exit(2) }
        }
    }

    static func sized(_ tab: EditorWindowController?) {
        tab?.window?.setContentSize(NSSize(width: 1200, height: 720))
    }

    // MARK: Text tools

    static func textTool(_ app: AppDelegate) {
        let json = #"{"name":"cedric","version":2,"tools":["sort","json",{"nested":true,"n":1.50}],"empty":{}}"#
        let list = app.open(write("list.txt", "pear\nzebra\napple\nmango\npear\n"))!
        let data = app.open(write("data.json", json + "\n"))!
        sized(data)
        let pretty = try! TextTools.apply(.jsonPrettyPrint, to: json + "\n")
        run([
            sync {
                data.window?.makeKeyAndOrderFront(nil)
                data.window?.makeFirstResponder(data.textView)
                key("j", [.control, .option, .command])
                expect(data.text == pretty, "⌃⌥⌘J pretty-prints JSON", data.text)
                expect(data.doc.isDirty, "the tab is now unsaved")
                expect(data.textView.undoManager?.undoActionName == TextTool.jsonPrettyPrint.displayName, "undo is named after the tool",
                       data.textView.undoManager?.undoActionName ?? "-")
            },
            sync {
                key("z", [.command])
                expect(data.text == json + "\n", "one ⌘Z restores the original", data.text)
                key("z", [.command, .shift])
                expect(data.text == pretty, "⇧⌘Z redoes it")
            },
            sync {
                list.window?.makeKeyAndOrderFront(nil)
                list.window?.makeFirstResponder(list.textView)
                // A partial selection from inside line 2 to inside line 3: widened to lines 2–3.
                list.textView.setSelectedRange(NSRange(location: 7, length: 6))
                key("s", [.control, .command])
                expect(list.text == "pear\napple\nzebra\nmango\npear\n", "⌃⌘S sorts the selected lines only", list.text)
                list.textView.setSelectedRange(NSRange(location: 0, length: 0))
            },
            // One step per key press, as when typed (each event is its own undo group).
            sync {
                key("r", [.control, .command])
                expect(list.text == "pear\napple\nzebra\nmango\n", "⌃⌘R removes duplicate lines (whole document)", list.text)
            },
            sync {
                key("u", [.control, .command])
                expect(list.text == "PEAR\nAPPLE\nZEBRA\nMANGO\n", "⌃⌘U upper-cases")
            },
            sync { key("z", [.command]); expect(list.text == "pear\napple\nzebra\nmango\n", "⌘Z undoes only the upper-casing", list.text) },
            sync { key("z", [.command]); expect(list.text == "pear\napple\nzebra\nmango\npear\n", "⌘Z again undoes only the de-duplication", list.text) },
            sync { key("z", [.command]); expect(list.text == "pear\nzebra\napple\nmango\npear\n", "⌘Z again undoes the sort", list.text) },
            sync {
                // Invalid JSON: an alert sheet, the text untouched.
                let before = list.text
                key("j", [.control, .option, .command])
                let sheet = list.window?.attachedSheet
                let alertText = sheet.flatMap { s in
                    (s.contentView?.subviews ?? []).compactMap { ($0 as? NSTextField)?.stringValue }.joined(separator: " | ")
                } ?? ""
                print("check: alert: \(alertText)")
                expect(sheet != nil && alertText.contains("Not valid JSON"), "invalid JSON shows an alert", alertText)
                expect(list.text == before, "invalid JSON leaves the text as it was")
                if let sheet { list.window?.endSheet(sheet) }
            },
            sync { data.window?.makeKeyAndOrderFront(nil) },
            snapshot("texttool-json-pretty.png"),
            // Tool output in a dark theme with a coloured palette: the
            // inserted text must be drawn in visible ink (the typing fix's
            // styling path), immediately and after highlighting.
            sync {
                TypingCheck.apply(TypingCheck.themes.first { $0.name == "dracula" }!)
                let dark = app.open(write("dracula.json", json + "\n"))!
                sized(dark)
                dark.window?.makeKeyAndOrderFront(nil)
                dark.window?.makeFirstResponder(dark.textView)
                TypingCheck.settle()
                key("j", [.control, .option, .command])
                expect(dark.text == pretty, "Dracula: ⌃⌥⌘J pretty-prints JSON", dark.text)
                expect(dark.textView.selectedRange() == NSRange(location: 0, length: 0),
                       "a whole-document tool leaves the caret at the start", "\(dark.textView.selectedRange())")
                let p = dark.palette
                let bgs = [p.background, p.currentLine]
                let tv = dark.textView
                let rects = TypingCheck.glyphRects(tv, NSRange(location: 0, length: (pretty as NSString).length))
                let now = TypingCheck.ink(tv, rects, backgrounds: bgs)
                expect(TypingCheck.visible(now, minPixels: 200), "Dracula: pretty-printed text visible immediately", TypingCheck.describe(now))
                TypingCheck.settle(0.3)
                let later = TypingCheck.ink(tv, rects, backgrounds: bgs,
                                            shot: out.appendingPathComponent("texttool-dracula-ink.png").path)
                expect(TypingCheck.visible(later, minPixels: 200), "Dracula: pretty-printed text visible after highlighting", TypingCheck.describe(later))
                TypingCheck.settle(0.2)
                let sp = TypingCheck.screenPath(tv, rects)
                expect(sp.ok, "Dracula: pretty-printed text has drawn screen layers", sp.detail)
            },
            snapshot("texttool-json-pretty-dracula.png"),
        ])
    }

    // MARK: Find in Files

    static func findInFiles(_ app: AppDelegate) {
        _ = write("src/main.swift", "import Foundation\n\nlet needle = \"haystack\"\nprint(needle)\n")
        _ = write("src/util/strings.swift", "// Needle helpers\nfunc findNeedle(in s: String) -> Bool { s.contains(\"needle\") }\n")
        _ = write("docs/notes.md", "# Notes\n\nA needle in the docs.\nNo match here.\n")
        _ = write("node_modules/dep/index.js", "module.exports = 'needle'\n")
        _ = write(".git/HEAD", "needle\n")
        _ = write("build/out.txt", "needle\n")
        var bin = Data("needle".utf8); bin.append(contentsOf: [0, 0, 1, 2])
        try? bin.write(to: dir.appendingPathComponent("src/blob.bin"))
        try? Data(repeating: 110, count: 21 * 1024 * 1024).write(to: dir.appendingPathComponent("docs/huge.log"))
        guard let main = app.open(dir.appendingPathComponent("src/main.swift")) else {
            expect(false, "src/main.swift opens"); finish(); return
        }
        main.window?.setContentSize(NSSize(width: 1300, height: 720))
        var steps: [Step] = []
        let steps1: [Step] = [
            sync {
                main.window?.makeKeyAndOrderFront(nil)
                key("f", [.command, .shift])
                if app.findInFiles?.isShown != true {
                    // The VMs (app active) sometimes drop a synthetic shifted ⌘-key; a real ⇧⌘F works there.
                    print("check: note: synthetic ⇧⌘F not taken; sending Find in Files…'s action")
                    app.findInFilesMenu(nil)
                }
                let p = app.findInFiles
                expect(p?.isShown == true && p?.window === main.window, "⇧⌘F docks the panel in the tab")
                expect(p?.folderField.stringValue == dir.appendingPathComponent("src").path, "folder defaults to the file's folder",
                       p?.folderField.stringValue ?? "-")
                // Search the whole tree.
                p?.folderField.stringValue = dir.path
                expect(main.window?.firstResponder is NSTextView && p.map { (main.window?.firstResponder as? NSView)?.isDescendant(of: $0) == true } == true,
                       "the query field has focus")
            },
            sync { type("needle") },
            { next in
                guard let p = app.findInFiles else { expect(false, "Find in Files is open"); next(); return }
                p.onFinished = { p.onFinished = nil; next() }
                key("\r")
            },
            sync {
                guard let p = app.findInFiles else { expect(false, "Find in Files is open"); return }
                let rows = p.results.map { "\($0.relativePath):\($0.line)" }
                print("check: results \(rows)")
                expect(p.queryField.stringValue == "needle", "typed query reached the field", p.queryField.stringValue)
                expect(rows == ["docs/notes.md:3", "src/main.swift:3", "src/main.swift:4", "src/util/strings.swift:1", "src/util/strings.swift:2"],
                       "results skip .git, node_modules, build, the binary and the 21 MB file", "\(rows)")
                expect(p.lastSummary?.skippedBinary == 1 && p.lastSummary?.skippedLarge == 1, "binary and big file counted as skipped")
                // Three file rows, each followed by its matches.
                expect(p.table.numberOfRows == 8, "three files and five matches in the list", "\(p.table.numberOfRows)")
            },
            snapshot("findinfiles-results.png"),
            { next in
                guard let p = app.findInFiles else { expect(false, "Find in Files is open"); next(); return }
                // Click row 6 (src/util/strings.swift:1, under its file row at 5).
                p.table.scrollRowToVisible(6)
                let r = p.table.rect(ofRow: 6)
                click(p.table, at: NSPoint(x: r.midX, y: r.midY))
                if p.table.selectedRow != 6 {
                    // NSTableView ignores a synthetic click in a window that
                    // can't become key (app inactive): select the row and send
                    // the table's click action, as the click would.
                    print("check: note: synthetic click not taken by the inactive table; sending its action for row 6")
                    p.table.selectRowIndexes([6], byExtendingSelection: false)
                    if let action = p.table.action { NSApp.sendAction(action, to: p.table.target, from: p.table) }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { next() }
            },
        ]
        steps += steps1
        let steps2: [Step] = [
            sync {
                let t = app.tabs.first { $0.doc.fileURL?.lastPathComponent == "strings.swift" }
                expect(t != nil, "clicking a result opens the file")
                if let t {
                    let sel = t.textView.selectedRange()
                    expect(t.lineIndex.line(containing: sel.location) == 0, "…at the matching line")
                    expect((t.text as NSString).substring(with: sel) == "Needle", "…with the match selected",
                           (t.text as NSString).substring(with: sel))
                    expect(app.findInFiles?.window === t.window, "the panel follows to the new tab")
                    t.window?.setContentSize(NSSize(width: 1300, height: 720))
                }
            },
            snapshot("findinfiles-opened.png"),
            { next in
                // Cancel: a big tree, stopped at once.
                for k in 0..<400 { _ = write("many/f\(k).txt", String(repeating: "needle line\n", count: 200)) }
                guard let p = app.findInFiles else { expect(false, "Find in Files is open"); next(); return }
                p.folderField.stringValue = dir.appendingPathComponent("many").path
                p.onFinished = {
                    p.onFinished = nil
                    expect(p.lastSummary?.cancelled == true || p.lastSummary?.truncated == true, "Stop cancels (or the 10,000 cap stops) a search",
                           "\(String(describing: p.lastSummary))")
                    expect(p.results.count <= 10_000, "never more than 10,000 results", "\(p.results.count)")
                    next()
                }
                p.startSearch()
                p.stopSearch()
            },
            { next in
                guard let p = app.findInFiles else { expect(false, "Find in Files is open"); next(); return }
                p.onFinished = {
                    p.onFinished = nil
                    expect(p.lastSummary?.truncated == true && p.results.count == 10_000, "80,000 hits cap at 10,000", "\(p.results.count)")
                    next()
                }
                p.startSearch()
            },
        ]
        steps += steps2
        run(steps)
    }

    // MARK: Compare

    static func compare(_ app: AppDelegate) {
        let a = """
        import Foundation

        struct Owl {
            let name: String
            var hoots = 0
            func greet() -> String { "Hoot, \\(name)" }
        }

        let owl = Owl(name: "Cedric")
        print(owl.greet())
        // end
        """
        let b = """
        import Foundation
        import AppKit

        struct Owl {
            let name: String
            var hoots = 3
            func greet() -> String { "Hoot hoot, \\(name)!" }
        }

        let owl = Owl(name: "Cedric")
        // end
        """
        let left = app.open(write("owl-v1.swift", a))!
        let right = app.open(write("owl-v2.swift", b))!
        _ = right
        run([
            sync {
                left.window?.makeKeyAndOrderFront(nil)
                key("c", [.command, .option])
                expect(left.window?.attachedSheet != nil, "⌥⌘C asks which tab to compare with")
            },
            sync {
                // Return picks the default (the other tab).
                if let sheet = left.window?.attachedSheet { pressReturn(in: sheet) }
            },
            sync {
                let c = app.compareWindows.last
                expect(c != nil, "a compare tab opened")
                guard let c else { return }
                c.window?.setContentSize(NSSize(width: 1200, height: 420))
                let kinds = c.diffView.rows.map(\.kind)
                let count = { (k: LineDiff.RowKind) in kinds.filter { $0 == k }.count }
                print("check: rows \(c.diffView.rows)")
                expect(count(.added) == 1 && count(.removed) == 1 && count(.changed) == 2, "1 added, 1 removed, 2 changed",
                       "added \(count(.added)) removed \(count(.removed)) changed \(count(.changed))")
                expect(c.window?.title == "owl-v1.swift ↔ owl-v2.swift", "titled with both names", c.window?.title ?? "-")
                expect(c.window?.tabGroup === left.window?.tabGroup, "opens as a tab beside the document")
            },
            { next in snapshot("compare.png", window: app.compareWindows.last?.window)(next) },
            // astra-91: an open comparison follows a change between light and dark.
            sync {
                guard let c = app.compareWindows.last else { return }
                let before = Settings.shared.themeOverride
                @MainActor func shows(_ t: EditorTheme, dark: Bool) -> Bool {
                    Settings.shared.themeOverride = t
                    NotificationCenter.default.post(name: .cedricAppearanceChanged, object: nil)
                    let want = NSColor(hex: t.palette(systemIsDark: dark).background)
                    return c.diffView.colors.background == want && c.diffView.enclosingScrollView?.backgroundColor == want
                        && c.window?.appearance?.name == (dark ? .darkAqua : .aqua)
                }
                expect(shows(.light, dark: false), "an open comparison turns light with the theme")
                expect(shows(.dark, dark: true), "and dark again")
                Settings.shared.themeOverride = before
                NotificationCenter.default.post(name: .cedricAppearanceChanged, object: nil)
            },
        ] + compareMediums(app, host: left))
    }

    /// Wave 11: astra-387 (approximate past the edit-distance limit), astra-390
    /// (horizontal scroll reaches a change at the end of a long line).
    static func compareMediums(_ app: AppDelegate, host: EditorWindowController) -> [Step] {
        func pixels(_ v: NSView) -> NSBitmapImageRep? {
            guard let rep = v.bitmapImageRepForCachingDisplay(in: v.visibleRect) else { return nil }
            v.cacheDisplay(in: v.visibleRect, to: rep)
            return rep
        }
        func differs(_ a: NSBitmapImageRep?, _ b: NSBitmapImageRep?) -> Int {
            guard let a, let b, a.pixelsWide == b.pixelsWide, a.pixelsHigh == b.pixelsHigh else { return -1 }
            var n = 0
            for y in 0..<a.pixelsHigh { for x in 0..<a.pixelsWide where a.colorAt(x: x, y: y) != b.colorAt(x: x, y: y) { n += 1 } }
            return n
        }
        var longCompare: CompareWindowController?
        var before: NSBitmapImageRep?
        let base: [Step] = [
            sync {
                let a = (0..<2002).map { "left \($0)" }.joined(separator: "\n")
                let b = (0..<2002).map { "right \($0)" }.joined(separator: "\n")
                app.showCompare(host: host, leftName: "big-a.txt", leftText: a, rightName: "big-b.txt", rightText: b)
                let sub = app.compareWindows.last?.window?.subtitle ?? "-"
                expect(sub.contains("approximate"), "astra-387: past the edit-distance limit, Compare says the result is approximate", sub)
                app.compareWindows.last?.window?.close()
                app.showCompare(host: host, leftName: "small-a.txt", leftText: "a\nb\nc", rightName: "small-b.txt", rightText: "a\nx\nc")
                let sub2 = app.compareWindows.last?.window?.subtitle ?? "-"
                expect(!sub2.contains("approximate") && sub2.contains("1 changed"), "astra-387: a small diff keeps its plain counts", sub2)
                app.compareWindows.last?.window?.close()
            },
            sync {
                let pad = String(repeating: "0123456789", count: 40)
                app.showCompare(host: host, leftName: "long-a.txt", leftText: pad + " LEFT-END\nshort\n",
                                rightName: "long-b.txt", rightText: pad + " RIGHT-END\nshort\n")
                longCompare = app.compareWindows.last
                guard let c = longCompare, let scroll = c.diffView.enclosingScrollView else { expect(false, "astra-390: long-line compare opened"); return }
                c.window?.setContentSize(NSSize(width: 900, height: 300))
                c.window?.layoutIfNeeded()
                let v = c.diffView
                expect(scroll.hasHorizontalScroller, "astra-390: Compare has a horizontal scroller")
                expect(v.frame.width > v.visibleRect.width + 1, "astra-390: a long line makes the compare wider than the pane",
                       "document \(v.frame.width) visible \(v.visibleRect.width)")
                before = pixels(v)
            },
            sync {
                guard let c = longCompare, let scroll = c.diffView.enclosingScrollView else { return }
                let v = c.diffView
                let maxX = v.frame.width - v.visibleRect.width
                v.scroll(NSPoint(x: maxX, y: 0))
                scroll.reflectScrolledClipView(scroll.contentView)
                expect(v.visibleRect.minX > 1, "astra-390: the compare scrolls sideways", "x \(v.visibleRect.minX) of \(maxX)")
                let after = pixels(v)
                expect(differs(before, after) > 200, "astra-390: scrolled sideways, the end of the long line is drawn",
                       "changed pixels \(differs(before, after))")
                // The end of the line is inside the scrolled view: the text
                // area of the left side reaches past the line's end.
                let attrs: [NSAttributedString.Key: Any] = [.font: v.font]
                let lineWidth = ((String(repeating: "0123456789", count: 40) + " LEFT-END") as NSString).size(withAttributes: attrs).width
                let half = floor(v.visibleRect.width / 2)
                let endX = v.numberWidth + lineWidth - v.visibleRect.minX
                expect(endX <= half - 4 && endX > v.numberWidth, "astra-390: fully scrolled, the left line's end is within its side", "end \(endX) half \(half)")
                // Scrolled all the way, the end of the line is drawn: dark
                // text pixels in the right part of the left side's first row.
                var ink = 0
                if let after {
                    let scale = CGFloat(after.pixelsWide) / v.visibleRect.width
                    for y in 0..<Int(v.lineHeight * scale) {
                        for x in Int((half * 0.5) * scale)..<Int((half - 4) * scale) {
                            if let c = after.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), c.redComponent + c.greenComponent + c.blueComponent < 1.5 { ink += 1 }
                        }
                    }
                }
                expect(ink > 20, "astra-390: fully scrolled, the end of the long line has visible text", "ink pixels \(ink)")
                if let after, let png = after.representation(using: .png, properties: [:]) {
                    try? png.write(to: out.appendingPathComponent("compare-long-scrolled.png"))
                }
                c.window?.close()
            },
        ]
        // Wave 13: astra-542, astra-734, astra-616.
        func kinds(_ c: CompareWindowController?) -> [LineDiff.RowKind] { c?.diffView.rows.map(\.kind) ?? [] }
        steps13 = [
            sync {
                app.showCompare(host: host, leftName: "nl-a.txt", leftText: "alpha\nbeta\n", rightName: "nl-b.txt", rightText: "alpha\nbeta")
                let c = app.compareWindows.last
                expect(kinds(c).filter { $0 != .same }.count == 1 && c?.diffView.right.last == LineDiff.noFinalNewlineMarker,
                       "astra-542: a final-newline difference shows in Compare", "\(kinds(c)) right \(c?.diffView.right ?? [])")
                c?.window?.close()
                app.showCompare(host: host, leftName: "nfc.txt", leftText: "one\ncaf\u{E9}\n", rightName: "nfd.txt", rightText: "one\ncafe\u{301}\n")
                let d = app.compareWindows.last
                expect(kinds(d) == [.same, .changed], "astra-542: lines that differ only in canonical equivalence show as changed", "\(kinds(d))")
                d?.window?.close()
                app.showCompare(host: host, leftName: "same-a.txt", leftText: "one\ntwo\n", rightName: "same-b.txt", rightText: "one\ntwo\n")
                let e = app.compareWindows.last
                expect(kinds(e) == [.same, .same], "astra-542: identical texts still compare equal", "\(kinds(e))")
                e?.window?.close()
            },
            sync {
                // astra-734: a Latin-1 file, edited here, rewritten as UTF-8 with BOM elsewhere.
                let url = dir.appendingPathComponent("wave13-latin1.txt")
                try? Data([0x63, 0x61, 0x66, 0xE9, 0x0A]).write(to: url)
                guard let tab = app.open(url) else { expect(false, "astra-734: Latin-1 file opened"); return }
                sized(tab)
                latin = tab
                expect(tab.text == "caf\u{E9}\n" && tab.doc.encoding != .utf8, "astra-734: opened as Latin-1", "\(tab.doc.encoding) \(tab.text)")
                focus(tab)
                tab.textView.setSelectedRange(NSRange(location: 4, length: 0))
                type("!")
                try? Data([0xEF, 0xBB, 0xBF] + Array("caf\u{E9} latte\n".utf8)).write(to: url)
                key("s", [.command])
            },
            sync {
                guard let tab = latin else { return }
                expect(tab.window?.attachedSheet != nil, "astra-734: ⌘S asks about the rewritten file")
                comparesBefore = app.compareWindows.count
                sheetButton(tab, "Compare")?.performClick(nil)
                expect(app.compareWindows.count == comparesBefore, "astra-616: Compare with Disk returns before the compare is prepared")
            },
            waitFor("astra-734: the disk compare", 5) { app.compareWindows.count > comparesBefore },
            sync {
                let c = app.compareWindows.last
                expect(c?.diffView.right == ["caf\u{E9} latte"], "astra-734: the disk side is decoded as the UTF-8 it now is", "\(c?.diffView.right ?? [])")
                c?.window?.close()
                if let tab = latin {
                    if tab.window?.attachedSheet != nil { sheetButton(tab, "Cancel")?.performClick(nil) }
                }
            },
        ]
        return base + steps13
    }

    static var steps13: [Step] = []
    static var latin: EditorWindowController?
    static var comparesBefore = 0

    // MARK: Follow

    static func follow(_ app: AppDelegate) {
        let log = write("app.log", (1...300).map { "2026-11-17 12:00:\(String(format: "%02d", $0 % 60)) INFO line \($0)" }.joined(separator: "\n") + "\n")
        let tab = app.open(log)!
        sized(tab)
        var writtenBefore = 0
        func append(_ s: String) {
            let fh = try! FileHandle(forWritingTo: log)
            fh.seekToEndOfFile()
            fh.write(Data(s.utf8))
            fh.closeFile()
        }
        var steps: [Step] = []
        // A conversion while following ends Follow: the next line would mark it saved, though nothing was written.
        for (name, convert) in [("line endings", { tab.convertLineEndingsWithUndo(to: .crlf) }),
                                ("encoding", { tab.convertEncoding(to: .utf8BOM) })] as [(String, () -> Void)] {
            steps.append(sync {
                tab.window?.makeKeyAndOrderFront(nil)
                tab.toggleFollow()
                expect(tab.isFollowing, "following, to convert the \(name)")
                convert()
                expect(!tab.isFollowing && tab.doc.isDirty, "converting the \(name) ends Follow, and the tab is unsaved")
                tab.textView.undoManager?.undo()
            })
            steps.append({ next in DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { next() } })
            steps.append(sync { expect(!tab.doc.isDirty, "the \(name) undone: clean again") })
        }
        let steps1: [Step] = [
            sync {
                tab.window?.makeKeyAndOrderFront(nil)
                key("t", [.command, .option])
                expect(tab.isFollowing, "⌥⌘T follows the file")
                expect(!tab.textView.isEditable, "the tab is read-only while following")
                expect(tab.isScrolledToBottom, "…and scrolled to the end")
            },
            { next in
                tab.commitDailyWords()
                writtenBefore = app.dailyWords.wordsToday
                append("2026-11-17 12:01:00 WARN appended one\n2026-11-17 12:01:01 ERROR appended two\n")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { next() }
            },
            sync {
                expect(tab.text.hasSuffix("ERROR appended two\n"), "appended lines show up", String(tab.text.suffix(60)))
                expect(tab.lineIndex.lineCount == 303, "line index follows", "\(tab.lineIndex.lineCount)")
                expect(!tab.doc.isDirty, "the tab stays clean")
                // astra-332
                tab.commitDailyWords()
                expect(app.dailyWords.wordsToday == writtenBefore, "followed lines don't count as words written today",
                       "\(app.dailyWords.wordsToday), was \(writtenBefore)")
                expect(tab.isScrolledToBottom, "still at the bottom after the append")
            },
            snapshot("follow-appended.png"),
            { next in
                tab.showFindBar(replace: false)
                tab.findBar.regexBox.state = .off
                tab.findBar.findField.stringValue = "appended"
                tab.findChanged()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    expect(tab.findBar.status.stringValue == "2 matches", "Find counts in a followed file", tab.findBar.status.stringValue)
                    tab.textView.setSelectedRange(NSRange(location: 0, length: 0))
                    tab.find(backwards: false)
                    // A line arrives while that searches.
                    tab.tailEvent(.appended("one more appended\n"), shown: FileTail.Shown(bytes: nil, stamp: tab.doc.diskStamp))
                    expect(tab.findToken != nil, "the search is still running as the line arrives")
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                        let sel = tab.textView.selectedRange()
                        expect((tab.text as NSString).substring(with: sel) == "appended", "Find Next goes to its match", "\(sel)")
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                            expect(tab.findBar.status.stringValue == "3 matches", "the new line is counted", tab.findBar.status.stringValue)
                            tab.hideFindBar()
                            tab.scrollToBottom()
                            next()
                        }
                    }
                }
            },
            { next in
                // Scrolled up: an append must not move the view.
                tab.scrollToLine(10)
                let top = tab.topLine
                append("2026-11-17 12:02:00 INFO while scrolled up\n")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    expect(tab.text.hasSuffix("while scrolled up\n"), "appended while scrolled up")
                    expect(tab.topLine == top && !tab.isScrolledToBottom, "the view stays where the user scrolled", "top \(tab.topLine) was \(top)")
                    tab.scrollToBottom()
                    next()
                }
            },
            { next in
                let fh = try! FileHandle(forWritingTo: log)
                fh.truncateFile(atOffset: 0)
                fh.write(Data("restarted after truncate\n".utf8))
                fh.closeFile()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { next() }
            },
        ]
        steps += steps1
        let steps2: [Step] = [
            sync { expect(tab.text == "restarted after truncate\n", "truncate reloads the file", tab.text) },
            { next in
                try? FileManager.default.moveItem(at: log, to: dir.appendingPathComponent("app.log.1"))
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    try? "rotated: new file\n".write(to: log, atomically: false, encoding: .utf8)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { next() }
                }
            },
            sync { expect(tab.text == "rotated: new file\n", "rotation (rename + new file) is followed", tab.text) },
            sync {
                key("t", [.command, .option])
                expect(!tab.isFollowing && tab.textView.isEditable, "⌥⌘T again stops following")
            },
            // Closing a followed tab stops the watcher: no descriptor left
            // on the file (0.2.1 review M5).
            sync {
                key("t", [.command, .option])
                expect(tab.isFollowing, "following again before closing the tab")
            },
            { next in DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { next() } },
            sync {
                expect(FileTail.descriptorsOpen(on: log) == 1, "the followed file has one descriptor open",
                       "\(FileTail.descriptorsOpen(on: log))")
                _ = app.open(write("keep-a-window.txt", "x\n"))
                tab.window?.close()
            },
            { next in DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { next() } },
            sync {
                expect(tab.tail == nil, "closing the tab drops its tail")
                expect(FileTail.descriptorsOpen(on: log) == 0, "…and no descriptor is left on the file",
                       "\(FileTail.descriptorsOpen(on: log))")
            },
        ]
        steps += steps2
        steps += followLongFile(app)
        steps += followHeldBytes(app)
        steps += followLineBreaks(app)
        steps += bomPerVersion(app)
        steps += bomHeldBinaryReload(app)
        steps += bomAppended(app)
        run(steps)
    }

    /// 0.5.4 QA (should round 2): Follow's appended text came with every
    /// break as LF, and a rotation kept the previous file's odd breaks, so
    /// an edit and ⌘S after Follow stopped rewrote the file's endings.
    /// Each append and reset now brings its own breaks.
    static func followLineBreaks(_ app: AppDelegate) -> [(@escaping () -> Void) -> Void] {
        let grows = write("follow-crlf-append.log", "one\n")
        let rotates = write("follow-rotate.log", "p\nq\r\nr\n")
        var tabs: [String: EditorWindowController] = [:]
        func bytes(_ u: URL) -> String { String(decoding: (try? Data(contentsOf: u)) ?? Data(), as: UTF8.self) }
        /// Stops Follow, types `s` at the end, saves: the file's bytes.
        func stopTypeSave(_ name: String, _ url: URL, _ want: String) {
            guard let tab = tabs[name] else { expect(false, "\(name): has its tab"); return }
            tab.toggleFollow()
            focus(tab)
            tab.textView.setSelectedRange(NSRange(location: (tab.text as NSString).length, length: 0))
            type("!")
            let saved = tab.save()
            expect(saved && bytes(url) == want, "\(name): saved after Follow, each break as the file has it",
                   "saved \(saved): \(bytes(url).debugDescription)")
        }
        return [
            sync {
                guard let tab = app.open(grows) else { expect(false, "follow-crlf-append.log opens"); return }
                tabs["append"] = tab
                tab.toggleFollow()
                _ = tab.tail?.isWatching
                let fh = try! FileHandle(forWritingTo: grows)
                fh.seekToEndOfFile()
                fh.write(Data("two\r\nthree\n".utf8))
                fh.closeFile()
                tab.tail?.poll()
            },
            waitFor("append: the CRLF line shows") { tabs["append"]?.text == "one\ntwo\nthree\n" },
            sync {
                // The notices know the file is mixed now (review 3: they
                // kept the state from before the append).
                let last = tabs["append"]?.lastLineEndingShown
                expect(last?.mixed == true && last?.ending == .lf, "append: the mixed-endings notice follows the appended CRLF",
                       "\(String(describing: last))")
            },
            sync { stopTypeSave("append", grows, "one\ntwo\r\nthree\n!") },
            sync {
                guard let tab = app.open(rotates) else { expect(false, "follow-rotate.log opens"); return }
                tabs["rotate"] = tab
                expect(tab.doc.mixedLineEndings, "rotate: the first file is mixed")
                tab.toggleFollow()
                _ = tab.tail?.isWatching
                // Rotated to a plain LF file (another inode).
                let next = dir.appendingPathComponent("follow-rotate.next")
                try? Data("x\ny\nz\n".utf8).write(to: next)
                _ = rename(next.path, rotates.path)
                tab.tail?.poll()
            },
            waitFor("rotate: the new file shows") { tabs["rotate"]?.text == "x\ny\nz\n" },
            sync {
                expect(tabs["rotate"]?.doc.mixedLineEndings == false, "rotate: the new file's breaks, not the old file's")
                stopTypeSave("rotate", rotates, "x\ny\nz\n!")
            },
        ]
    }

    /// 0.5.4 release review 5: whether a file has a UTF-8 BOM is up to
    /// each version's own bytes. A tab that read a BOM kept UTF-8 with
    /// BOM through Reload, so the save of a version without one added it;
    /// Follow's rotation kept the tab's encoding, adding or dropping one.
    /// Each case: the file replaced (another inode), the tab reloads or
    /// follows it, then "!" typed at the end and ⌘S: the new version's
    /// bytes and the "!", BOM as the new version has it. The "unedited"
    /// cases save with nothing typed: the new version byte for byte.
    static func bomPerVersion(_ app: AppDelegate) -> [(@escaping () -> Void) -> Void] {
        let bom = Data([0xEF, 0xBB, 0xBF])
        let cases: [(name: String, first: Data, then: Data)] = [
            ("follow BOM -> none", bom + Data("a\n".utf8), Data("b\n".utf8)),
            ("follow none -> BOM", Data("a\n".utf8), bom + Data("b\n".utf8)),
            ("reload BOM -> none", bom + Data("a\n".utf8), Data("b\n".utf8)),
            ("reload none -> BOM", Data("a\n".utf8), bom + Data("b\n".utf8)),
            ("follow unedited BOM -> none", bom + Data("a\n".utf8), Data("b\n".utf8)),
            ("follow unedited none -> BOM", Data("a\n".utf8), bom + Data("b\n".utf8)),
            ("reload unedited BOM -> none", bom + Data("a\n".utf8), Data("b\n".utf8)),
            ("reload unedited none -> BOM", Data("a\n".utf8), bom + Data("b\n".utf8)),
        ]
        var tabs: [String: EditorWindowController] = [:]
        var urls: [String: URL] = [:]
        func replace(_ url: URL, _ bytes: Data) {
            let next = url.appendingPathExtension("next")
            try? bytes.write(to: next)
            _ = rename(next.path, url.path)
        }
        var steps: [(@escaping () -> Void) -> Void] = []
        for (i, c) in cases.enumerated() {
            let url = dir.appendingPathComponent("bom-version-\(i).log")
            try? c.first.write(to: url)
            urls[c.name] = url
            let follows = c.name.hasPrefix("follow")
            steps.append(sync {
                guard let tab = app.open(url) else { expect(false, "\(c.name): opens"); return }
                tabs[c.name] = tab
                expect(tab.doc.encoding == (c.first.starts(with: bom) ? .utf8BOM : .utf8), "\(c.name): the first version's BOM",
                       "\(tab.doc.encoding)")
                if follows {
                    tab.toggleFollow()
                    _ = tab.tail?.isWatching
                    replace(url, c.then)
                    tab.tail?.poll()
                } else {
                    replace(url, c.then)
                    tab.reloadIfChangedOnDisk()
                }
            })
            steps.append(waitFor("\(c.name): the new version shows") { tabs[c.name]?.text == "b\n" })
            steps.append(sync {
                guard let tab = tabs[c.name] else { expect(false, "\(c.name): has its tab"); return }
                let want: TextEncoding = c.then.starts(with: bom) ? .utf8BOM : .utf8
                expect(tab.doc.encoding == want, "\(c.name): the new version's BOM, not the old one's", "\(tab.doc.encoding)")
                if follows { tab.toggleFollow() }
                if c.name.contains("unedited") {
                    expect(!tab.doc.isDirty, "\(c.name): nothing to save but the file as it is")
                    let saved = tab.save()
                    let got = (try? Data(contentsOf: url)) ?? Data()
                    expect(saved && got == c.then, "\(c.name): saved unedited, the new version byte for byte",
                           "saved \(saved): \([UInt8](got))")
                    return
                }
                focus(tab)
                tab.textView.setSelectedRange(NSRange(location: (tab.text as NSString).length, length: 0))
                type("!")
                let saved = tab.save()
                let got = (try? Data(contentsOf: url)) ?? Data()
                expect(saved && got == c.then + Data("!".utf8), "\(c.name): saved with the new version's BOM",
                       "saved \(saved): \([UInt8](got))")
            })
        }
        return steps
    }

    /// 0.5.4 release review 6: a tab holding a binary-looking file (not
    /// shown, before Open Anyway) reloads a new version: it takes that
    /// version's format with its text (doc.apply in reloadClean's held
    /// branch, 9238eb7). Open Anyway, Allow Editing, ⌘S with nothing
    /// typed: the new version byte for byte (BOM and breaks as it has
    /// them). Before 9238eb7 the old version's encoding and breaks stayed.
    static func bomHeldBinaryReload(_ app: AppDelegate) -> [(@escaping () -> Void) -> Void] {
        let bom = Data([0xEF, 0xBB, 0xBF])
        // A NUL makes the first version look binary; a file with a BOM
        // never does, so the BOM can only come with the new version.
        let cases: [(name: String, first: Data, then: Data, shown: String)] = [
            ("held none -> BOM+CRLF", Data("a\0\n".utf8), bom + Data("b\0\r\nc\r\n".utf8), "b\0\nc\n"),
            ("held CRLF -> LF", Data("a\0\r\nz\r\n".utf8), Data("b\0\nc\n".utf8), "b\0\nc\n"),
        ]
        var tabs: [String: EditorWindowController] = [:]
        var steps: [(@escaping () -> Void) -> Void] = []
        for (i, c) in cases.enumerated() {
            let url = dir.appendingPathComponent("bom-held-\(i).bin")
            try? c.first.write(to: url)
            steps.append(sync {
                guard let tab = app.open(url) else { expect(false, "\(c.name): opens"); return }
                tabs[c.name] = tab
                expect(tab.binaryHeldText != nil, "\(c.name): the first version is held as binary",
                       "\(String(describing: tab.binary).prefix(40))")
                let next = url.appendingPathExtension("next")
                try? c.then.write(to: next)
                _ = rename(next.path, url.path)
                tab.reloadIfChangedOnDisk()
            })
            // Shown as hex: nothing is decoded until Open as Text reads the file.
            steps.append(waitFor("\(c.name): the new version is held") {
                guard let tab = tabs[c.name], case .held = tab.binary, let now = DiskStamp.of(url) else { return false }
                let known = tab.doc.diskStamp
                return known.identity == now.identity && known.size == now.size
            })
            steps.append(sync {
                guard let tab = tabs[c.name] else { expect(false, "\(c.name): has its tab"); return }
                let want: TextEncoding = c.then.starts(with: bom) ? .utf8BOM : .utf8
                tab.binaryBar?.button.performClick(nil)
                expect(tab.doc.encoding == want, "\(c.name): Open Anyway takes the new version's BOM", "\(tab.doc.encoding)")
                expect(tab.binary == .readOnly && tab.text == c.shown, "\(c.name): Open Anyway shows the new version",
                       tab.text.debugDescription)
                tab.binaryBar?.button.performClick(nil)
                expect(tab.binary == .editable, "\(c.name): Allow Editing")
                expect(!tab.doc.isDirty, "\(c.name): clean before save")
                let saved = tab.save()
                let got = (try? Data(contentsOf: url)) ?? Data()
                expect(saved && got == c.then, "\(c.name): saved unedited, the new version byte for byte",
                       "saved \(saved): \([UInt8](got))")
            })
        }
        return steps
    }

    /// 0.5.4 release review 6: BOMs that come as Follow appends, each
    /// write read on its own. A BOM after bytes already shown is text
    /// (U+FEFF): the tab shows it, and ⌘S with nothing typed after Follow
    /// stops writes the file byte for byte. At d3d28d1 the append was
    /// decoded by Foundation, which drops a leading U+FEFF on macOS 26,
    /// and the save wrote three bytes fewer.
    static func bomAppended(_ app: AppDelegate) -> [(@escaping () -> Void) -> Void] {
        let bom: [UInt8] = [0xEF, 0xBB, 0xBF], x = Array("x".utf8)
        let cases: [(name: String, first: [UInt8], writes: [[UInt8]], shown: String)] = [
            ("append: BOM, then BOM+x", bom, [bom + x], "\u{FEFF}x"),
            ("append: empty, BOM, then BOM+x", [], [bom, bom + x], "\u{FEFF}x"),
            ("append: BOM+text, then a BOM split 1+3", bom + Array("a\n".utf8), [[0xEF], [0xBB, 0xBF] + x], "a\n\u{FEFF}x"),
        ]
        var tabs: [String: EditorWindowController] = [:]
        var steps: [(@escaping () -> Void) -> Void] = []
        for (i, c) in cases.enumerated() {
            let url = dir.appendingPathComponent("bom-append-\(i).log")
            try? Data(c.first).write(to: url)
            steps.append(sync {
                guard let tab = app.open(url) else { expect(false, "\(c.name): opens"); return }
                tabs[c.name] = tab
                tab.toggleFollow()
                _ = tab.tail?.isWatching
                for w in c.writes {
                    let fh = try! FileHandle(forWritingTo: url)
                    fh.seekToEndOfFile()
                    fh.write(Data(w))
                    fh.closeFile()
                    // Read before the next write: each its own append.
                    tab.tail?.poll()
                    _ = tab.tail?.isWatching
                }
            })
            steps.append(waitFor("\(c.name): the appended text shows") {
                tabs[c.name]?.text.unicodeScalars.map(\.value) == c.shown.unicodeScalars.map(\.value)
            })
            steps.append(sync {
                guard let tab = tabs[c.name] else { expect(false, "\(c.name): has its tab"); return }
                tab.toggleFollow()
                expect(!tab.isFollowing, "\(c.name): Follow stopped")
                expect(tab.text.unicodeScalars.map(\.value) == c.shown.unicodeScalars.map(\.value),
                       "\(c.name): the tab shows the second BOM as U+FEFF", tab.text.debugDescription)
                expect(tab.doc.encoding == .utf8BOM, "\(c.name): UTF-8 with BOM", "\(tab.doc.encoding)")
                let all = Data(c.first + c.writes.flatMap { $0 })
                expect(!tab.doc.isDirty, "\(c.name): clean before save")
                let saved = tab.save()
                let got = (try? Data(contentsOf: url)) ?? Data()
                expect(saved && got == all, "\(c.name): saved unedited, byte for byte", "saved \(saved): \([UInt8](got))")
            })
        }
        return steps
    }

    /// Waits (polling every 50 ms, at most `seconds`) for `cond`; a
    /// timeout is a failed check named `what`, and the run goes on.
    static func waitFor(_ what: String, _ seconds: Double = 5, _ cond: @escaping () -> Bool) -> (@escaping () -> Void) -> Void {
        { next in
            let deadline = Date().addingTimeInterval(seconds)
            @MainActor func poll() {
                if cond() { next(); return }
                guard Date() < deadline else { expect(false, "\(what) (waited \(seconds) s)"); next(); return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { MainActor.assumeIsolated { poll() } }
            }
            poll()
        }
    }

    /// Codex 0.5.4 review 2: a UTF-16 file with an odd byte count (the
    /// writer mid-character) followed and then stopped: the tab showed
    /// only the whole characters but was stamped with the whole file, so
    /// ⌘S wrote it back without the last byte. Now the stamp covers only
    /// the bytes shown and ⌘S asks. Once for Follow started on the odd
    /// file, once for an odd append while following.
    /// Review 3: the stamp is the one the tail read the bytes at, not the
    /// path's when the event reaches the main thread (a same-size file
    /// put there in between); and stopping Follow catches up off the
    /// main thread.
    static func followHeldBytes(_ app: AppDelegate) -> [(@escaping () -> Void) -> Void] {
        let u16 = { (s: String) in Data([0xFF, 0xFE]) + s.data(using: .utf16LittleEndian)! }
        let started = dir.appendingPathComponent("odd-start.log"), appended = dir.appendingPathComponent("odd-append.log")
        let raced = dir.appendingPathComponent("raced.log"), turn = dir.appendingPathComponent("raced-turn.log")
        try? Data("one\n".utf8).write(to: turn)
        try? u16("one\n").write(to: started)
        try? u16("one\n").write(to: appended)
        try? Data("one\n".utf8).write(to: raced)
        let odd = u16("one\nab").dropLast()   // half of "b"
        var tabs: [String: EditorWindowController] = [:]
        func addBytes(_ url: URL, _ bytes: Data) {
            let fh = try! FileHandle(forWritingTo: url)
            fh.seekToEndOfFile()
            fh.write(bytes)
            fh.closeFile()
        }
        /// Opens and follows `url` (its watcher armed before the step ends).
        func follow(_ url: URL, _ name: String, before: () -> Void = {}) {
            guard let tab = app.open(url) else { expect(false, "\(name) opens"); return }
            tabs[name] = tab
            before()
            tab.toggleFollow()
            _ = tab.tail?.isWatching   // its queue has run start()
        }
        /// Stop following, ⌘S: nothing written, the conflict sheet asks.
        func stopAndSave(_ name: String, _ url: URL, _ want: String, _ onDisk: Data) {
            guard let tab = tabs[name] else { expect(false, "\(name): has its tab"); return }
            tab.toggleFollow()
            expect(!tab.isFollowing, "\(name): Follow stopped")
            expect(tab.text == want, "\(name): the tab shows what Follow showed", tab.text.debugDescription)
            let saved = tab.save()
            let now = (try? Data(contentsOf: url)) ?? Data()
            expect(!saved && now == onDisk, "\(name): ⌘S doesn't write over bytes it never showed",
                   "saved \(saved), \(now.count) bytes, want \(onDisk.count)")
            expect(tab.window?.attachedSheet != nil || tab.diskBar != nil, "\(name): …it says the file differs")
            if let sheet = tab.window?.attachedSheet { tab.window?.endSheet(sheet) }
        }
        let tail = odd.suffix(odd.count - u16("one\n").count)
        return [
            sync {
                // Opened whole; the writer then adds "a" and half of "b".
                follow(started, "started odd") { addBytes(started, tail) }
                expect(tabs["started odd"]?.isFollowing == true && tabs["started odd"]?.text == "one\na",
                       "Follow on an odd UTF-16 file shows the whole characters", (tabs["started odd"]?.text).debugDescription)
            },
            sync { stopAndSave("started odd", started, "one\na", odd) },
            sync {
                follow(appended, "appended odd")
                expect(tabs["appended odd"]?.text == "one\n", "following the even file")
                addBytes(appended, tail)
            },
            waitFor("appended odd: the whole characters show") { tabs["appended odd"]?.text == "one\na" },
            sync { stopAndSave("appended odd", appended, "one\na", odd) },
            sync {
                // An append read by the tail, then (before its event
                // reaches the main thread) the file rewritten in place at
                // the same size: no event of its own (nothing appended),
                // a new date. (FileTailTests race an atomic replace.)
                follow(raced, "raced")
                guard let tab = tabs["raced"], let t = tab.tail else { return }
                addBytes(raced, Data("two\n".utf8))
                t.poll()
                _ = t.isWatching   // read and queued for the main thread
                let read = DiskStamp.of(raced)
                let fh = try! FileHandle(forWritingTo: raced)
                fh.write(Data("ONE\nTWO\n".utf8))
                fh.closeFile()
                // Both writes can fall in one clock tick: the date moved on
                // as a later write's would.
                try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(2)], ofItemAtPath: raced.path)
                expect(DiskStamp.changed(known: read, current: DiskStamp.of(raced)), "raced: the rewrite is a change on disk")
            },
            // The tail may look at the file again before its event is
            // handled: then the tab shows the rewrite, never a mix.
            waitFor("raced: the append or the rewrite shows") { ["one\ntwo\n", "ONE\nTWO\n"].contains(tabs["raced"]?.text) },
            sync {
                if let tab = tabs["raced"], tab.text == "ONE\nTWO\n" {
                    tab.toggleFollow()
                    expect(!tab.isFollowing, "raced: Follow stopped, the rewrite already shown")
                    return
                }
                // Stopped and saved in one turn: the catch-up read (off
                // the main thread) can't have landed.
                stopAndSave("raced", raced, "one\ntwo\n", Data("ONE\nTWO\n".utf8))
                expect(tabs["raced"]?.catchUpReads == 1, "raced: stopping Follow reads the file off the main thread",
                       "\(tabs["raced"]?.catchUpReads ?? -1)")
            },
            waitFor("raced: the catch-up shows the file now") {
                tabs["raced"]?.catchUpReads == 0 && tabs["raced"]?.text == "ONE\nTWO\n"
            },
            sync {
                guard let tab = tabs["raced"] else { return }
                expect(!tab.doc.isDirty && tab.diskBar == nil, "raced: …clean, no bar")
                expect(tab.save(), "raced: ⌘S after the catch-up saves")
            },
            // The rewrite, Stop and ⌘S in one turn of the main thread: the
            // tail's watcher can't have shown the new bytes before ⌘S.
            sync {
                follow(turn, "raced in one turn")
                addBytes(turn, Data("two\n".utf8))
            },
            waitFor("raced in one turn: the append shows") { tabs["raced in one turn"]?.text == "one\ntwo\n" },
            sync {
                let fh = try! FileHandle(forWritingTo: turn)
                fh.write(Data("ONE\nTWO\n".utf8))
                fh.closeFile()
                try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(2)], ofItemAtPath: turn.path)
                stopAndSave("raced in one turn", turn, "one\ntwo\n", Data("ONE\nTWO\n".utf8))
                expect(tabs["raced in one turn"]?.catchUpReads == 1, "raced in one turn: stopping Follow reads the file off the main thread",
                       "\(tabs["raced in one turn"]?.catchUpReads ?? -1)")
            },
            waitFor("raced in one turn: the catch-up shows the file now") {
                tabs["raced in one turn"]?.catchUpReads == 0 && tabs["raced in one turn"]?.text == "ONE\nTWO\n"
            },
        ]
    }

    // MARK: Open Recent

    /// Where the recent check keeps the system list while it has it
    /// cleared: CEDRIC_RECENT_SNAPSHOT (tools-check.sh passes a fixed file
    /// in the user's temp folder, so the next run finds what a killed run
    /// left), else the same file name in NSTemporaryDirectory().
    static var recentSnapshot: URL {
        if let p = DevEnvironment.values["CEDRIC_RECENT_SNAPSHOT"], !p.isEmpty { return URL(fileURLWithPath: p) }
        return URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("cedric-tools-check-recent-snapshot.json")
    }

    /// Puts back a list a previous recent check saved and did not get to
    /// replay (it was killed between Clear Menu and the replay); deletes
    /// the file once replayed. False if there was nothing to restore.
    @discardableResult
    static func restoreRecentSnapshot() -> Bool {
        let f = recentSnapshot
        guard let data = try? Data(contentsOf: f) else { return false }
        guard let strings = try? JSONDecoder().decode([String].self, from: data) else {
            expect(false, "the left-over recent-documents snapshot reads", f.path); return false
        }
        let urls = strings.compactMap(URL.init(string:))
        let dc = NSDocumentController.shared
        // Newest first in the file: noted oldest first so the newest ends on top.
        for u in urls.reversed() where !dc.recentDocumentURLs.contains(u) { dc.noteNewRecentDocumentURL(u) }
        (NSApp.delegate as? AppDelegate)?.rebuildRecentMenu()
        let back = recentListHolds(urls)
        expect(back, "a previous run's recent-documents snapshot (\(urls.count)) is back in the list", f.path)
        if back { try? FileManager.default.removeItem(at: f) }
        return true
    }

    /// Every URL in `urls` whose file still exists is in the system list
    /// (AppKit may drop a recent entry for a file that is gone).
    static func recentListHolds(_ urls: [URL]) -> Bool {
        let now = NSDocumentController.shared.recentDocumentURLs
        return urls.filter { FileManager.default.fileExists(atPath: $0.path) }.allSatisfy { now.contains($0) }
    }

    /// Open Recent, on the real per-user list (NSDocumentController keeps
    /// one per bundle id; a check build shares the user's Owlink's). Run
    /// only on request (tools-check.sh --with-recent). The list is written
    /// to recentSnapshot before the check adds or clears anything, and the
    /// file is deleted only after the list is replayed, so a run killed in
    /// between leaves it for the next run (or tools-check.sh's
    /// recentrestore) to put back. A snapshot that can't be written stops
    /// the check before it touches the list.
    static func recent(_ app: AppDelegate) {
        let dc = NSDocumentController.shared
        if restoreRecentSnapshot() { print("check: restored the recent list a killed run had cleared") }
        let saved = dc.recentDocumentURLs
        do {
            try FileManager.default.createDirectory(at: recentSnapshot.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(saved.map(\.absoluteString)).write(to: recentSnapshot, options: .atomic)
        } catch {
            expect(false, "the recent-documents snapshot is saved before the list is touched (else the check stops)", "\(error)")
            finish(); return
        }
        expect(true, "the recent-documents list (\(saved.count)) is saved to \(recentSnapshot.lastPathComponent) first")
        let f1 = write("recent-one.txt", "one\n"), f2 = write("recent-two.md", "# two\n")
        run([
            sync {
                app.open(f1)
                app.open(f2)
                let titles = app.recentMenu?.items.map(\.title) ?? []
                print("check: recent menu \(titles)")
                expect(titles.first == "recent-two.md" && titles.dropFirst().first == "recent-one.txt", "File › Open Recent lists the files, newest first")
                expect(app.recentMenu?.items.first?.keyEquivalent == "1" && app.recentMenu?.items.first?.keyEquivalentModifierMask == [.command, .option],
                       "the newest is ⌥⌘1")
                expect(titles.last == "Clear Menu", "ends with Clear Menu")
                app.tabs.first { $0.doc.fileURL?.lastPathComponent == "recent-one.txt" }?.window?.close()
            },
            sync {
                key("2", [.command, .option])
                expect(app.tabs.contains { $0.doc.fileURL?.lastPathComponent == "recent-one.txt" }, "⌥⌘2 reopens the second recent file")
            },
            sync {
                // astra-428: two files of one name are told apart by their folders.
                for sub in ["north", "south"] { app.open(write("\(sub)/recent-same.txt", "same\n")) }
                let same = app.recentMenu?.items.map(\.title).filter { $0.hasPrefix("recent-same") } ?? []
                expect(same == ["recent-same.txt — south", "recent-same.txt — north"], "files that share a name show their folder", "\(same)")
                for t in app.tabs where t.doc.fileURL?.lastPathComponent == "recent-same.txt" { t.window?.close() }
            },
            sync {
                guard let m = app.recentMenu, let i = m.items.firstIndex(where: { $0.title == "Clear Menu" }) else {
                    expect(false, "Clear Menu item"); return
                }
                m.performActionForItem(at: i)
                expect(dc.recentDocumentURLs.isEmpty, "Clear Menu empties the system list")
                expect(app.recentMenu?.items.map(\.title) == ["Clear Menu"], "…and the menu")
                // Put the machine's list back as it was, then drop the snapshot.
                for u in saved.reversed() { dc.noteNewRecentDocumentURL(u) }
                app.rebuildRecentMenu()
                let back = recentListHolds(saved)
                expect(back, "the recent list is back as it was", "\(dc.recentDocumentURLs.count) now, \(saved.count) saved")
                if back { try? FileManager.default.removeItem(at: recentSnapshot) }
            },
        ])
    }

    // MARK: Shortcuts

    /// Prints every key equivalent in the main menu; returns false on a
    /// clash, or on one the system takes before the app sees it.
    static func dumpShortcuts() -> Bool {
        (NSApp.delegate as? AppDelegate)?.rebuildRecentMenu()
        var seen: [String: String] = [:]
        var ok = true
        let reserved: [String: String] = [
            "⌃⌘Q": "Lock Screen", "⌃⌘D": "Look Up", "⌃⌘␣": "Emoji & Symbols", "⌥⌘D": "Dock hiding", "⌘␣": "Spotlight",
            "⌥⌘⎋": "Force Quit", "⇧⌘3": "Screenshot", "⇧⌘4": "Screenshot", "⇧⌘5": "Screenshot", "⌘⇥": "App switcher",
            // Mission Control and App Exposé (default settings); ⌃⇧↑/↓ (Add Caret Above/Below) stay free.
            "⌃↑": "Mission Control", "⌃↓": "App Exposé",
        ]
        for (k, p) in MenuShortcuts.list() {
            print(String(format: "shortcut %-8@ %@", k as NSString, p as NSString))
            if let other = seen[k] { print("CONFLICT \(k): \(other) and \(p)"); ok = false }
            if let sys = reserved[k] { print("CONFLICT \(k): \(p) and the system's \(sys)"); ok = false }
            seen[k] = p
        }
        print(ok ? "shortcuts: \(seen.count), no conflicts" : "shortcuts: conflicts found")
        return ok
    }
}
