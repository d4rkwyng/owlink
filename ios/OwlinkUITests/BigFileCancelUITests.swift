import XCTest
import CryptoKit

/// The real flow for a big file's open notice: a ~200 MB file in the app's
/// Documents, Cancel tapped while it is read, and the user's file never
/// written: same MD5, same modification time, after Cancel, after opening
/// it again to the end, and after the app goes to the background and back.
///
/// The app makes the file itself (`-OwlinkMakeBigFile 200`, debug builds:
/// created with O_EXCL, never over an existing file) and paces its read
/// (`-OwlinkOpenPaceMs`, debug builds) so the notice can be seen and Cancel
/// pressed before the read ends; the simulator shares the Mac's file system,
/// so the test reads the file in the app's data container directly.
final class BigFileCancelUITests: XCTestCase {
    private static let megabytes = 200
    /// Flow 2 opens its file to the end, which on the simulator takes the main
    /// thread more than 5 minutes for 200 MB (see flow 2), so it uses this size.
    private static let finishMegabytes = 48

    override func setUp() {
        continueAfterFailure = false
    }

    private func launch(_ name: String, paced: Bool, make: Bool, megabytes: Int = BigFileCancelUITests.megabytes,
                        paceMs: Int? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        var args = ["-OwlinkOpen", name, "-OwlinkResetSettings"]
        if make { args += ["-OwlinkMakeBigFile", "\(megabytes)"] }
        if paced { args += ["-OwlinkOpenPaceMs", "\(paceMs ?? (megabytes < 100 ? 2000 : 250))"] }
        app.launchArguments = args
        app.launch()
        return app
    }

    /// Documents/<name> in the app's data container (the newest, if several).
    private struct DocumentNeverArrived: Error {}

    private func documentsFile(_ name: String, waitForSize: Bool, minBytes: Int) throws -> URL {
        let udid = try XCTUnwrap(ProcessInfo.processInfo.environment["SIMULATOR_UDID"], "SIMULATOR_UDID is not set")
        let home = try XCTUnwrap(ProcessInfo.processInfo.environment["SIMULATOR_HOST_HOME"], "SIMULATOR_HOST_HOME is not set")
        let apps = URL(fileURLWithPath: home).appendingPathComponent(
            "Library/Developer/CoreSimulator/Devices/\(udid)/data/Containers/Data/Application")
        let fm = FileManager.default
        let deadline = Date().addingTimeInterval(60)
        var lastSize = -1
        while Date() < deadline {
            var found: [(URL, Date, Int)] = []
            for container in (try? fm.contentsOfDirectory(at: apps, includingPropertiesForKeys: nil)) ?? [] {
                let file = container.appendingPathComponent("Documents").appendingPathComponent(name)
                if let a = try? fm.attributesOfItem(atPath: file.path), let d = a[.modificationDate] as? Date {
                    found.append((file, d, (a[.size] as? NSNumber)?.intValue ?? 0))
                }
            }
            if let newest = found.max(by: { $0.1 < $1.1 }) {
                if !waitForSize { return newest.0 }
                // Complete: big enough, and the same size twice.
                if newest.2 >= minBytes, newest.2 == lastSize { return newest.0 }
                lastSize = newest.2
            }
            Thread.sleep(forTimeInterval: 0.5)
        }
        // A skip here hid a file that never arrived (or never reached full size) as a pass: fail.
        XCTFail("no complete Documents/\(name) in \(apps.path) after 60 s")
        throw DocumentNeverArrived()
    }

    private struct Snapshot: Equatable, CustomStringConvertible {
        let md5: String
        let size: Int
        let mtime: String
        var description: String { "md5=\(md5) size=\(size) mtime=\(mtime)" }
    }

