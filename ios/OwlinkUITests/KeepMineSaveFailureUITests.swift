import XCTest

/// astra-836 (HIGH, 0.7.3): Keep Mine on a file that cannot be written, then close the tab. UIKit's autosave gives up
/// without calling save(to:) or handleError, so nothing said the text was not saved and Close closed without asking.
/// Drives the real "was changed somewhere else" alert, then reads the file and the recovery drafts in the app's data
/// container (the simulator shares the Mac's file system).
final class KeepMineSaveFailureUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private let outside = "OUTSIDE VERSION from another app\n"
    private let marker = "MINEMARK073"

    private func launch(forceCopyFailure: Bool) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-OwlinkOpen", "sample.py", "-OwlinkFreshSample", "-OwlinkResetSettings"]
            + (forceCopyFailure ? ["-OwlinkForceKeepDiskFailure", "YES"] : [])
        app.launch()
        return app
    }

    /// The newest Documents/**/sample.py in any app data container of this simulator.
    private func documentFile() throws -> URL {
        let udid = try XCTUnwrap(ProcessInfo.processInfo.environment["SIMULATOR_UDID"])
        let home = try XCTUnwrap(ProcessInfo.processInfo.environment["SIMULATOR_HOST_HOME"])
        let apps = URL(fileURLWithPath: home).appendingPathComponent(
            "Library/Developer/CoreSimulator/Devices/\(udid)/data/Containers/Data/Application")
        let fm = FileManager.default
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline {
            var best: (URL, Date)?
            for c in (try? fm.contentsOfDirectory(at: apps, includingPropertiesForKeys: nil)) ?? [] {
                let docs = c.appendingPathComponent("Documents")
                guard let en = fm.enumerator(at: docs, includingPropertiesForKeys: nil) else { continue }
                for case let u as URL in en where u.lastPathComponent == "sample.py" {
                    if let d = (try? fm.attributesOfItem(atPath: u.path))?[.modificationDate] as? Date,
                       best == nil || d > best!.1 { best = (u, d) }
                }
            }
            if let best { return best.0 }
            Thread.sleep(forTimeInterval: 0.5)
        }
        XCTFail("no Documents/**/sample.py")
        throw NSError(domain: "drive", code: 1)
    }

    private func shot(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
    }

    /// Edit (unsaved), then change the file from outside at once; returns the alert.
    private func raiseChooser(_ app: XCUIApplication, file: URL, beforeAlert: () -> Void = {}) throws -> XCUIElement {
        let tv = app.textViews["editor.text"]
        XCTAssertTrue(tv.waitForExistence(timeout: 20), "editor didn't open")
        // Opened read-only on the iPhone: Edit first.
        let edit = app.navigationBars.buttons["editor.edit"]
        if edit.waitForExistence(timeout: 5), edit.label == "Edit" {
            edit.tap()
            let editing = NSPredicate(format: "label == 'Done'")
            wait(for: [XCTNSPredicateExpectation(predicate: editing, object: edit)], timeout: 5)
        }
        tv.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        tv.typeText(marker)
        print("DRIVE disk before outside write: \(diskText(file).debugDescription)")
        // Another app's write: coordinated, so the open document's presenter hears of it.
        var cerr: NSError?
        var wrote = false
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: file, options: .forReplacing, error: &cerr) { u in
            wrote = (try? Data(self.outside.utf8).write(to: u)) != nil
        }
        XCTAssertTrue(wrote, "outside write failed: \(String(describing: cerr))")
        let alert = app.alerts.firstMatch
        if !alert.waitForExistence(timeout: 15) {
            // Not delivered while foreground: go home and come back (UIDocument looks again on activation).
            XCUIDevice.shared.press(.home)
            Thread.sleep(forTimeInterval: 2)
            app.activate()
        }
        print("DRIVE disk after outside write: \(diskText(file).debugDescription)")
        XCTAssertTrue(alert.waitForExistence(timeout: 30), "the chooser alert never appeared (autosave may have won)")
        beforeAlert()
        return alert
    }

    private func diskText(_ f: URL) -> String { (try? String(contentsOf: f, encoding: .utf8)) ?? "<unreadable>" }

    /// Recovery drafts in the container whose text holds the marker and that were written after `since`.
    private func draftsWithMarker(_ file: URL, since: Date) -> [String] {
        let parts = file.pathComponents
        guard let i = parts.firstIndex(of: "Documents") else { return [] }
        let root = URL(fileURLWithPath: NSString.path(withComponents: Array(parts[0..<i])))
        var out: [String] = []
        let dir = root.appendingPathComponent("Library/Application Support/Owlink/Recovery")
        for u in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            let m = (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if m >= since, let d = try? Data(contentsOf: u), d.range(of: Data(marker.utf8)) != nil { out.append(u.lastPathComponent) }
        }
        return out
    }

    private func closeTab(_ app: XCUIApplication) {
        let back = app.navigationBars.buttons["BackButton"].firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 5), "the editor's back button")
        back.tap()
    }

    /// FIX (astra-836): Keep Mine on a file that cannot be written says the save failed, and closing the tab asks first.
    func testKeepMineOnAnUnwritableFileShowsTheFailureAndCloseAsks() throws {
        let started = Date()
        let app = launch(forceCopyFailure: false)
        let file = try documentFile()
        let alert = try raiseChooser(app, file: file)
        XCTAssertEqual(chmod(file.path, 0), 0)
        addTeardownBlock { chmod(file.path, 0o644) }
        continueAfterFailure = true
        alert.buttons["Keep Mine"].tap()
        // The failure is shown: the strip under the title says the save failed and the text is kept here.
        let strip = app.descendants(matching: .any)["editor.saveError"].firstMatch
        let shown = strip.waitForExistence(timeout: 30)
        print("SF1 error strip shown: \(shown)")
        XCTAssertTrue(shown, "after Keep Mine on an unwritable file the editor says the save failed")
        // Closing asks: the text is not saved, and says so.
        closeTab(app)
        let ask = app.alerts.firstMatch
        let asked = ask.waitForExistence(timeout: 10)
        print("SF1 close prompt: \(asked) \(ask.exists ? ask.label : "-") \(ask.exists ? ask.buttons.allElementsBoundByIndex.map { $0.label } : [])")
        XCTAssertTrue(asked, "closing a tab whose save failed asks first")
        if asked {
            XCTAssertTrue(ask.label.contains("isn’t saved"), "the prompt says the file isn’t saved: \(ask.label)")
            XCTAssertTrue(app.textViews["editor.text"].exists, "the tab is still open behind the prompt")
        }
        // The disk is untouched and the typed text is in a recovery draft.
        chmod(file.path, 0o644)
        XCTAssertEqual(diskText(file), outside, "the file on disk is untouched")
        XCTAssertFalse(draftsWithMarker(file, since: started).isEmpty, "a recovery draft holds the typed text")
        if asked { ask.buttons["Close"].tap() }
        Thread.sleep(forTimeInterval: 3)
        XCTAssertFalse(draftsWithMarker(file, since: started).isEmpty, "the recovery draft is kept after Close")
    }

    /// FIX (astra-836, g73 re-find): a close whose save fails must not close silently. No Keep Mine, no autosave yet:
    /// the file stops being writable right after typing, then the tab is closed. The failed save during the close stops
    /// the close and the "isn’t saved" prompt shows (the text stays in a recovery draft either way).
    func testCloseWhoseSaveFailsStopsAndAsks() throws {
        let started = Date()
        let app = launch(forceCopyFailure: false)
        let file = try documentFile()
        let tv = app.textViews["editor.text"]
        XCTAssertTrue(tv.waitForExistence(timeout: 20))
        let edit = app.navigationBars.buttons["editor.edit"]
        if edit.waitForExistence(timeout: 5), edit.label == "Edit" { edit.tap() }
        tv.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        tv.typeText(marker)
        let before = diskText(file)
        XCTAssertEqual(chmod(file.path, 0), 0)
        addTeardownBlock { chmod(file.path, 0o644) }
        continueAfterFailure = true
        closeTab(app)
        let ask = app.alerts.firstMatch
        let asked = ask.waitForExistence(timeout: 40)
        print("SF2 close prompt: \(asked) \(asked ? ask.label : "-") \(asked ? ask.buttons.allElementsBoundByIndex.map { $0.label } : [])")
        XCTAssertTrue(asked, "a close whose save fails stops and asks")
        if asked {
            // A file that can't be read can't be compared either: it counts as changed, and Keep Mine / Use Theirs asks.
            XCTAssertTrue(ask.label.contains("isn’t saved") || ask.label.contains("changed somewhere else"), "the prompt says why: \(ask.label)")
            XCTAssertTrue(app.textViews["editor.text"].exists, "the tab is still open behind the prompt")
        }
        chmod(file.path, 0o644)
        XCTAssertEqual(diskText(file), before, "the file on disk is untouched")
        XCTAssertFalse(draftsWithMarker(file, since: started).isEmpty, "a recovery draft holds the typed text")
        if asked { ask.buttons[ask.buttons["Close"].exists ? "Close" : "Keep Mine"].tap() }
    }

    /// GUARD: a normal close after a successful save shows no prompt, and the text reaches the file.
    func testNormalCloseAfterEditingShowsNoPromptAndSaves() throws {
        let app = launch(forceCopyFailure: false)
        let file = try documentFile()
        let tv = app.textViews["editor.text"]
        XCTAssertTrue(tv.waitForExistence(timeout: 20))
        let edit = app.navigationBars.buttons["editor.edit"]
        if edit.waitForExistence(timeout: 5), edit.label == "Edit" { edit.tap() }
        tv.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        tv.typeText(marker)
        closeTab(app)
        XCTAssertFalse(app.alerts.firstMatch.waitForExistence(timeout: 6), "no prompt on a normal close")
        XCTAssertFalse(app.textViews["editor.text"].exists, "the tab closed")
        let deadline = Date().addingTimeInterval(10)
        while !diskText(file).contains(marker), Date() < deadline { Thread.sleep(forTimeInterval: 0.5) }
        XCTAssertTrue(diskText(file).contains(marker), "the text was saved")
    }

    /// GUARD (astra-621): the copy-cap route still stops and asks again.
    func testKeepMineStillAsksAgainWhenTheFileGrewPastTheCopyCap() throws {
        let app = launch(forceCopyFailure: false)
        let file = try documentFile()
        let alert = try raiseChooser(app, file: file)
        var cerr: NSError?
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: file, options: .forReplacing, error: &cerr) { u in
            try? Data(repeating: UInt8(ascii: "x"), count: 21 * 1024 * 1024).write(to: u)
        }
        alert.buttons["Keep Mine"].tap()
        let again = app.alerts.firstMatch
        XCTAssertTrue(again.waitForExistence(timeout: 30), "the chooser came back")
        XCTAssertTrue(again.staticTexts.allElementsBoundByIndex.map { $0.label }.joined().contains("couldn’t keep a copy"), "no-copy wording")
        XCTAssertFalse(diskText(file).contains(marker), "nothing was written over the file")
        // An aborted Keep Mine is not a failed save: no error strip next to the chooser (reportAutosaveFailureIfSilent).
        XCTAssertFalse(app.descendants(matching: .any)["editor.saveError"].firstMatch.exists, "no failed-save strip while the chooser is up")
    }
}
