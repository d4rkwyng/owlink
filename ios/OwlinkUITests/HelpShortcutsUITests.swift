import XCTest

/// Help › Keyboard Shortcuts in the real app (iOS parity #117): on top of
/// a sheet the editor shows, never over an alert, and once. Who answers
/// the command (each scene delegate, the browser, the preview, the editor,
/// the scene handing off to its editor) and the guards themselves (no
/// root, an alert, already showing) are HelpMenuTests' snapshot tests,
/// which need no presentation to complete (that target has no host app,
/// where UIKit never completes one). The document browser's own sheet is
/// testPresentShortcutsOverARoot, by the iPad menu bar. The real-app check
/// of which window the sheet goes up in with two windows is a separate
/// harness item, not part of this file yet.
///
/// Three ways in:
/// - The ••• menu's More › Help › Keyboard Shortcuts, the touch path,
///   wherever the ••• menu can be reached.
/// - ⌃⌥⇧⌘K, a hidden key command only in a launch with
///   `-OwlinkUITestShortcutsKey` (HelpMenu.uiTestShortcutsKey). It sends the
///   menu bar's own `showKeyboardShortcuts(_:)` up the responder chain from
///   the key window's first responder, as the iPad menu bar's Help ›
///   Keyboard Shortcuts does. It is how the tests ask over Settings or an
///   alert. In the document browser it was dropped (iPad Pro 13-inch,
///   iOS 27.2, 2026-11-29: no sheet in any window, even after a plain key
///   and a second send), so the browser isn't asked this way.
/// - The iPad menu bar's Help › Keyboard Shortcuts itself
///   (`chooseInMenuBar`): the only menu the document browser has with it
///   (no ••• menu there, and its Settings has no Help). iPad only. Drags
///   from the top edge and the pointer there didn't show the bar on a new
///   iPad Pro 13-inch simulator (iOS 27.2, 2026-11-29). So the bar is also
///   asked for by Owlink's name in the status bar, and if nothing shows
///   it, the simulator is set to Windowed Apps in Settings: Apple's iPad
///   User Guide gives the menu bar only there and in Stage Manager.
///
/// Which window a sheet is in: the scenes' windows are
/// `window.document` (the browser and its editor) and `window.preview` (a
/// detached preview); the list is `help.shortcuts.text`, one per sheet.
extension OwlinkUITests {
    static let shortcutsList = "help.shortcuts.text"
    static let shortcutsDone = "help.shortcuts.done"

    /// README.md in a fresh launch with the test key, keys primed.
    func launchForShortcuts() -> XCUIApplication {
        let app = launch("README.md", fresh: true, extra: ["-OwlinkUITestShortcutsKey"])
        _ = editor(app)
        sleep(2) // the simulator hands synthesized keys to the app once it has settled
        XCTAssertFalse(app.alerts.firstMatch.exists,
                       "an alert is over the editor: \(app.alerts.firstMatch.exists ? app.alerts.firstMatch.label : "")")
        primeHardwareKeyboard(app)
        return app
    }

    /// ⌃⌥⇧⌘K: Help › Keyboard Shortcuts, as from the menu bar, in the key window.
    func sendShortcutsKey(_ app: XCUIApplication) {
        app.typeKey("k", modifierFlags: [.control, .option, .shift, .command])
    }

    /// How many Shortcuts sheets are up in `scope` (the app or a window).
    func shortcutsSheets(in scope: XCUIElement) -> Int {
        scope.textViews.matching(identifier: Self.shortcutsList).count
    }

