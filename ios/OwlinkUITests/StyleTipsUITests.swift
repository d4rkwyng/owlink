import XCTest

/// Settings › "Style tips in code" in the real app (iOS parity #96, UI
/// harness item 5a): the switch itself is tapped, on the real Settings
/// screen, and what it drives is read back from the screen. The unit tests
/// (StyleTipsTests) cover the defaults key, the row's .onChange post and
/// the recheck through the state the row binds to; which state the Toggle
/// itself drives only shows with a tap. Bound to Cedric’s Hints' state
/// instead (`isOn: $owlHints`), every one of those stays green, and both
/// tests here fail: the row would open on, and flip Cedric’s Hints.
///
/// `sample.py` (ios/Samples) has one bare `except:` and nothing else the
/// offline rules speak up about: no hint with style tips off, exactly
/// `rules.py.bare-except` with them on.
extension OwlinkUITests {
    static let styleTipsID = "settings.styleTips"
    /// The row above it has no identifier: found by its visible label
    /// (a typographic apostrophe, as in SettingsView).
    static let cedricsHintsLabel = "Cedric\u{2019}s Hints"
    /// The owl's label with nothing to say (OwlBadge.label(0)).
    static let owlQuietLabel = "Cedric"

    // MARK: Helpers

    func openSettingsFromMenu(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        openMore(app)
        menuItem(app, "Settings").tap()
        XCTAssertTrue(settingsShown(app), "Settings didn't open from the ••• menu", file: file, line: line)
    }

    func styleTipsSwitch(_ app: XCUIApplication) -> XCUIElement {
        app.switches[Self.styleTipsID].firstMatch
    }

    func cedricsHintsSwitch(_ app: XCUIApplication) -> XCUIElement {
        app.switches[Self.cedricsHintsLabel].firstMatch
    }

    /// "1" or "0", as a SwiftUI Toggle reports itself; nil for anything else.
    func switchValue(_ s: XCUIElement) -> String? {
        guard s.exists, let v = s.value as? String, v == "0" || v == "1" else { return nil }
        return v
    }

    /// The whole row is on screen in Settings: below its navigation bar and
    /// above the bottom of the form (a Form's rows off screen aren't in the
    /// hierarchy at all, or sit under the bar).
    private func settingsRowVisible(_ app: XCUIApplication, _ row: XCUIElement) -> Bool {
        guard row.exists else { return false }
        let frame = row.frame
        guard !frame.isEmpty else { return false }
        let done = app.navigationBars.buttons["Done"].firstMatch
        let top = done.exists ? done.frame.maxY : 0
        var bottom = app.windows.firstMatch.frame.maxY
        let form = app.collectionViews.firstMatch.exists ? app.collectionViews.firstMatch : app.tables.firstMatch
        if form.exists, !form.frame.isEmpty { bottom = min(bottom, form.frame.maxY) }
        return frame.minY >= top && frame.maxY <= bottom - 8
    }

