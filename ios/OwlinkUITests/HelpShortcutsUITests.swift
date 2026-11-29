import XCTest

/// Help › Keyboard Shortcuts in the real app (iOS parity #117): the sheet
/// goes up in the window the command came from, on top of a sheet the
/// editor shows, never over an alert, and once. Only where the sheet
/// appears is tested here: who answers the command (each scene delegate,
/// the browser, the preview, the editor, the scene handing off to its
/// editor) and the guards themselves (no root, an alert, already showing)
/// are HelpMenuTests' snapshot tests of the same names, which need no
/// presentation to complete (that target has no host app, where UIKit
/// never completes one).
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
    /// Owlink's bundle identifier: its windows' cards in the app switcher.
    static let appBundle = "app.owlink.ios"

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
    func previewWindow(_ app: XCUIApplication) -> XCUIElement { app.windows["window.preview"].firstMatch }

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

    // MARK: Which window is in front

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

    /// A point of `window` that `cover` (another window, possibly over it)
    /// leaves showing: the middle of the largest strip beside or below the
    /// cover (above it only if there is no other: a window's top edge has
    /// its controls). Nil if the cover hides all of it.
    func uncoveredPoint(of window: CGRect, besides cover: CGRect, on screen: CGRect) -> CGPoint? {
        let shown = screen.isEmpty ? window : window.intersection(screen)
        guard !shown.isEmpty else { return nil }
        guard !cover.isEmpty, shown.intersects(cover) else { return CGPoint(x: shown.midX, y: shown.midY) }
        let left = CGRect(x: shown.minX, y: shown.minY, width: cover.minX - shown.minX, height: shown.height)
        let right = CGRect(x: cover.maxX, y: shown.minY, width: shown.maxX - cover.maxX, height: shown.height)
        let below = CGRect(x: shown.minX, y: cover.maxY, width: shown.width, height: shown.maxY - cover.maxY)
        let above = CGRect(x: shown.minX, y: shown.minY, width: shown.width, height: cover.minY - shown.minY)
        func roomy(_ r: CGRect) -> Bool { r.width >= 44 && r.height >= 44 }
        let strip = [left, right, below].filter(roomy).max { $0.width * $0.height < $1.width * $1.height } ?? (roomy(above) ? above : nil)
        return strip.map { CGPoint(x: $0.midX, y: $0.midY) }
    }

    /// Brings `window` in front of the app's other window, `other`, and
    /// leaves `other` as it is (a sheet on it stays up): until `probe`, an
    /// element of `window`, can be tapped. Whichever of these does it:
    /// - nothing, if it already can be (windows side by side);
    /// - `tapToFront`: a tap on a part of `window` that shows beside
    ///   `other` (overlapping windows). Not for a window with a sheet up: a
    ///   tap beside a sheet closes it;
    /// - the app switcher, where each window has a card (full-screen
    ///   windows: the other window isn't on screen at all).
    /// A failure if none does: the test never closes `other` instead.
    func bringForward(_ app: XCUIApplication, _ window: XCUIElement, probe: XCUIElement, other: XCUIElement,
                      tapToFront: Bool, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        if settlesHittable(probe, timeout: 3) { return }
        var tried = ["it wasn't in front"]
        if tapToFront, window.exists, !window.frame.isEmpty {
            let frame = window.frame
            let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            let cover = other.exists ? other.frame : CGRect.null
            if let point = uncoveredPoint(of: frame, besides: cover, on: springboard.frame) {
                window.coordinate(withNormalizedOffset: CGVector(dx: (point.x - frame.minX) / frame.width,
                                                                 dy: (point.y - frame.minY) / frame.height)).tap()
                if settlesHittable(probe, timeout: 4) { return }
                tried.append("a tap at \(point) (window \(frame), the other \(cover)) didn't bring it forward")
            } else {
                tried.append("no part of it shows (window \(frame), the other \(cover))")
            }
        }
        let (reached, cards) = switchWindowInAppSwitcher(app) { self.settlesHittable(probe, timeout: 4) }
        if reached { return }
        tried.append("app switcher: \(cards)")
        XCTFail("couldn't bring \(what) forward with the other window left as it is: \(tried.joined(separator: "; ")). \(shortcutsReport(app))",
                file: file, line: line)
    }

    /// The app switcher (a swipe up from the bottom edge, held), then one
    /// of Owlink's cards, one not yet tried each time, until `ready`.
    /// Returns whether it was reached, and what was seen for a failure's
    /// message. Nothing in the app is touched.
    func switchWindowInAppSwitcher(_ app: XCUIApplication, until ready: () -> Bool) -> (Bool, String) {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        var tapped: [String] = []
        var seen: [String] = []
        for round in 1...4 {
            let edge = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 1.0))
            let middle = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55))
            edge.press(forDuration: 0.1, thenDragTo: middle, withVelocity: .slow, thenHoldForDuration: 1.0)
            sleep(1)
            let any = springboard.descendants(matching: .any)
            var cards = any.matching(NSPredicate(format: "identifier BEGINSWITH 'card:' AND identifier CONTAINS %@", Self.appBundle))
                .allElementsBoundByIndex
            if cards.isEmpty {
                cards = any.matching(NSPredicate(format: "identifier CONTAINS %@", Self.appBundle)).allElementsBoundByIndex
            }
            let names = cards.map(\.identifier)
            seen.append("round \(round): \(names.isEmpty ? "no card of Owlink's" : names.joined(separator: ", "))")
            guard let index = names.firstIndex(where: { !tapped.contains($0) }) else { break }
            tapped.append(names[index])
            cards[index].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            _ = app.wait(for: .runningForeground, timeout: 5)
            sleep(1)
            if ready() { return (true, seen.joined(separator: "; ")) }
        }
        // Out of the switcher, back to Owlink.
        app.activate()
        _ = app.wait(for: .runningForeground, timeout: 5)
        return (false, seen.joined(separator: "; ") + "; tapped \(tapped)")
    }

    /// The document browser is alone in front in its window (the document
    /// closed, and its preview windows with it), Owlink is active, and the
    /// keys are primed again: the next key is the browser window's.
    func settleInBrowser(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let preview = previewWindow(app)
        if preview.exists {
            XCTAssertTrue(preview.waitForNonExistence(timeout: 10),
                          "the preview window stayed after its document closed. \(shortcutsReport(app))", file: file, line: line)
        }
        if app.state != .runningForeground { app.activate() }
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 5), "Owlink isn't in front", file: file, line: line)
        XCTAssertTrue(documentWindow(app).waitForExistence(timeout: 5), "no document window. \(shortcutsReport(app))", file: file, line: line)
        XCTAssertEqual(shortcutsSheets(in: app), 0, "a Shortcuts sheet was left up. \(shortcutsReport(app))", file: file, line: line)
        sleep(1) // the editor's dismissal: UIKit presents nothing during it
        primeHardwareKeyboard(app)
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

    /// Was testPresentShortcutsOverARoot (HelpMenuTests, which keeps
    /// `presentShortcuts(over:)`'s own answers). A window with nothing
    /// presented gets exactly one Shortcuts sheet, and asking again doesn't
    /// stack a second on it: the editor's (by the ••• menu, then by the
    /// key) and the document browser's (by the key). One Done leaves no
    /// sheet, so there never was a second under the first.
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

        // The document browser, nothing presented.
        assertBackReturnsToFiles(app, "Keyboard Shortcuts in the editor")
        settleInBrowser(app)
        assertKeyPresents(app, in: window, "document browser")
        shoot("help-shortcuts-browser")
        assertNoSecondSheet(app, app, 1, "document browser, the key twice")
        dismissShortcuts(window)
        XCTAssertEqual(shortcutsSheets(in: app), 0, "a second sheet was under the first")
    }

    /// Was testSceneDelegatesAnswerForTheirOwnWindow (HelpMenuTests, which
    /// keeps who answers in each scene). An iPad with the editor's window
    /// (A) and a detached preview's (B, Open Preview in New Window):
    /// - from B: in B, not A; asked again, still one;
    /// - from A while B's sheet is still open: in A, its own; asked again,
    ///   still one; B's is still up, still one;
    /// - from the document browser's window, once its document is closed.
    ///
    /// B's sheet is never closed to let A ask. A is brought forward with B
    /// left as it is (`bringForward`: nothing to do side by side, a tap on
    /// A where it shows beside B, or A's card in the app switcher when the
    /// windows are full screen), and B's sheet is looked at again after A
    /// has asked: in place if B is still in the tree, else back in B by
    /// the app switcher.
    func testSceneDelegatesAnswerForTheirOwnWindow() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else {
            throw XCTSkip("a second window (Open Preview in New Window): iPad only")
        }
        let app = launchForShortcuts()
        let windowA = documentWindow(app)
        XCTAssertTrue(windowA.exists, "no document window")
        let textA = windowA.textViews["editor.text"].firstMatch
        XCTAssertTrue(textA.exists, "the editor isn't in window.document")

        // Open Preview in New Window, by its identifier: on an iPad it is
        // there, or this fails (scrolledMenuItem).
        openMore(app)
        openSubmenu(app, "Preview")
        scrolledMenuItem(app, "editor.menu.detachPreview").tap()
        let windowB = previewWindow(app)
        XCTAssertTrue(windowB.waitForExistence(timeout: 10), "no preview window (window.preview). \(shortcutsReport(app))")
        XCTAssertTrue(windowB.descendants(matching: .any)["detachedPreview.web"].firstMatch.waitForExistence(timeout: 10),
                      "the preview isn't in window.preview")
        let closeB = windowB.buttons["detachedPreview.close"].firstMatch
        let doneB = windowB.buttons[Self.shortcutsDone].firstMatch
        XCTAssertTrue(settlesHittable(closeB, timeout: 10), "the new preview window isn't in front. \(shortcutsReport(app))")
        sleep(1) // the new window becomes key

        // From B (the key window: the one just opened): in B, not in A.
        primeHardwareKeyboard(app)
        assertKeyPresents(app, in: windowB, "preview window")
        XCTAssertEqual(shortcutsSheets(in: windowA), 0, "in the editor's window, which didn't ask")
        shoot("help-shortcuts-preview-window")
        assertNoSecondSheet(app, windowB, 1, "preview window")
        XCTAssertEqual(shortcutsSheets(in: app), 1, "asked again in B: a sheet in another window. \(shortcutsReport(app))")

        // To A, with B's sheet left open.
        bringForward(app, windowA, probe: textA, other: windowB, tapToFront: true, "the editor's window")
        let bothInTree = windowB.exists
        if bothInTree {
            XCTAssertEqual(shortcutsSheets(in: windowB), 1, "the preview window's sheet went before the editor's window asked")
        }
        tapText(textA) // the editor's window is the key one
        sleep(1)
        if bothInTree {
            XCTAssertEqual(shortcutsSheets(in: windowB), 1, "the preview window's sheet went before the editor's window asked")
        }
        primeHardwareKeyboard(app)

        // From A, with B's sheet up: in A (B's doesn't count), B's stays.
        assertKeyPresents(app, in: windowA, "editor window, with the preview's sheet up (dropped: the other window has the sheet?)")
        if windowB.exists {
            XCTAssertEqual(shortcutsSheets(in: windowB), 1, "the preview window's sheet went")
            XCTAssertEqual(shortcutsSheets(in: app), 2, shortcutsReport(app))
        }
        shoot("help-shortcuts-both-windows")
        assertNoSecondSheet(app, windowA, 1, "editor window, with the preview's sheet up")
        if windowB.exists {
            XCTAssertEqual(shortcutsSheets(in: windowB), 1, "asked again in A: B's changed")
            XCTAssertEqual(shortcutsSheets(in: app), 2, shortcutsReport(app))
        }
        dismissShortcuts(windowA)

        // B's sheet is as it was: still up, still one. Looked at in place
        // if B is in the tree; if it isn't (full-screen windows), back in
        // B by the app switcher, never by a tap on B (a tap beside a
        // sheet closes it).
        if windowB.exists {
            XCTAssertEqual(shortcutsSheets(in: windowB), 1, "the preview window's sheet went while the editor's window asked")
        } else {
            bringForward(app, windowB, probe: doneB, other: windowA, tapToFront: false, "the preview's window")
        }
        // With B's Done in reach (always, after the app switcher): B's
        // sheet once more, then it closes. Out of reach (A over it), it was
        // counted above and goes with its window when the document closes.
        if settlesHittable(doneB, timeout: 2) {
            XCTAssertEqual(shortcutsSheets(in: windowB), 1, "the preview window's sheet went while the editor's window asked")
            XCTAssertEqual(shortcutsSheets(in: windowA), 0, "the editor window's sheet came back")
            dismissShortcuts(windowB)
            // Full-screen windows: B closes and A comes back, inactive
            // (XCUITest reports the app in the background).
            if !settlesHittable(windowA.navigationBars.buttons["BackButton"].firstMatch, timeout: 2) {
                XCTAssertTrue(settlesHittable(closeB), "no Close in the preview window")
                closeB.tap()
                XCTAssertTrue(textA.waitForExistence(timeout: 10), "the editor's window didn't come back. \(shortcutsReport(app))")
                if app.state != .runningForeground { app.activate() }
            }
        }

        // The document browser's window (closing the document closes its
        // preview windows): its own sheet, in its window.
        assertBackReturnsToFiles(app, "Keyboard Shortcuts in two windows")
        settleInBrowser(app)
        assertKeyPresents(app, in: windowA, "document browser")
        assertNoSecondSheet(app, windowA, 1, "document browser")
        XCTAssertEqual(shortcutsSheets(in: app), 1, shortcutsReport(app))
        dismissShortcuts(windowA)
    }
}