    private func snapshot(_ url: URL) throws -> Snapshot {
        var st = stat()
        XCTAssertEqual(stat(url.path, &st), 0)
        var md5 = Insecure.MD5()
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        while let d = try h.read(upToCount: 8 * 1024 * 1024), !d.isEmpty { md5.update(data: d) }
        let digest = md5.finalize().map { String(format: "%02x", $0) }.joined()
        return Snapshot(md5: digest, size: Int(st.st_size), mtime: "\(st.st_mtimespec.tv_sec).\(String(format: "%09d", st.st_mtimespec.tv_nsec))")
    }

    private func note(_ line: String) {
        print("BIGCANCEL \(line)")
        let a = XCTAttachment(string: line)
        a.name = "evidence"
        a.lifetime = .keepAlways
        add(a)
    }

    private func shot(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    /// Launches paced, waits for the notice, returns the file's snapshot taken before it.
    private func openToTheNotice(_ name: String, make: Bool, megabytes: Int = BigFileCancelUITests.megabytes,
                                 paceMs: Int? = nil) throws -> (XCUIApplication, URL, Snapshot) {
        let app = launch(name, paced: true, make: make, megabytes: megabytes, paceMs: paceMs)
        let minBytes = megabytes * 1_000_000
        let url = try documentsFile(name, waitForSize: make, minBytes: minBytes)
        let before = try snapshot(url)
        XCTAssertGreaterThanOrEqual(before.size, minBytes)
        return (app, url, before)
    }

    private func cancelMidRead(_ app: XCUIApplication, tag: String) {
        let cancel = app.buttons["openProgress.cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 30), "no open notice with a Cancel button")
        let status = app.staticTexts["openProgress.status"]
        XCTAssertTrue(status.exists, "no progress line")
        shot(app, "\(tag)-1-sheet-mid-read")
        note("\(tag) status while reading: \(status.label)")
        XCTAssertTrue(status.label.hasPrefix("Read "), "not mid-read: \(status.label)")
        cancel.tap()
        shot(app, "\(tag)-2-just-after-cancel-tap")
        let gone = NSPredicate(format: "exists == false")
        wait(for: [XCTNSPredicateExpectation(predicate: gone, object: cancel)], timeout: 60)
        XCTAssertFalse(app.textViews["editor.text"].exists, "an editor opened after Cancel")
        shot(app, "\(tag)-3-after-cancel")
    }

    private func assertUnchanged(_ url: URL, _ before: Snapshot, tag: String, when: String) throws {
        let after = try snapshot(url)
        note("\(tag) \(when): before \(before) | after \(after)")
        XCTAssertEqual(after.md5, before.md5, "\(tag) \(when): md5 changed")
        XCTAssertEqual(after.size, before.size, "\(tag) \(when): size changed")
        XCTAssertEqual(after.mtime, before.mtime, "\(tag) \(when): mtime changed")
    }

    func testFlow1CancelMidReadLeavesTheFileUntouched() throws {
        let name = "bigcancel-1-\(UUID().uuidString.prefix(8)).txt"
        let (app, url, before) = try openToTheNotice(name, make: true)
        note("flow1 BEFORE \(before)")
        cancelMidRead(app, tag: "flow1")
        // Past any autosave timer.
        sleep(5)
        try assertUnchanged(url, before, tag: "flow1", when: "after Cancel")
        app.terminate()
        try assertUnchanged(url, before, tag: "flow1", when: "after the app quit")
    }

    func testFlow2CancelOfAFileOpenedLaterLeavesItUntouched() throws {
        let name = "bigcancel-2a-\(UUID().uuidString.prefix(8)).txt"
        let (app, url, before) = try openToTheNotice(name, make: true, megabytes: Self.finishMegabytes)
        note("flow2a BEFORE \(before)")
        cancelMidRead(app, tag: "flow2a")
        sleep(3)
        try assertUnchanged(url, before, tag: "flow2a", when: "after Cancel")
        app.terminate()
        try assertUnchanged(url, before, tag: "flow2a", when: "after the app quit")
    }

    /// Was disabled for astra-209 (a big file's open held the main thread, so
    /// the editor couldn't be queried); re-enabled with that fix.
    func testFlow2OpenAgainAfterCancelShowsTheFileAndLeavesItUntouched() throws {
        let name = "bigcancel-2-\(UUID().uuidString.prefix(8)).txt"
        var (app, url, before) = try openToTheNotice(name, make: true, megabytes: Self.finishMegabytes)
        note("flow2 BEFORE \(before)")
        cancelMidRead(app, tag: "flow2")
        sleep(3)
        try assertUnchanged(url, before, tag: "flow2", when: "after Cancel")
        app.terminate()
        // Again, not paced, to the end.
        app = launch(name, paced: false, make: false)
        // The main thread is busy putting the file into the editor: a UI query made
        // meanwhile times out ("Failed to get matching snapshots"), so let it finish first.
        sleep(30)
        let editor = app.textViews["editor.text"]
        XCTAssertTrue(editor.waitForExistence(timeout: 240), "the file didn't open after a cancelled open")
        shot(app, "flow2-4-opened-after-cancel")
        // The editor's own value is not read: asking a 200 MB text view for it is not what is under test.
        XCTAssertFalse(app.buttons["openProgress.cancel"].exists, "the notice is still up")
        let title = app.navigationBars.firstMatch.identifier
        note("flow2 editor open; first navigation bar: \(title)")
        sleep(5)
        try assertUnchanged(url, before, tag: "flow2", when: "after opening it to the end")
        app.terminate()
        try assertUnchanged(url, before, tag: "flow2", when: "after the app quit")
    }

    /// GUARD: a file read before the browser is ready still gets its editor. (On an iPad it often did not: the test below
    /// caught it every time, this one only when the read was fast enough.)
    func testFlow2ABigFileOpenedAtLaunchReachesTheEditor() {
        let name = "bigcancel-2b-\(UUID().uuidString.prefix(8)).txt"
        launch(name, paced: false, make: true, megabytes: 24).terminate()
        let app = launch(name, paced: false, make: false)
        XCTAssertTrue(app.textViews["editor.text"].waitForExistence(timeout: 60), "the file didn't open")
        XCTAssertFalse(app.buttons["openProgress.cancel"].exists, "the notice is still up")
    }

    func testFlow3CancelThenBackgroundAndBackLeavesTheFileUntouched() throws {
        let name = "bigcancel-3-\(UUID().uuidString.prefix(8)).txt"
        let (app, url, before) = try openToTheNotice(name, make: true)
        note("flow3 BEFORE \(before)")
        cancelMidRead(app, tag: "flow3")
        XCUIDevice.shared.press(.home)
        sleep(4)
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30))
        shot(app, "flow3-4-back-from-background")
        sleep(3)
        try assertUnchanged(url, before, tag: "flow3", when: "after Home and back")
        app.terminate()
        try assertUnchanged(url, before, tag: "flow3", when: "after the app quit")
    }

    func testFlow4BackgroundMidReadThenCancelLeavesTheFileUntouched() throws {
        let name = "bigcancel-4-\(UUID().uuidString.prefix(8)).txt"
        // The read must outlast the trip to the Home Screen on a busy Mac: once it is over, the text fills
        // the editor for minutes and no question about the screen is answered.
        let (app, url, before) = try openToTheNotice(name, make: true, paceMs: 1000)
        note("flow4 BEFORE \(before)")
        XCTAssertTrue(app.buttons["openProgress.cancel"].waitForExistence(timeout: 30))
        // Home while the read is still going, then back, then Cancel.
        XCUIDevice.shared.press(.home)
        sleep(2)
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30))
        if app.buttons["openProgress.cancel"].waitForExistence(timeout: 10) {
            cancelMidRead(app, tag: "flow4")
        } else {
            note("flow4: the read finished while in the background; no Cancel to tap")
            shot(app, "flow4-read-finished-in-background")
        }
        sleep(4)
        try assertUnchanged(url, before, tag: "flow4", when: "after background mid-read and Cancel")
    }
}
