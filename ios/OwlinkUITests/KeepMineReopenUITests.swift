import XCTest
import CryptoKit

/// astra-836 (HIGH, 0.7.3): Keep Mine on a file that cannot be written, then close the tab. UIKit's autosave gives up
/// without calling save(to:) or handleError, so nothing said the text was not saved and Close closed without asking.
/// Drives the real "was changed somewhere else" alert, then reads the file and the recovery drafts in the app's data
/// container (the simulator shares the Mac's file system).
final class KeepMineReopenUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private let outside = "OUTSIDE VERSION from another app\n"
    private let marker = "MINEMARK073"

    private func relaunch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = []  // a plain launch: the browser, the launch offer, or the last document reopened
        app.launch()
        return app
    }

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

    private func diskSHA(_ f: URL) -> String { ((try? Data(contentsOf: f)).map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() }) ?? "<unreadable>" }

    private func diskText(_ f: URL) -> String { (try? String(contentsOf: f, encoding: .utf8)) ?? "<unreadable>" }

    /// astra-836: Keep Mine on a file that cannot be written, close the tab (the strip and the prompt show, answer Close),
    /// relaunch: the recovery draft is offered, Restore brings the typed text back, and the file on disk (its sha) never changed.
    func testTheDraftIsOfferedAndRestoredAfterTheCloseOfAnUnsavedKeepMine() throws {
        let app = launch(forceCopyFailure: false)
        let file = try documentFile()
        let alert = try raiseChooser(app, file: file)
        let shaOutside = diskSHA(file)
        XCTAssertEqual(chmod(file.path, 0), 0)
        addTeardownBlock { chmod(file.path, 0o644) }
        continueAfterFailure = true
        alert.buttons["Keep Mine"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["editor.saveError"].firstMatch.waitForExistence(timeout: 30), "the failed save is shown")
        app.navigationBars.buttons["BackButton"].firstMatch.tap()
        let ask = app.alerts.firstMatch
        XCTAssertTrue(ask.waitForExistence(timeout: 10), "closing asks")
        XCTAssertTrue(ask.label.contains("isn’t saved"), ask.label)
        ask.buttons["Close"].tap()
        Thread.sleep(forTimeInterval: 3)
        chmod(file.path, 0o644)
        XCTAssertEqual(diskSHA(file), shaOutside, "the file on disk is unchanged by the close")
        app.terminate()
        let app2 = relaunch()
        let offer = app2.alerts.firstMatch
        XCTAssertTrue(offer.waitForExistence(timeout: 40), "the recovery draft is offered")
        XCTAssertTrue(offer.label.contains("Restore?"), offer.label)
        shot(app2, "reopen-offer")
        offer.buttons["Restore"].tap()
        let tv = app2.textViews["editor.text"]
        XCTAssertTrue(tv.waitForExistence(timeout: 20), "the editor opens")
        Thread.sleep(forTimeInterval: 2)
        XCTAssertTrue(((tv.value as? String) ?? "").contains(marker), "Restore brings the typed text back")
        shot(app2, "reopen-restored")
        XCTAssertEqual(diskSHA(file), shaOutside, "the file on disk is still unchanged after Restore")
    }
}