    /// Waits until `scope` shows `count` Shortcuts sheets.
    func waitForShortcutsSheets(_ scope: XCUIElement, _ count: Int, timeout: TimeInterval = 8) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if shortcutsSheets(in: scope) == count { return true }
            usleep(250_000)
        }
        return shortcutsSheets(in: scope) == count
    }

    /// For a failure's message: the app's state, and each of its windows
    /// in the accessibility tree with its frame and its Shortcuts sheets
    /// (so a sheet in the wrong window, or a key that reached none, shows).
    func shortcutsReport(_ app: XCUIApplication) -> String {
        let windows = app.windows.allElementsBoundByIndex.filter(\.exists).map { w in
            "[\(w.identifier.isEmpty ? "unnamed" : w.identifier) \(w.frame.debugDescription) sheets \(shortcutsSheets(in: w))]"
        }
        return "app state \(app.state.rawValue), sheets in the app \(shortcutsSheets(in: app)), windows \(windows.joined(separator: " "))"
    }

    /// The menu bar's command in the key window, which is to be `window`:
    /// `window`, with no Shortcuts sheet yet, gets one, and no other
    /// window gets one with it.
    ///
    /// A key that shows nothing in any window is sent once more after a
    /// plain key press: XCUITest's synthesized ⌘-chords are dropped on the
    /// iPad simulators until one (primeHardwareKeyboard). The second send
    /// is attached to the test ("key sent twice"), and can't make two
    /// sheets pass for one: the counts are checked after it.
    func assertKeyPresents(_ app: XCUIApplication, in window: XCUIElement, _ state: String,
                           file: StaticString = #filePath, line: UInt = #line) {
        let before = shortcutsSheets(in: app)
        XCTAssertEqual(shortcutsSheets(in: window), 0, "\(state): a Shortcuts sheet is already up in the window", file: file, line: line)
        sendShortcutsKey(app)
        if !waitForShortcutsSheets(window, 1), shortcutsSheets(in: app) == before {
            let note = XCTAttachment(string: "\(state): the first ⌃⌥⇧⌘K showed no sheet in any window; sent again after a plain key. \(shortcutsReport(app))")
            note.name = "\(device)-key sent twice-\(state)"
            note.lifetime = .keepAlways
            add(note)
            primeHardwareKeyboard(app)
            sendShortcutsKey(app)
            _ = waitForShortcutsSheets(window, 1)
        }
        XCTAssertEqual(shortcutsSheets(in: window), 1,
                       "\(state): no Shortcuts sheet in the window that asked (in another window, or the command was dropped). \(shortcutsReport(app))",
                       file: file, line: line)
        XCTAssertEqual(shortcutsSheets(in: app), before + 1,
                       "\(state): a Shortcuts sheet in a window that didn't ask. \(shortcutsReport(app))", file: file, line: line)
    }

    /// Asks again and gives a second sheet the time to come up: `scope`
    /// still shows `count`.
    func assertNoSecondSheet(_ app: XCUIApplication, _ scope: XCUIElement, _ count: Int, _ state: String,
                             file: StaticString = #filePath, line: UInt = #line) {
        sendShortcutsKey(app)
        sleep(2)
        XCTAssertEqual(shortcutsSheets(in: scope), count, "\(state): a second Shortcuts sheet on the first. \(shortcutsReport(app))",
                       file: file, line: line)
    }

    func documentWindow(_ app: XCUIApplication) -> XCUIElement { app.windows["window.document"].firstMatch }

    /// Done on the Shortcuts sheet in `scope`; it goes.
    func dismissShortcuts(_ scope: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        let before = shortcutsSheets(in: scope)
        let done = scope.buttons[Self.shortcutsDone].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 5), "no Done on the Shortcuts sheet", file: file, line: line)
        done.tap()
        XCTAssertTrue(waitForShortcutsSheets(scope, max(before - 1, 0)), "the Shortcuts sheet stayed after Done", file: file, line: line)
    }

    // MARK: The ••• menu

    /// An item of the open ••• menu or submenu, scrolled to until it can
    /// be tapped: `swipes` up the list, then as many back down; a failure
    /// if it never can be.
    ///
    /// `menuItem` scrolls a list only if its rows run past the window. On
    /// an iPad, More › is a submenu whose box ends well inside the window
    /// (at Folding), with the rows after it, Help the last, scrolled inside
    /// the box: in the tree, in the window, and not hittable (iOS 27.2; the
    /// list's own frame, y 254 to 1616, is taller than the 1376-point
    /// window). So here the list is scrolled whenever the item can't be
    /// tapped, whatever the frames say.
    func scrolledMenuItem(_ app: XCUIApplication, _ label: String, swipes: Int = 6,
                          file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let item = app.collectionViews.buttons[label].firstMatch
        let pad = UIDevice.current.userInterfaceIdiom == .pad
        var swiped = 0
        for up in [true, false] {
            for _ in 0..<swipes {
                if item.waitForExistence(timeout: 1), item.isHittable { return item }
                guard let list = activeMenuList(app) else {
                    XCTFail("no \(label): no menu is open (after \(swiped) swipes)", file: file, line: line)
                    return item
                }
                // On an iPad the list's own swipe (it brought Help into
                // reach there); on an iPhone the drag over the shown rows
                // (swipeMenu). The other one if the item didn't move.
                func swipe(byElement: Bool) {
                    if byElement {
                        if up { list.swipeUp() } else { list.swipeDown() }
                        sleep(1) // the scroll's deceleration
                    } else {
                        swipeMenu(app, list, up: up, file: file, line: line)
                    }
                }
                let before = item.exists ? item.frame : CGRect.null
                swipe(byElement: pad)
                swiped += 1
                if list.exists, item.exists, !item.isHittable, item.frame == before { swipe(byElement: !pad) }
            }
        }
        XCTAssertTrue(item.exists && item.isHittable,
                      "no \(label) to tap in the open menu after \(swiped) swipes (in the tree: \(item.exists))", file: file, line: line)
        return item
    }

    /// The ••• menu's More › Help › Keyboard Shortcuts (the touch path).
    func openShortcutsFromMoreMenu(_ app: XCUIApplication, tapMoreByCoordinate: Bool = false,
                                   file: StaticString = #filePath, line: UInt = #line) {
        if tapMoreByCoordinate {
            // Over Ask Cedric's undimmed sheet XCUITest may count the
            // sheet's container as covering •••; a finger isn't stopped by it.
            let more = app.navigationBars.buttons["More"].firstMatch
            XCTAssertTrue(more.waitForExistence(timeout: 5), "no ••• above the sheet", file: file, line: line)
            more.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        } else {
            openMore(app)
        }
        openSubmenu(app, "More")
        // Help is the last row of More ›: below what the submenu shows.
        scrolledMenuItem(app, "Help", file: file, line: line).tap()
        sleep(1) // the submenu's animation
        scrolledMenuItem(app, "editor.menu.help.shortcuts", file: file, line: line).tap()
    }

    // MARK: The iPad menu bar

    /// Where the menu bar's elements may be: the bar is the system's, drawn
    /// over the app, with the app's menus in it, so both trees are looked in.
    func menuBarHosts(_ app: XCUIApplication) -> [(name: String, host: XCUIApplication)] {
        [("Owlink", app), ("SpringBoard", XCUIApplication(bundleIdentifier: "com.apple.springboard"))]
    }

    /// The menu bar's `title` (a menu's name in the bar), if the bar is
    /// showing, and where it was found. By its type (a menu bar item), or
    /// failing that anything with that label lying in the strip the bar
    /// takes at the top of the screen, where neither the editor nor the
    /// document browser has anything named Help.
    func menuBarTitle(_ app: XCUIApplication, _ title: String) -> (element: XCUIElement, how: String)? {
        for (name, host) in menuBarHosts(app) {
            let typed: [(String, XCUIElementQuery)] = [
                ("menuBars.menuBarItems", host.menuBars.menuBarItems),
                ("menuBarItems", host.menuBarItems),
                ("menuBars.buttons", host.menuBars.buttons),
            ]
            for (what, query) in typed {
                let e = query[title].firstMatch
                if e.exists, !e.frame.isEmpty, e.frame.minY >= 0 { return (e, "\(name) \(what)") }
            }
            let labelled = host.descendants(matching: .any).matching(NSPredicate(format: "label == %@", title))
            for e in labelled.allElementsBoundByIndex where e.exists && !e.frame.isEmpty && e.frame.minY >= 0 && e.frame.minY < 64 && e.frame.maxY <= 80 {
                return (e, "\(name), an element (type \(e.elementType.rawValue)) labelled \(title) at the top edge")
            }
        }
        if let overflow = menuBarOverflow(app) { return (overflow, "SpringBoard, the menu bar's overflow button (\(title) is in it)") }
        return nil
    }

    /// The menu bar's overflow button (the "»" after the last menu that
    /// fits), if the bar is showing and has one. On a narrow iPad (the
    /// mini, 756 points) the bar shows Owlink, File, Edit, Text, View,
    /// Format and Window, and the menus after them, Help included, are in
    /// the overflow's menu, which lists Help's rows directly (Keyboard
    /// Shortcuts, Owlink on GitHub, ...): no "Help" title anywhere
    /// (iOS 27.2, gate-ipad-mini, 2026-12-03; AXe screenshot and the
    /// SpringBoard tree: a button with no label and no identifier, right
    /// after Window, the same height as the titles). The system's layout,
    /// not a missing menu: on the 11- and 13-inch iPads Help is in the bar.
    func menuBarOverflow(_ app: XCUIApplication) -> XCUIElement? {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        guard let root = try? springboard.snapshot() else { return nil }
        var strip: [XCUIElementSnapshot] = []
        func walk(_ e: XCUIElementSnapshot) {
            let f = e.frame
            if e.elementType == .button, !f.isEmpty, f.minY >= 0, f.minY < 8, f.height >= 28, f.height <= 40 { strip.append(e) }
            e.children.forEach(walk)
        }
        walk(root)
        // Menu titles in the bar (labelled), left to right; "File" says it is the bar.
        let titles = strip.filter { !$0.label.isEmpty }.sorted { $0.frame.minX < $1.frame.minX }
        guard titles.contains(where: { $0.label == "File" }), let last = titles.last else { return nil }
        let after = strip.filter { $0.label.isEmpty && $0.frame.minX >= last.frame.maxX - 2 }.sorted { $0.frame.minX < $1.frame.minX }
        guard let button = after.first else { return nil }
        // The same element, as a query: the unlabelled button at that spot.
        let candidates = springboard.descendants(matching: .button).matching(NSPredicate(format: "label == ''"))
        return candidates.allElementsBoundByIndex.first { $0.exists && abs($0.frame.minX - button.frame.minX) < 2 && abs($0.frame.minY - button.frame.minY) < 2 }
    }

    func waitForMenuBarTitle(_ app: XCUIApplication, _ title: String, timeout: TimeInterval) -> (element: XCUIElement, how: String)? {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if let found = menuBarTitle(app, title) { return found }
            usleep(300_000)
        } while Date() < deadline
        return nil
    }

    /// `item` of the menu the bar has open, and where it was found: a menu
    /// item, or a button as the ••• menu's rows are. Never the Shortcuts
    /// sheet's own title or list, which have the same name (a static text
    /// and a text view).
    func openMenuBarItem(_ app: XCUIApplication, _ item: String, timeout: TimeInterval) -> (element: XCUIElement, how: String)? {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            for (name, host) in menuBarHosts(app) {
                let typed: [(String, XCUIElementQuery)] = [
                    ("menuItems", host.menuItems),
                    ("collectionViews.buttons", host.collectionViews.buttons),
                    ("buttons", host.buttons),
                ]
                for (what, query) in typed {
                    let e = query[item].firstMatch
                    if e.exists, !e.frame.isEmpty { return (e, "\(name) \(what)") }
                }
            }
            usleep(300_000)
        } while Date() < deadline
        return nil
    }

    /// For a failure to drive the menu bar: a screenshot and both trees,
    /// kept, so the next attempt starts from what was on screen.
    func attachMenuBarState(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "\(device)-\(name)-screen"
        shot.lifetime = .keepAlways
        add(shot)
        for (host, tree) in menuBarHosts(app).map({ ($0.name, $0.host.debugDescription) }) {
            let note = XCTAttachment(string: tree)
            note.name = "\(device)-\(name)-tree-\(host)"
            note.lifetime = .keepAlways
            add(note)
        }
    }

    /// Owlink's name in the status bar, at the top left, if either tree
    /// has it: on iPadOS 27, tapping it opens the menu bar. Only something
    /// small in the left half of the status bar's strip counts (not the
    /// app, a window, or a title in a navigation bar below).
    func statusBarAppName(_ app: XCUIApplication) -> XCUIElement? {
        for (_, host) in menuBarHosts(app) {
            let named = host.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Owlink"))
            for e in named.allElementsBoundByIndex where e.exists && e.elementType != .application && e.elementType != .window {
                let f = e.frame
                if !f.isEmpty, f.minY >= 0, f.maxY <= 44, f.width < 300, f.midX < host.frame.midX { return e }
            }
        }
        return nil
    }

    /// Everything labelled in the top 80 points of both trees, for a
    /// failure's message: the log has it even where the attachments (in
    /// the result bundle) aren't at hand.
    func topStripReport(_ app: XCUIApplication) -> String {
        menuBarHosts(app).map { name, host in
            guard let root = try? host.snapshot() else { return "\(name): no snapshot" }
            var found: [String] = []
            func walk(_ e: XCUIElementSnapshot) {
                let f = e.frame
                if !e.label.isEmpty, !f.isEmpty, f.minY >= 0, f.maxY <= 80 {
                    found.append("\(e.elementType.rawValue) '\(e.label)' \(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))x\(Int(f.height))")
                }
                e.children.forEach(walk)
            }
            walk(root)
            return "\(name) top strip: [\(found.prefix(40).joined(separator: "; "))]"
        }.joined(separator: ". ")
    }

    /// Each way of asking for the hidden menu bar in turn, until `title`
    /// is in it: already showing; Owlink's name in the status bar (tapped);
    /// a short drag down from the middle of the top edge (a finger's way),
    /// a longer one, then the pointer at the top edge (a trackpad's way).
    /// What was tried is added to `tried`.
    func askForMenuBar(_ app: XCUIApplication, _ title: String,
                       tried: inout [String]) -> (element: XCUIElement, how: String)? {
        let top = XCUIApplication(bundleIdentifier: "com.apple.springboard").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0))
        func drag(_ points: CGFloat) {
            top.press(forDuration: 0.05, thenDragTo: top.withOffset(CGVector(dx: 0, dy: points)), withVelocity: .slow, thenHoldForDuration: 0.3)
        }
        let ways: [(String, TimeInterval, () -> Bool)] = [
            ("already showing", 0.5, { true }),
            ("a tap on Owlink in the status bar", 3, {
                guard let name = self.statusBarAppName(app) else { return false }
                self.tapMiddle(name)
                return true
            }),
            ("a 40-point drag down from the top edge", 3, { drag(40); return true }),
            ("a 100-point drag down from the top edge", 3, { drag(100); return true }),
            ("the pointer at the top edge", 3, { top.withOffset(CGVector(dx: 0, dy: 1)).hover(); return true }),
        ]
        for (way, wait, act) in ways {
            guard act() else {
                tried.append("\(way) (not in either tree)")
                continue
            }
            if let found = waitForMenuBarTitle(app, title, timeout: wait) { return (found.element, "\(way); \(found.how)") }
            tried.append(way)
        }
        return nil
    }

    /// An element of `app` whose label begins with `label` and can be
    /// tapped, in a list scrolled up to it if need be: the Settings app's
    /// sidebar is the first list, its detail the last.
    func settingsElement(_ app: XCUIApplication, _ label: String, inSidebar: Bool) -> XCUIElement? {
        let matches = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", label))
        for swipe in 0...6 {
            _ = matches.firstMatch.waitForExistence(timeout: swipe == 0 ? 5 : 1)
            if let e = matches.allElementsBoundByIndex.first(where: { $0.exists && $0.isHittable }) { return e }
            let lists = app.collectionViews.allElementsBoundByIndex + app.tables.allElementsBoundByIndex
            guard let list = inSidebar ? lists.first : lists.last, list.exists else { return nil }
            list.swipeUp()
        }
        return nil
    }

    /// Sets the simulator to Windowed Apps (Settings › Multitasking &
    /// Gestures) and, where there is the switch, keeps the menu bar shown
    /// (Automatically Show and Hide Menu Bar off), then brings Owlink back
    /// as it was. Both are put back when the test ends. A setting whose
    /// earlier value can't be read isn't changed, so nothing is left
    /// changed that can't be put back: if no mode reports itself selected,
    /// the mode is left alone and the summary says so. Returns what was
    /// done or what couldn't be found; the menu bar's not showing fails
    /// the test, with this in the message.
    func turnOnWindowedApps(_ app: XCUIApplication, _ state: String,
                            file: StaticString = #filePath, line: UInt = #line) -> String {
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        settings.terminate()
        settings.launch()
        var done: [String] = []
        func openPage() -> Bool {
            guard let row = settingsElement(settings, "Multitasking", inSidebar: true) else { return false }
            row.tap()
            sleep(1)
            return true
        }
        let autoHide = "Automatically Show and Hide Menu Bar"
        if !openPage() {
            done.append("no Multitasking row in Settings")
        } else if let windowed = settingsElement(settings, "Windowed Apps", inSidebar: false) {
            let modes = ["Full Screen Apps", "Windowed Apps", "Stage Manager"]
            let was = modes.first { mode in
                settings.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", mode))
                    .allElementsBoundByIndex.contains { $0.exists && $0.isSelected }
            }
            if let was {
                windowed.tap()
                sleep(2)
                done.append("chose Windowed Apps (was \(was))")
            } else {
                // Not switched: with no earlier mode to go back to, the
                // simulator would stay windowed for every later test.
                done.append("current mode unreadable (none of \(modes.joined(separator: " / ")) reports itself selected), so Windowed Apps was not chosen")
            }
            var hidWasOn = false
            let toggle = settings.switches[autoHide].firstMatch
            if toggle.waitForExistence(timeout: 3), toggle.isHittable, toggle.value as? String == "1" {
                // The row's own switch is at its trailing end.
                toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
                sleep(1)
                hidWasOn = toggle.value as? String == "0"
                done.append(hidWasOn ? "turned off \(autoHide)" : "couldn't turn off \(autoHide)")
            } else {
                done.append(toggle.exists ? "\(autoHide) left as it was" : "no \(autoHide) switch")
            }
            addTeardownBlock { [self] in
                // `was` is nil only where the mode was never changed.
                let restore = was.flatMap { $0 == "Windowed Apps" ? nil : $0 }
                guard hidWasOn || restore != nil else { return }
                settings.activate()
                if hidWasOn, toggle.waitForExistence(timeout: 3), toggle.isHittable, toggle.value as? String == "0" {
                    toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
                    sleep(1)
                }
                if let restore { settingsElement(settings, restore, inSidebar: false)?.tap() }
                settings.terminate()
            }
        } else {
            done.append("no Windowed Apps choice on the Multitasking page")
        }
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "\(device)-windowed apps setup-\(state)"
        shot.lifetime = .keepAlways
        add(shot)
        let summary = done.joined(separator: ", ")
        // Not launched again if it has gone: that would lose the screen
        // under test (the check after this says so).
        if app.state != .notRunning { app.activate() }
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10),
                      "\(state): Owlink didn't come back from Settings (\(summary))", file: file, line: line)
        sleep(2)
        return summary
    }

    /// Shows the iPad menu bar and returns `title` in it (askForMenuBar).
    /// If none of those ways shows it, the simulator is set to Windowed
    /// Apps (turnOnWindowedApps) and they are tried once more. A failure,
    /// with the screen and both trees attached and the top of both in the
    /// message, if `title` never shows: the test doesn't fall back to a
    /// key.
    func revealMenuBar(_ app: XCUIApplication, _ title: String, _ state: String,
                       file: StaticString = #filePath, line: UInt = #line) -> (element: XCUIElement, how: String)? {
        var tried: [String] = []
        if let found = askForMenuBar(app, title, tried: &tried) { return found }
        attachMenuBarState(app, "no menu bar before Windowed Apps-\(state)")
        let setup = turnOnWindowedApps(app, state, file: file, line: line)
        var again: [String] = []
        if let found = askForMenuBar(app, title, tried: &again) {
            return (found.element, "Windowed Apps setup (\(setup)), then \(found.how)")
        }
        attachMenuBarState(app, "no menu bar-\(state)")
        XCTFail("\(state): couldn't show the iPad menu bar's \(title) (tried: \(tried.joined(separator: "; ")). Windowed Apps setup: \(setup). Tried again: \(again.joined(separator: "; "))). \(shortcutsReport(app)). \(topStripReport(app))",
                file: file, line: line)
        return nil
    }

    /// A finger at the middle of `element`, whichever tree it is in (an
    /// element of the system's isn't always one XCUITest will tap itself).
    func tapMiddle(_ element: XCUIElement) {
        element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }

    /// The iPad menu bar's `menu` › `item`, by touch: the bar shown, the
    /// menu opened, the item tapped. Returns whether the item was enabled;
    /// a disabled one isn't tapped and the menu is closed again by its
    /// title (not by a tap beside it, which would close a sheet). A
    /// failure if the bar or the item can't be reached. What was found
    /// where is attached ("menu bar path").
    @discardableResult
    func chooseInMenuBar(_ app: XCUIApplication, menu: String = "Help", item: String = "Keyboard Shortcuts", _ state: String,
                         file: StaticString = #filePath, line: UInt = #line) -> Bool {
        guard let bar = revealMenuBar(app, menu, state, file: file, line: line) else { return false }
        tapMiddle(bar.element)
        guard let row = openMenuBarItem(app, item, timeout: 5) else {
            attachMenuBarState(app, "no menu bar item-\(state)")
            XCTFail("\(state): the menu bar's \(menu) (\(bar.how)) didn't open on \(item). \(shortcutsReport(app))", file: file, line: line)
            return false
        }
        let enabled = row.element.isEnabled
        let note = XCTAttachment(string: "\(state): \(menu) by \(bar.how); \(item) in \(row.how), \(enabled ? "enabled" : "disabled")")
        note.name = "\(device)-menu bar path-\(state)"
        note.lifetime = .keepAlways
        add(note)
        tapMiddle(enabled ? row.element : bar.element)
        sleep(1) // the menu's closing animation
        return enabled
    }

    /// The menu bar's Help › Keyboard Shortcuts, chosen in the bar itself
    /// while `window` is the one in front: `window`, with no Shortcuts
    /// sheet yet, gets one, and no other window gets one with it. No key
    /// is sent, and nothing is retried: the command either presents or
    /// this fails.
    func assertMenuBarPresents(_ app: XCUIApplication, in window: XCUIElement, _ state: String,
                               file: StaticString = #filePath, line: UInt = #line) {
        let before = shortcutsSheets(in: app)
        XCTAssertEqual(shortcutsSheets(in: window), 0, "\(state): a Shortcuts sheet is already up in the window", file: file, line: line)
        let enabled = chooseInMenuBar(app, state, file: file, line: line)
        XCTAssertTrue(enabled, "\(state): the menu bar's Help › Keyboard Shortcuts is disabled (nothing in the window answers it). \(shortcutsReport(app))",
                      file: file, line: line)
        _ = waitForShortcutsSheets(window, 1)
        XCTAssertEqual(shortcutsSheets(in: window), 1,
                       "\(state): Help › Keyboard Shortcuts was chosen in the menu bar and no Shortcuts sheet is in the window that asked (in another window, or the command wasn't answered). \(shortcutsReport(app))",
                       file: file, line: line)
        XCTAssertEqual(shortcutsSheets(in: app), before + 1,
                       "\(state): a Shortcuts sheet in a window that didn't ask. \(shortcutsReport(app))", file: file, line: line)
    }

    /// Asks again in the menu bar, with the sheet up, and gives a second
    /// sheet the time to come up: `scope` still shows `count`. (A
    /// disabled item can't stack one either.)
    func assertNoSecondSheetFromMenuBar(_ app: XCUIApplication, _ scope: XCUIElement, _ count: Int, _ state: String,
                                        file: StaticString = #filePath, line: UInt = #line) {
        chooseInMenuBar(app, state, file: file, line: line)
        sleep(2)
        XCTAssertEqual(shortcutsSheets(in: scope), count, "\(state): a second Shortcuts sheet on the first. \(shortcutsReport(app))",
                       file: file, line: line)
    }

    /// The document browser is alone in front in its window (the editor's
    /// dismissal over), Owlink is active, and nothing is on top of it.
    func settleInBrowser(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        if app.state != .runningForeground { app.activate() }
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 5), "Owlink isn't in front", file: file, line: line)
        XCTAssertTrue(documentWindow(app).waitForExistence(timeout: 5), "no document window. \(shortcutsReport(app))", file: file, line: line)
        XCTAssertEqual(shortcutsSheets(in: app), 0, "a Shortcuts sheet was left up. \(shortcutsReport(app))", file: file, line: line)
        sleep(1) // the editor's dismissal: UIKit presents nothing during it
        XCTAssertFalse(app.alerts.firstMatch.exists,
                       "an alert is over the document browser: \(app.alerts.firstMatch.exists ? app.alerts.firstMatch.label : "")", file: file, line: line)
    }

    // MARK: Waits

    /// `element` can be tapped, and still can on two more looks (not a
    /// single sample taken while a window is on its way in or out).
    func settlesHittable(_ element: XCUIElement, timeout: TimeInterval = 5) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        var run = 0
        repeat {
            run = element.exists && element.isHittable ? run + 1 : 0
            if run >= 3 { return true }
            usleep(300_000)
        } while Date() < deadline
        return false
    }

    // MARK: Tests

    /// Was testPresentShortcutsOverARoot (HelpMenuTests, which keeps
    /// `presentShortcuts(over:)`'s own answers). A window with nothing
    /// presented gets exactly one Shortcuts sheet, and asking again doesn't
    /// stack a second on it: the editor's (by the ••• menu, then by the
    /// key) and, on an iPad, the document browser's, by the menu bar's
    /// Help › Keyboard Shortcuts itself (the browser's only menu with it;
    /// the test key was dropped there). One Done leaves no sheet, so there
    /// never was a second under the first.
    ///
    /// Before the browser the same menu bar path is taken once in the
    /// editor: if it fails there too, it is the menu bar that couldn't be
    /// driven; if only the browser's fails, it is the browser's answer.
    func testPresentShortcutsOverARoot() throws {
        let app = launchForShortcuts()
        let window = documentWindow(app)
        XCTAssertTrue(window.exists, "no document window")
        XCTAssertTrue(window.textViews["editor.text"].firstMatch.exists, "the editor isn't in window.document")
        XCTAssertEqual(shortcutsSheets(in: app), 0)

        // The editor, from the ••• menu; again by the menu bar's command.
        openShortcutsFromMoreMenu(app)
        XCTAssertTrue(waitForShortcutsSheets(window, 1), "nothing from the ••• menu's Help › Keyboard Shortcuts. \(shortcutsReport(app))")
        XCTAssertEqual(shortcutsSheets(in: app), 1)
        shoot("help-shortcuts-editor")
        assertNoSecondSheet(app, app, 1, "editor, ••• menu then the key")
        dismissShortcuts(window)
        XCTAssertEqual(shortcutsSheets(in: app), 0, "a second sheet was under the first")

        // The editor, by the menu bar's command twice.
        assertKeyPresents(app, in: window, "editor")
        assertNoSecondSheet(app, app, 1, "editor, the key twice")
        dismissShortcuts(window)
        XCTAssertEqual(shortcutsSheets(in: app), 0, "a second sheet was under the first")

        // From here on, the menu bar itself: an iPhone has none, and its
        // document browser no menu with Keyboard Shortcuts at all.
        try XCTSkipIf(device != "ipad",
                      "the document browser's only Help › Keyboard Shortcuts is the iPad menu bar's (the editor's checks above ran)")

        // The editor, by the menu bar: the same path as the browser's below.
        assertMenuBarPresents(app, in: window, "editor, the menu bar")
        dismissShortcuts(window)
        XCTAssertEqual(shortcutsSheets(in: app), 0, "a second sheet was under the first")

        // The document browser, nothing presented: the menu bar, twice.
        assertBackReturnsToFiles(app, "Keyboard Shortcuts in the editor")
        settleInBrowser(app)
        assertMenuBarPresents(app, in: window, "document browser")
        shoot("help-shortcuts-browser")
        assertNoSecondSheetFromMenuBar(app, app, 1, "document browser, the menu bar twice")
        dismissShortcuts(window)
        XCTAssertEqual(shortcutsSheets(in: app), 0, "a second sheet was under the first")
    }

    /// Was testKeyboardShortcutsOverTheEditorsSheetAndAlert (HelpMenuTests,
    /// which keeps who answers and the guards). Over a sheet of the
    /// editor's the list goes on top of that sheet, in the same window:
    /// over Settings (the menu bar's command, by the test key) and over Ask
    /// Cedric's sheet (the ••• menu, then the key). Over an alert (Revert
    /// to Opened Version…'s confirmation), nothing; with the alert gone,
    /// the same key does present, so it was the alert that stopped it.
    func testKeyboardShortcutsOverTheEditorsSheetAndAlert() throws {
        let app = launchForShortcuts()
        // Opened read-only on iPhone: Revert to Opened Version… needs editing.
        beginEditing(app)
        let window = documentWindow(app)
        XCTAssertTrue(window.exists, "no document window")
        XCTAssertTrue(window.textViews["editor.text"].firstMatch.exists, "the editor isn't in window.document")
        let done = window.buttons[Self.shortcutsDone].firstMatch

        // Over Settings, by the menu bar's command.
        openMore(app)
        menuItem(app, "Settings").tap()
        XCTAssertTrue(settingsShown(app), "Settings didn't open")
        assertKeyPresents(app, in: window, "over Settings")
        XCTAssertTrue(settlesHittable(done), "the list isn't on top of Settings")
        shoot("help-shortcuts-over-settings")
        assertNoSecondSheet(app, app, 1, "over Settings, the key twice")
        dismissShortcuts(window)
        // Settings is still there under it: the list was on top of
        // Settings (UIKit presents one controller from each).
        XCTAssertTrue(settingsShown(app), "Settings went with the list: it wasn't on top of Settings")
        closeSettings(app)

        // Over Ask Cedric's sheet: the ••• menu above it, then the key.
        openAsk(app, sheet: true)
        waitForAskSheetToSettle(app)
        openShortcutsFromMoreMenu(app, tapMoreByCoordinate: true)
        XCTAssertTrue(waitForShortcutsSheets(window, 1), "nothing over Ask Cedric's sheet from the ••• menu. \(shortcutsReport(app))")
        XCTAssertEqual(shortcutsSheets(in: app), 1, "not only in the editor's window. \(shortcutsReport(app))")
        XCTAssertTrue(settlesHittable(done), "the list isn't on top of Ask Cedric's sheet")
        shoot("help-shortcuts-over-ask-sheet")
        dismissShortcuts(window)
        XCTAssertTrue(app.buttons["ask.done"].firstMatch.waitForExistence(timeout: 5), "Ask Cedric went with the list")
        assertKeyPresents(app, in: window, "over Ask Cedric's sheet, the menu bar's command")
        XCTAssertTrue(settlesHittable(done), "the list isn't on top of Ask Cedric's sheet")
        dismissShortcuts(window)
        XCTAssertTrue(app.buttons["ask.done"].firstMatch.waitForExistence(timeout: 5), "Ask Cedric went with the list")
        closeAskWithDone(app)

        // Over an alert: Revert to Opened Version…'s confirmation.
        openMore(app)
        openSubmenu(app, "More")
        let revert = scrolledMenuItem(app, "editor.revert")
        XCTAssertTrue(revert.isEnabled, "Revert to Opened Version… is disabled")
        revert.tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 5), "Revert to Opened Version… didn't ask")
        XCTAssertTrue(alert.staticTexts["Revert to the version you opened?"].exists, "not Revert's confirmation: \(alert.label)")
        sleep(1) // the alert's appearance animation
        sendShortcutsKey(app)
        sleep(2)
        XCTAssertEqual(shortcutsSheets(in: app), 0, "the list went up over an alert. \(shortcutsReport(app))")
        XCTAssertTrue(alert.exists, "the alert went")
        shoot("help-shortcuts-not-over-alert")
        alert.buttons["Cancel"].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 5), "the alert stayed after Cancel")
        // The key over the alert wasn't kept for later.
        sleep(1)
        XCTAssertEqual(shortcutsSheets(in: app), 0, "the list went up once the alert had gone. \(shortcutsReport(app))")
        // Positive control: the same key, with the alert gone, presents.
        assertKeyPresents(app, in: window, "the alert gone")
        dismissShortcuts(window)
    }
}
