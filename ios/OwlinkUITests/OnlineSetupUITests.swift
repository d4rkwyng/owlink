import XCTest

/// Settings › Cedric AI › Online Service in the real app: choosing it opens
/// the setup with its warning, and nothing is turned on until Allow is
/// tapped with what the service needs. No real service is reached: the
/// address is a closed port on this device, and no key is typed.
extension OwlinkUITests {
    private func scrollSettings(_ app: XCUIApplication, to e: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        let window = app.windows.firstMatch
        for _ in 0..<30 where !(e.exists && e.isHittable) {
            let from = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
            let to = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
            from.press(forDuration: 0.1, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.3)
            usleep(300_000)
        }
        XCTAssertTrue(e.exists && e.isHittable, "\(e) didn't scroll onto the screen", file: file, line: line)
    }

    private func choose(_ app: XCUIApplication, _ picker: XCUIElement, _ title: String, file: StaticString = #filePath, line: UInt = #line) {
        picker.tap()
        let item = app.buttons[title].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), "no \(title)", file: file, line: line)
        item.tap()
    }

    func testOnlineServiceIsTurnedOnOnlyInItsSetup() throws {
        let app = launch("README.md", fresh: true)
        _ = editor(app)
        openSettingsFromMenu(app)
        let engine = app.descendants(matching: .any)["settings.engine"].firstMatch
        let section = app.descendants(matching: .any)["settings.onlineSetUp"].firstMatch
        scrollSettings(app, to: engine)
        // An earlier run that stopped midway leaves the service on (hunt30-31).
        if engine.label.contains("Online Service") || (engine.value as? String)?.contains("Online Service") == true {
            choose(app, engine, "Apple Intelligence")
        }

        // Cancel leaves everything as it was.
        choose(app, engine, "Online Service")
        let allow = app.buttons["online.allow"].firstMatch
        XCTAssertTrue(allow.waitForExistence(timeout: 8), "the setup didn't open")
        shoot("online-setup")
        app.navigationBars["Online Service"].buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(allow.waitForNonExistence(timeout: 8))
        XCTAssertFalse(section.exists, "Cancel turned the service on")

        // Allow without a key says so and stays.
        choose(app, engine, "Online Service")
        XCTAssertTrue(allow.waitForExistence(timeout: 8))
        // The setup opens with the service chosen last, and this test leaves one that needs no key.
        let service = app.descendants(matching: .any)["online.service"].firstMatch
        choose(app, service, "OpenAI")
        allow.tap()
        XCTAssertTrue(app.staticTexts["Paste your API key."].waitForExistence(timeout: 5))
        shoot("online-no-key")

        // A server of one's own needs no key.
        choose(app, service, "Another service (URL)")
        let address = app.textFields["Address"].firstMatch
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        if address.value as? String != "https://127.0.0.1:9/v1" {
            address.tap()
            address.typeText("https://127.0.0.1:9/v1")
        }
        shoot("online-other")
        allow.tap()
        XCTAssertTrue(allow.waitForNonExistence(timeout: 8), "Allow didn't close the setup")
        scrollSettings(app, to: section)
        shoot("online-on")

        // Off again for the tests after this one.
        for _ in 0..<10 where !(engine.exists && engine.isHittable) { app.swipeDown(velocity: .slow) }
        choose(app, engine, "Apple Intelligence")
        XCTAssertTrue(section.waitForNonExistence(timeout: 5))
        let on = app.switches["settings.aiEnabled"].firstMatch
        if switchValue(on) == "1" { flipSettingsSwitch(on, "Use Cedric AI", to: "0") }
    }
}