    /// Scrolls Settings until the Cedric’s Hints and Style tips rows (one
    /// under the other, at the end of the Editor section) are both wholly
    /// on screen. A slow drag with a hold, not a swipe: no fling past them.
    func showHintSwitches(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let tips = styleTipsSwitch(app), hints = cedricsHintsSwitch(app)
        let window = app.windows.firstMatch
        func visible() -> Bool { settingsRowVisible(app, tips) && settingsRowVisible(app, hints) }
        _ = tips.waitForExistence(timeout: 2)
        for _ in 0..<12 where !visible() {
            // In the middle of the form (the rows' controls are at their
            // trailing edge), a quarter of the screen at a time.
            let from = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.62))
            let to = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.40))
            from.press(forDuration: 0.1, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.3)
            usleep(300_000)
        }
        XCTAssertTrue(tips.exists, "no \(Self.styleTipsID) switch in Settings", file: file, line: line)
        XCTAssertTrue(hints.exists, "no \(Self.cedricsHintsLabel) switch in Settings", file: file, line: line)
        XCTAssertTrue(visible(), "the Cedric’s Hints and Style tips rows didn't scroll onto the screen: "
                      + "hints \(hints.frame), style tips \(tips.frame)", file: file, line: line)
    }

    private func waitForValue(_ s: XCUIElement, _ want: String, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if switchValue(s) == want { return true }
            usleep(200_000)
        }
        return switchValue(s) == want
    }

    /// One real tap on a Settings switch, which must then show the other
    /// value. The tap goes to the switch control itself: the element inside
    /// the row if the row has one, else the row's trailing end, where the
    /// control is (a tap in the middle of a Form row doesn't flip it on
    /// every iOS). Only if the value hasn't moved is the row itself tapped,
    /// once.
    func flipSettingsSwitch(_ s: XCUIElement, _ name: String, to want: String,
                            file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(s.exists, "no \(name) switch", file: file, line: line)
        XCTAssertTrue(s.isEnabled, "\(name) is disabled", file: file, line: line)
        let before = switchValue(s)
        XCTAssertEqual(before, want == "1" ? "0" : "1", "\(name) before the tap", file: file, line: line)
        let control = s.switches.firstMatch
        if control.exists {
            control.tap()
        } else {
            s.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5)).withOffset(CGVector(dx: -40, dy: 0)).tap()
        }
        if !waitForValue(s, want, timeout: 3) {
            s.tap()
        }
        XCTAssertTrue(waitForValue(s, want, timeout: 5),
                      "tapping \(name) didn't flip it: \(before ?? "nil") → \(switchValue(s) ?? "nil"), expected \(want)",
                      file: file, line: line)
    }

    /// The other switch after a tap: still what it was, a moment later too.
    private func assertUnchanged(_ s: XCUIElement, _ name: String, _ want: String, _ when: String,
                                 file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(switchValue(s), want, "\(when): \(name) changed", file: file, line: line)
        usleep(500_000)
        XCTAssertEqual(switchValue(s), want, "\(when): \(name) changed", file: file, line: line)
    }

    private func owlSprite(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)["owl.sprite"]
    }

    // MARK: Case A: its own switch, independent of Cedric’s Hints

    /// With Cedric’s Hints off, the Style tips switch is still enabled and
    /// flips on and off; neither switch moves the other, in either
    /// direction; and what was set is what Settings shows when reopened.
    func testStyleTipsSwitchIsIndependentOfCedricsHints() throws {
        let app = launch("sample.py", fresh: true)
        _ = editor(app)
        openSettingsFromMenu(app)
        showHintSwitches(app)
        let tips = styleTipsSwitch(app), hints = cedricsHintsSwitch(app)
        let tipsName = "Style tips in code", hintsName = Self.cedricsHintsLabel

        // The defaults after -OwlinkResetSettings: hints on, style tips off.
        // (Bound to the hints' state, the style tips row would read "1" here.)
        XCTAssertEqual(switchValue(hints), "1", "Cedric’s Hints should start on")
        XCTAssertEqual(switchValue(tips), "0", "Style tips in code should start off")

        // Cedric’s Hints off: style tips stays as it was, and stays enabled.
        flipSettingsSwitch(hints, hintsName, to: "0")
        assertUnchanged(tips, tipsName, "0", "Cedric’s Hints tapped off")
        XCTAssertTrue(tips.isEnabled, "Style tips in code is greyed out with Cedric’s Hints off")

        // Style tips on, then off, with hints off: hints stays off.
        flipSettingsSwitch(tips, tipsName, to: "1")
        assertUnchanged(hints, hintsName, "0", "Style tips tapped on")
        flipSettingsSwitch(tips, tipsName, to: "0")
        assertUnchanged(hints, hintsName, "0", "Style tips tapped off")

        // The other way around: style tips on, then hints back on and off
        // again; style tips stays on throughout.
        flipSettingsSwitch(tips, tipsName, to: "1")
        assertUnchanged(hints, hintsName, "0", "Style tips tapped on again")
        flipSettingsSwitch(hints, hintsName, to: "1")
        assertUnchanged(tips, tipsName, "1", "Cedric’s Hints tapped on")
        flipSettingsSwitch(hints, hintsName, to: "0")
        assertUnchanged(tips, tipsName, "1", "Cedric’s Hints tapped off again")
        XCTAssertTrue(tips.isEnabled, "Style tips in code is greyed out with Cedric’s Hints off")

        // Stored, each under its own key: Settings reopened shows the same.
        closeSettings(app)
        openSettingsFromMenu(app)
        showHintSwitches(app)
        XCTAssertEqual(switchValue(styleTipsSwitch(app)), "1", "Style tips in code wasn't kept on")
        XCTAssertEqual(switchValue(cedricsHintsSwitch(app)), "0", "Cedric’s Hints wasn't kept off")
        XCTAssertTrue(styleTipsSwitch(app).isEnabled, "Style tips in code is greyed out with Cedric’s Hints off")
        flipSettingsSwitch(styleTipsSwitch(app), tipsName, to: "0")
        assertUnchanged(cedricsHintsSwitch(app), hintsName, "0", "Style tips tapped off after reopening")
        closeSettings(app)
    }

    // MARK: Case B: the open document is rechecked

    /// Cedric’s Hints on, a Python file with a bare `except:` open: the
    /// switch tapped on brings the bare-except hint with no edit to the
    /// text, and tapped off takes it away again.
    func testStyleTipsSwitchRechecksTheOpenDocument() throws {
        let app = launch("sample.py", fresh: true)
        let tv = editor(app)
        let text = tv.value as? String ?? ""
        XCTAssertTrue(text.contains("except:"), "sample.py has no bare except: \(text)")
        let owl = owlSprite(app)
        XCTAssertTrue(owl.waitForExistence(timeout: 10), "no owl")
        let title = app.staticTexts["owl.hint.title"]

        // Style tips off (the default): the rules have run (0.8 s after
        // the file opened) and he has nothing to say.
        sleep(3)
        XCTAssertEqual(owl.label, Self.owlQuietLabel, "a hint with style tips off")
        XCTAssertFalse(title.exists, "a hint bubble with style tips off")

        // On, in Settings; nothing else touched.
        openSettingsFromMenu(app)
        showHintSwitches(app)
        XCTAssertEqual(switchValue(cedricsHintsSwitch(app)), "1", "Cedric’s Hints should start on")
        XCTAssertEqual(switchValue(styleTipsSwitch(app)), "0", "Style tips in code should start off")
        flipSettingsSwitch(styleTipsSwitch(app), "Style tips in code", to: "1")
        assertUnchanged(cedricsHintsSwitch(app), Self.cedricsHintsLabel, "1", "Style tips tapped on")
        closeSettings(app)

        // The hint arrives with no edit: his badge, then his bubble.
        let badged = NSPredicate(format: "label CONTAINS 'hint'")
        let arrived = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: badged, object: owl)], timeout: 10)
        XCTAssertEqual(arrived, .completed, "style tips on: no hint for the bare except (owl: \(owl.label))")
        XCTAssertEqual(tv.value as? String ?? "", text, "the text changed")
        owl.tap()
        XCTAssertTrue(title.waitForExistence(timeout: 10), "no owl hint bubble")
        XCTAssertTrue(title.label.contains("except"), "not the bare-except hint: \(title.label)")

        // Off again: Settings still shows it on; the hint goes, bubble and badge.
        openSettingsFromMenu(app)
        showHintSwitches(app)
        XCTAssertEqual(switchValue(styleTipsSwitch(app)), "1", "Style tips in code wasn't kept on")
        flipSettingsSwitch(styleTipsSwitch(app), "Style tips in code", to: "0")
        assertUnchanged(cedricsHintsSwitch(app), Self.cedricsHintsLabel, "1", "Style tips tapped off")
        closeSettings(app)

        let gone = NSPredicate { _, _ in !title.exists && owl.exists && owl.label == Self.owlQuietLabel }
        let left = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: gone, object: nil)], timeout: 10)
        XCTAssertEqual(left, .completed,
                       "style tips off: the bare-except hint stayed (owl: \(owl.exists ? owl.label : "gone"), bubble: \(title.exists))")
        XCTAssertEqual(tv.value as? String ?? "", text, "the text changed")
    }
}
