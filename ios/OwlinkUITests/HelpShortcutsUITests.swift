import XCTest

/// Help › Keyboard Shortcuts in the real app (iOS parity #117): the sheet
/// goes up in the window the command came from, on top of a sheet the
/// editor shows, never over an alert, and once. These were snapshot tests
/// (HelpMenuTests); that target has no host app, where UIKit never
/// completes a presentation, so they run here.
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

    /// Asks again and gives a second sheet the time to come up: `scope`
    /// still shows `count`.
    func assertNoSecondSheet(_ app: XCUIApplication, _ scope: XCUIElement, _ count: Int, _ state: String,
                             file: StaticString = #filePath, line: UInt = #line) {
        sendShortcutsKey(app)
        sleep(2)
        XCTAssertEqual(shortcutsSheets(in: scope), count, "\(state): a second Shortcuts sheet on the first", file: file, line: line)
    }

    func documentWindow(_ app: XCUIApplication) -> XCUIElement { app.windows["window.document"].firstMatch }
    func previewWindow(_ app: XCUIApplication) -> XCUIElement { app.windows["window.preview"].firstMatch }

    /// Done on the Shortcuts sheet in `scope`; it goes.
    func dismissShortcuts(_ scope: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        let before = shortcutsSheets(in: scope)
        let done = scope.buttons["help.shortcuts.done"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 5), "no Done on the Shortcuts sheet", file: file, line: line)
        done.tap()
        XCTAssertTrue(waitForShortcutsSheets(scope, max(before - 1, 0)), "the Shortcuts sheet stayed after Done", file: file, line: line)
    }

    /// The ••• menu's More › Help › Keyboard Shortcuts (the touch path).
    func openShortcutsFromMoreMenu(_ app: XCUIApplication, tapMoreByCoordinate: Bool = false) {
        if tapMoreByCoordinate {
            // Over Ask Cedric's undimmed sheet XCUITest may count the
            // sheet's container as covering •••; a finger isn't stopped by it.
            let more = app.navigationBars.buttons["More"].firstMatch
            XCTAssertTrue(more.waitForExistence(timeout: 5), "no ••• above the sheet")
            more.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        } else {
            openMore(app)
        }
        openSubmenu(app, "More")
        openSubmenu(app, "Help")
        menuItem(app, "editor.menu.help.shortcuts").tap()
    }

    /// Was testKeyboardShortcutsOverTheEditorsSheetAndAlert (HelpMenuTests).
    /// Over a sheet of the editor's the command still reaches this
    /// window's editor (it doesn't fall through, nor is it dropped) and the
    /// list goes on top of that sheet, in the same window: over Settings
    /// (the menu bar's command, by the test key) and over Ask Cedric's
    /// sheet (the ••• menu, then the key). Over an alert (Revert to Opened
    /// Version…'s confirmation), nothing; with the alert gone, the same key
    /// does present, so it was the alert that stopped it.
    func testKeyboardShortcutsOverTheEditorsSheetAndAlert() throws {
        let app = launchForShortcuts()
        // Opened read-only on iPhone: Revert to Opened Version… needs editing.
        beginEditing(app)
        let list = app.textViews[Self.shortcutsList]
        let window = documentWindow(app)
        XCTAssertTrue(window.exists, "no document window")

        // Over Settings, by the menu bar's command.
        openMore(app)
        menuItem(app, "Settings").tap()
        XCTAssertTrue(settingsShown(app), "Settings didn't open")
        sendShortcutsKey(app)
        XCTAssertTrue(list.waitForExistence(timeout: 8),
                      "nothing over Settings: the command fell through to another responder or was dropped")
        XCTAssertEqual(shortcutsSheets(in: app), 1)
        XCTAssertEqual(shortcutsSheets(in: window), 1, "not in the editor's window")
        XCTAssertTrue(window.buttons["help.shortcuts.done"].firstMatch.isHittable, "the list isn't on top")
        shoot("help-shortcuts-over-settings")
        dismissShortcuts(window)
        // Settings is still there under it: the list was on top of
        // Settings (UIKit presents one controller from each).
        XCTAssertTrue(settingsShown(app), "Settings went with the list: it wasn't on top of Settings")
        closeSettings(app)

        // Over Ask Cedric's sheet: the ••• menu above it, then the key.
        openAsk(app, sheet: true)
        waitForAskSheetToSettle(app)
        openShortcutsFromMoreMenu(app, tapMoreByCoordinate: true)
        XCTAssertTrue(list.waitForExistence(timeout: 8), "nothing over Ask Cedric's sheet from the ••• menu")
        XCTAssertEqual(shortcutsSheets(in: window), 1, "not in the editor's window")
        shoot("help-shortcuts-over-ask-sheet")
        dismissShortcuts(window)
        XCTAssertTrue(app.buttons["ask.done"].firstMatch.waitForExistence(timeout: 5), "Ask Cedric went with the list")
        sendShortcutsKey(app)
        XCTAssertTrue(list.waitForExistence(timeout: 8), "nothing over Ask Cedric's sheet from the menu bar's command")
        XCTAssertEqual(shortcutsSheets(in: window), 1, "not in the editor's window")
        dismissShortcuts(window)
        XCTAssertTrue(app.buttons["ask.done"].firstMatch.waitForExistence(timeout: 5), "Ask Cedric went with the list")
        closeAskWithDone(app)

        // Over an alert: Revert to Opened Version…'s confirmation.
        openMore(app)
        openSubmenu(app, "More")
        let revert = menuItem(app, "editor.revert")
        XCTAssertTrue(revert.isEnabled, "Revert to Opened Version… is disabled")
        revert.tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 5), "Revert to Opened Version… didn't ask")
        XCTAssertTrue(alert.staticTexts["Revert to the version you opened?"].exists, "not Revert's confirmation: \(alert.label)")
        sleep(1) // the alert's appearance animation
        sendShortcutsKey(app)
        sleep(2)
        XCTAssertEqual(shortcutsSheets(in: app), 0, "the list went up over an alert")
        XCTAssertTrue(alert.exists, "the alert went")
        shoot("help-shortcuts-not-over-alert")
        alert.buttons["Cancel"].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 5), "the alert stayed after Cancel")
        // Positive control: the same key, with the alert gone, presents.
        sendShortcutsKey(app)
        XCTAssertTrue(list.waitForExistence(timeout: 8), "the key presents nothing even without the alert")
        XCTAssertEqual(shortcutsSheets(in: window), 1)
        dismissShortcuts(window)
    }

    /// Was testPresentShortcutsOverARoot (HelpMenuTests). A window with
    /// nothing presented gets exactly one Shortcuts sheet, and asking again
    /// doesn't stack a second on it: the editor's (by the ••• menu, then by
    /// the key) and the document browser's (by the key: its scene's and
    /// browser's `presentShortcuts(over:)`, whose root is the browser).
    /// One Done leaves no sheet, so there never was a second under the first.
    func testPresentShortcutsOverARoot() throws {
        let app = launchForShortcuts()
        let list = app.textViews[Self.shortcutsList]
        let window = documentWindow(app)
        XCTAssertTrue(window.exists, "no document window")
        XCTAssertEqual(shortcutsSheets(in: app), 0)

        // The editor, from the ••• menu; again by the menu bar's command.
        openShortcutsFromMoreMenu(app)
        XCTAssertTrue(list.waitForExistence(timeout: 8), "nothing from the ••• menu's Help › Keyboard Shortcuts")
        XCTAssertEqual(shortcutsSheets(in: window), 1)
        XCTAssertEqual(shortcutsSheets(in: app), 1)
        shoot("help-shortcuts-editor")
        assertNoSecondSheet(app, app, 1, "editor, ••• menu then the key")
        dismissShortcuts(window)
        XCTAssertEqual(shortcutsSheets(in: app), 0, "a second sheet was under the first")

        // The editor, by the menu bar's command twice.
        sendShortcutsKey(app)
        XCTAssertTrue(list.waitForExistence(timeout: 8), "nothing from the menu bar's command in the editor")
        XCTAssertEqual(shortcutsSheets(in: window), 1)
        assertNoSecondSheet(app, app, 1, "editor, the key twice")
        dismissShortcuts(window)
        XCTAssertEqual(shortcutsSheets(in: app), 0, "a second sheet was under the first")

        // The document browser, nothing presented.
        assertBackReturnsToFiles(app, "Keyboard Shortcuts in the editor")
        sleep(1)
        sendShortcutsKey(app)
        XCTAssertTrue(list.waitForExistence(timeout: 8), "nothing from the menu bar's command in the document browser")
        XCTAssertEqual(shortcutsSheets(in: window), 1, "not in the browser's window")
        XCTAssertEqual(shortcutsSheets(in: app), 1)
        shoot("help-shortcuts-browser")
        assertNoSecondSheet(app, app, 1, "document browser, the key twice")
        dismissShortcuts(window)
        XCTAssertEqual(shortcutsSheets(in: app), 0, "a second sheet was under the first")
    }

    /// Was testSceneDelegatesAnswerForTheirOwnWindow (HelpMenuTests). An
    /// iPad with the editor's window (A) and a detached preview's (B, Open
    /// Preview in New Window): the command from B goes up in B, not A;
    /// then from A, in A, also while B has its sheet; then from the
    /// document browser's window. Each asked twice: one sheet per window.
    ///
    /// Side by side (Stage Manager, windowed apps) the whole of it runs.
    /// With full-screen windows, B takes the screen and XCUITest has no way
    /// to bring A forward with B left up, so B's sheet is closed and B with
    /// it (its Close), and A is asked on its own.
    func testSceneDelegatesAnswerForTheirOwnWindow() throws {
        guard device == "ipad" else { throw XCTSkip("a second window (Open Preview in New Window): iPad only") }
        let app = launchForShortcuts()
        let tv = editor(app)
        let windowA = documentWindow(app)
        XCTAssertTrue(windowA.exists, "no document window")

        openMore(app)
        menuItem(app, "Preview").tap()
        let detach = app.collectionViews.buttons["Open Preview in New Window"].firstMatch
        guard detach.waitForExistence(timeout: 3) else {
            closeMenu(app)
            throw XCTSkip("no Open Preview in New Window here")
        }
        detach.tap()
        XCTAssertTrue(app.descendants(matching: .any)["detachedPreview.web"].waitForExistence(timeout: 10), "no preview window")
        let windowB = previewWindow(app)
        XCTAssertTrue(windowB.waitForExistence(timeout: 5), "the preview window has no window.preview")
        sleep(2) // the new window settles and becomes key
        let back = app.navigationBars.buttons["BackButton"].firstMatch
        let sideBySide = windowA.exists && tv.exists && tv.isHittable && back.exists && back.isHittable

        // From B (the key window: the one just opened): in B, not in A.
        primeHardwareKeyboard(app)
        sendShortcutsKey(app)
        XCTAssertTrue(waitForShortcutsSheets(windowB, 1), "not in the preview's window, which asked")
        XCTAssertEqual(shortcutsSheets(in: app), 1, "a sheet in a window that didn't ask")
        if windowA.exists { XCTAssertEqual(shortcutsSheets(in: windowA), 0, "in the editor's window, which didn't ask") }
        shoot("help-shortcuts-preview-window")
        assertNoSecondSheet(app, windowB, 1, "preview window")
        XCTAssertEqual(shortcutsSheets(in: app), 1, "asked again in B: a sheet in another window")

        if sideBySide {
            // From A, with B's sheet up: in A (B's doesn't count), B's stays.
            tapText(tv)
            sleep(1)
            sendShortcutsKey(app)
            XCTAssertTrue(waitForShortcutsSheets(windowA, 1), "dropped in the editor's window: the other window has the sheet")
            XCTAssertEqual(shortcutsSheets(in: windowB), 1, "the preview window's sheet went")
            XCTAssertEqual(shortcutsSheets(in: app), 2)
            shoot("help-shortcuts-both-windows")
            assertNoSecondSheet(app, windowA, 1, "editor window, with the preview's sheet up")
            XCTAssertEqual(shortcutsSheets(in: windowB), 1, "asked again in A: B's changed")
            dismissShortcuts(windowA)
            dismissShortcuts(windowB)
        } else {
            // Full-screen windows: B's sheet and B close, A comes back.
            dismissShortcuts(windowB)
            let close = app.buttons["detachedPreview.close"].firstMatch
            XCTAssertTrue(close.waitForExistence(timeout: 5), "no Close in the preview window")
            close.tap()
            XCTAssertTrue(tv.waitForExistence(timeout: 10), "the editor's window didn't come back")
            // The editor's window comes back inactive: activate it.
            if app.state != .runningForeground { app.activate() }
            XCTAssertTrue(windowA.waitForExistence(timeout: 5), "no document window")
            sleep(1)
            primeHardwareKeyboard(app)
            sendShortcutsKey(app)
            XCTAssertTrue(waitForShortcutsSheets(windowA, 1), "not in the editor's window, which asked")
            XCTAssertEqual(shortcutsSheets(in: app), 1)
            assertNoSecondSheet(app, windowA, 1, "editor window")
            dismissShortcuts(windowA)
        }

        // The document browser's window (closing the document closes its
        // preview windows): its own sheet, in its window.
        assertBackReturnsToFiles(app, "Keyboard Shortcuts in two windows")
        sleep(1)
        sendShortcutsKey(app)
        XCTAssertTrue(waitForShortcutsSheets(windowA, 1), "not in the document browser's window, which asked")
        XCTAssertEqual(shortcutsSheets(in: app), 1)
        assertNoSecondSheet(app, windowA, 1, "document browser")
        dismissShortcuts(windowA)
    }
}
