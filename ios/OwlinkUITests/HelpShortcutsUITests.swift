import XCTest

/// Help › Keyboard Shortcuts in the real app (iOS parity #117): on top of
/// a sheet the editor shows, never over an alert, and once. Who answers
/// the command (each scene delegate, the browser, the preview, the editor,
/// the scene handing off to its editor) and the guards themselves (no
/// root, an alert, already showing) are HelpMenuTests' snapshot tests,
/// which need no presentation to complete (that target has no host app,
/// where UIKit never completes one). The real-app checks of which window
/// the sheet goes up in, with two windows and in the document browser,
/// are a separate harness item, not part of this file yet.
///
/// Two ways in:
/// - The ••• menu's More › Help › Keyboard Shortcuts, the touch path,
///   wherever the ••• menu can be reached.
/// - ⌃⌥⇧⌘K, a hidden key command only in a launch with
///   `-OwlinkUITestShortcutsKey` (HelpMenu.uiTestShortcutsKey). It sends the
///   menu bar's own `showKeyboardShortcuts(_:)` up the responder chain from
///   the key window's first responder, as the iPad menu bar's Help ›
///   Keyboard Shortcuts does, which XCUITest can't open. It is the only way
///   in over Settings or an alert, and in the document browser and a
///   preview window, which have no ••• menu.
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
