import XCTest
import UIKit
import CedricCore

/// Settings › "Reopen files from last session" and the stored last document.
@MainActor
final class LastOpenDocumentTests: XCTestCase {
    private var suites: [String] = []
    private var files: [URL] = []

    override func tearDown() async throws {
        for suite in suites { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        suites = []
        for url in files { try? FileManager.default.removeItem(at: url) }
        files = []
    }

    private func defaults() -> UserDefaults {
        let suite = "last-open-tests-\(UUID().uuidString)"
        suites.append(suite)
        return UserDefaults(suiteName: suite)!
    }

    private func tempFile(_ text: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("last-open-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        files.append(dir)
        let url = dir.appendingPathComponent("notes.md")
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    // MARK: Two windows

    /// astra-304: the window that lost the race to reopen the last document
    /// forgot it, though the other window had it open.
    func testAReopenThatFindsTheFileOpenInAnotherWindowKeepsTheRecord() throws {
        let url = try tempFile("text\n")
        let record = LastOpenDocument.shared
        let before = record.storedPath
        defer {
            OpenDocuments.openElsewhereForTests = nil
            RecoveryOffer.reopenCancelled()
            record.forget()
            if let before { record.remember(URL(fileURLWithPath: before)) }
        }
        let browser = DocumentBrowserViewController()
        record.remember(url)
        let stored = try XCTUnwrap(record.storedPath)
        OpenDocuments.openElsewhereForTests = { $0 == url }
        browser.reopenLastDocument(at: url)
        XCTAssertEqual(record.storedPath, stored)
        XCTAssertFalse(RecoveryOffer.reopenInFlight, "the reopen still ended")
    }

    // MARK: Viewers

    /// astra-226: a PDF that was open was not reopened: only the editor kept the record.
    func testAPDFIsReopenedUntilItsViewerIsLeft() throws {
        let url = try tempFile("x").deletingLastPathComponent().appendingPathComponent("paper.pdf")
        let page = CGRect(x: 0, y: 0, width: 200, height: 200)
        try UIGraphicsPDFRenderer(bounds: page).pdfData { $0.beginPage() }.write(to: url)
        let record = LastOpenDocument.shared
        let before = record.storedPath
        let wait = FileViewerController.reopenedLongEnough
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 820, height: 1180))
        defer {
            window.isHidden = true
            window.rootViewController = nil
            FileViewerController.reopenedLongEnough = wait
            RecoveryOffer.reopenCancelled()
            record.forget()
            if let before { record.remember(URL(fileURLWithPath: before)) }
        }
        func spin(_ seconds: TimeInterval = 15, until done: () -> Bool) {
            let end = Date().addingTimeInterval(seconds)
            while !done(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        }
        func viewer(from browser: DocumentBrowserViewController) throws -> FileViewerController {
            spin { browser.presentedViewController != nil }
            let nav = try XCTUnwrap(browser.presentedViewController as? UINavigationController)
            return try XCTUnwrap(nav.viewControllers.first as? FileViewerController)
        }
        RecoveryOffer.skipLaunchOffer()
        record.forget()
        let first = DocumentBrowserViewController()
        window.rootViewController = first
        window.makeKeyAndVisible()
        first.presentDocument(at: url)
        let opened = try viewer(from: first)
        XCTAssertEqual(record.resolve()?.lastPathComponent, "paper.pdf", "the next launch reopens it")
        opened.close()
        XCTAssertNil(record.storedPath, "closed: nothing to reopen")

        // Reopened at launch: off the record at first (a file that crashes the viewer), then on it.
        FileViewerController.reopenedLongEnough = 1.5
        record.remember(url)
        let second = DocumentBrowserViewController()
        window.rootViewController = second
        second.reopenLastDocument(at: url)
        let reopened = try viewer(from: second)
        XCTAssertNil(record.storedPath, "not until it has been up for a moment")
        spin { record.storedPath != nil }
        XCTAssertEqual(record.resolve()?.lastPathComponent, "paper.pdf")
        reopened.close()
        XCTAssertNil(record.storedPath)
    }

    // MARK: Setting

    func testUnsetSettingReopensAndExplicitValuesWin() {
        let d = defaults()
        XCTAssertNil(d.object(forKey: AppSettings.Key.reopenFilesFromLastSession))
        XCTAssertTrue(AppSettings.reopenFilesFromLastSession(in: d))
        XCTAssertTrue(SessionReopenPolicy.shouldReopen(explicit: nil))
        d.set(false, forKey: AppSettings.Key.reopenFilesFromLastSession)
        XCTAssertFalse(AppSettings.reopenFilesFromLastSession(in: d))
        d.set(true, forKey: AppSettings.Key.reopenFilesFromLastSession)
        XCTAssertTrue(AppSettings.reopenFilesFromLastSession(in: d))
    }

    func testKeyIsSharedWithTheMac() {
        XCTAssertEqual(AppSettings.Key.reopenFilesFromLastSession, "reopenFilesFromLastSession")
        XCTAssertEqual(AppSettings.Key.reopenFilesFromLastSession, SessionReopenPolicy.key)
    }

    /// A launch argument (`-reopenFilesFromLastSession NO`) arrives as a
    /// string: it counts, as on the Mac (ccdb2d8). Before, `as? Bool` read
    /// it as unset, so reopen stayed on.
    func testLaunchArgumentStringsCount() {
        let d = defaults()
        d.set("NO", forKey: AppSettings.Key.reopenFilesFromLastSession)
        XCTAssertFalse(AppSettings.reopenFilesFromLastSession(in: d))
        d.set("YES", forKey: AppSettings.Key.reopenFilesFromLastSession)
        XCTAssertTrue(AppSettings.reopenFilesFromLastSession(in: d))
        d.removeObject(forKey: AppSettings.Key.reopenFilesFromLastSession)
        XCTAssertTrue(AppSettings.reopenFilesFromLastSession(in: d), "unset: on")
    }

    /// Grok 4.7 review (0.5.2 parity, NIT 3): the Settings toggle shows
    /// what launch reads. An `@AppStorage` Bool read the launch argument's
    /// string as unset (on) while launch read it as off.
    func testSettingsToggleReadsAsLaunchDoes() {
        let d = defaults()
        d.set("NO", forKey: AppSettings.Key.reopenFilesFromLastSession)
        XCTAssertNil(d.object(forKey: AppSettings.Key.reopenFilesFromLastSession) as? Bool, "what @AppStorage saw: unset, so on")
        XCTAssertFalse(AppSettings.reopenFilesFromLastSession(in: d))
        XCTAssertEqual(AppSettings.reopenFilesFromLastSession(in: d), SessionReopenPolicy.shouldReopen(in: d))
        XCTAssertTrue(AppSettings.setReopenFilesFromLastSession(true, in: d))
        XCTAssertTrue(SessionReopenPolicy.shouldReopen(in: d))
        XCTAssertFalse(AppSettings.setReopenFilesFromLastSession(false, in: d))
        XCTAssertFalse(SessionReopenPolicy.shouldReopen(in: d))
    }

    // MARK: Store

    func testRememberedFileResolvesAndReads() throws {
        let store = LastOpenDocument(defaults: defaults())
        let url = try tempFile("# Draft")
        store.remember(url)
        let resolved = try XCTUnwrap(store.resolve())
        XCTAssertEqual(resolved.standardizedFileURL.resolvingSymlinksInPath().path,
                       url.standardizedFileURL.resolvingSymlinksInPath().path)
        XCTAssertEqual(try String(contentsOf: resolved, encoding: .utf8), "# Draft")
        XCTAssertNotNil(store.storedPath, "resolving keeps the record")
    }

    /// astra-525: the last file's path and bookmark were kept in the settings, which backups hold,
    /// with "Reopen files from last session" off.
    func testNothingIsKeptWithTheSettingOff() throws {
        let d = defaults()
        let store = LastOpenDocument(defaults: d)
        func nothingKept(_ what: String) {
            XCTAssertNil(d.object(forKey: LastOpenDocument.pathKey), what)
            XCTAssertNil(d.object(forKey: LastOpenDocument.bookmarkKey), what)
        }
        let url = try tempFile("private")
        store.remember(url)
        XCTAssertNotNil(store.storedPath, "on by default")
        AppSettings.setReopenFilesFromLastSession(false, in: d)
        store.settingChanged()
        nothingKept("turning it off deletes the record")
        store.remember(try tempFile("another"))
        nothingKept("opening a file with it off")
        store.moved(from: url, to: try tempFile("moved"))
        nothingKept("a file moved with it off")
        // A record an earlier version left is deleted at the next launch.
        d.set("/old/file.txt", forKey: LastOpenDocument.pathKey)
        LastOpenDocument(defaults: d).settingChanged()
        nothingKept("left by an earlier version")
    }

    /// Turned on again while a document is open: that one comes back at the next launch. A closed one doesn't.
    func testTurningTheSettingOnRemembersTheOpenDocument() throws {
        let d = defaults()
        AppSettings.setReopenFilesFromLastSession(false, in: d)
        let store = LastOpenDocument(defaults: d)
        let url = try tempFile("open")
        store.remember(url)
        AppSettings.setReopenFilesFromLastSession(true, in: d)
        store.settingChanged()
        XCTAssertEqual(store.resolve()?.lastPathComponent, url.lastPathComponent)
        store.forget(url)
        store.settingChanged()
        XCTAssertNil(store.storedPath)
    }

    func testDeletedFileResolvesToNilAndIsForgotten() throws {
        let d = defaults()
        let store = LastOpenDocument(defaults: d)
        let url = try tempFile("gone soon")
        store.remember(url)
        try FileManager.default.removeItem(at: url)
        XCTAssertNil(store.resolve())
        XCTAssertNil(store.storedPath)
        XCTAssertNil(d.object(forKey: LastOpenDocument.bookmarkKey))
    }

    /// astra-146: with the drive disconnected at one launch, the document
    /// was never reopened again.
    func testADocumentOnADriveThatIsAwayIsKeptForLater() throws {
        let d = defaults()
        let store = LastOpenDocument(defaults: d)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("drive-\(UUID().uuidString)", isDirectory: true)
        let away = folder.appendingPathExtension("away")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { for f in [folder, away] { try? FileManager.default.removeItem(at: f) } }
        let url = folder.appendingPathComponent("notes.txt")
        try Data("x".utf8).write(to: url)
        store.remember(url)
        // By path only: a bookmark would follow the renamed folder.
        d.removeObject(forKey: LastOpenDocument.bookmarkKey)
        try FileManager.default.moveItem(at: folder, to: away)
        XCTAssertNil(store.resolve())
        try FileManager.default.moveItem(at: away, to: folder)
        XCTAssertEqual(store.resolve()?.lastPathComponent, "notes.txt")
    }

    func testEmptyOrClearedStoreResolvesToNil() throws {
        let store = LastOpenDocument(defaults: defaults())
        XCTAssertNil(store.resolve())
        store.remember(try tempFile("x"))
        store.forget()
        XCTAssertNil(store.resolve())
    }

    /// A clean close forgets its own document only; a crash or a window
    /// going away calls nothing, so the record stays.
    func testCleanCloseForgetsOnlyThatDocument() throws {
        let store = LastOpenDocument(defaults: defaults())
        let a = try tempFile("a"), b = try tempFile("b")
        store.remember(a)
        store.remember(b)
        store.forget(a)
        XCTAssertNotNil(store.resolve(), "closing another window's document keeps the last one")
        store.forget(b)
        XCTAssertNil(store.resolve())
    }

    // MARK: Launch

    func testExplicitOpenAtLaunchWinsOverReopen() {
        XCTAssertFalse(LastOpenDocument.shouldReopenAtLaunch(openingExplicitFile: true, reopenSetting: true))
        XCTAssertFalse(LastOpenDocument.shouldReopenAtLaunch(openingExplicitFile: true, reopenSetting: false))
        XCTAssertFalse(LastOpenDocument.shouldReopenAtLaunch(openingExplicitFile: false, reopenSetting: false))
        XCTAssertTrue(LastOpenDocument.shouldReopenAtLaunch(openingExplicitFile: false, reopenSetting: true))
    }

    /// The first window decides for the whole launch: a file opened
    /// explicitly means no later window reopens the last document.
    func testFirstWindowDecidesOnceForTheLaunch() {
        var explicitFirst = LaunchReopenGate()
        XCTAssertFalse(explicitFirst.consider(openingExplicitFile: true, reopenSetting: true))
        XCTAssertTrue(explicitFirst.considered)
        XCTAssertFalse(explicitFirst.consider(openingExplicitFile: false, reopenSetting: true),
                       "a later window doesn't reopen")

        var reopenFirst = LaunchReopenGate()
        XCTAssertTrue(reopenFirst.consider(openingExplicitFile: false, reopenSetting: true))
        XCTAssertFalse(reopenFirst.consider(openingExplicitFile: false, reopenSetting: true),
                       "only once per launch")

        var settingOff = LaunchReopenGate()
        XCTAssertFalse(settingOff.consider(openingExplicitFile: false, reopenSetting: false))
        XCTAssertTrue(settingOff.considered)
    }

    /// Every way a reopen ends lets the launch offer through again.
    func testCancelledReopenStopsHoldingTheOffer() {
        let browser = DocumentBrowserViewController()
        RecoveryOffer.reopenStarted(browser)
        RecoveryOffer.reopenStarted(browser)
        XCTAssertTrue(RecoveryOffer.reopenInFlight)
        RecoveryOffer.reopenCancelled()
        XCTAssertFalse(RecoveryOffer.reopenInFlight)
    }

    // MARK: Security scope

    private final class ScopeLog {
        var starts: [URL] = []
        var stops: [URL] = []
        var grants = true
    }

    private func scopedStore(_ d: UserDefaults, _ log: ScopeLog) -> LastOpenDocument {
        LastOpenDocument(defaults: d,
                         startAccess: { log.starts.append($0); return log.grants },
                         stopAccess: { log.stops.append($0) })
    }

    func testResolvedScopeEndsWhenThatDocumentIsForgotten() throws {
        let log = ScopeLog()
        let store = scopedStore(defaults(), log)
        let a = try tempFile("a"), b = try tempFile("b")
        store.remember(a)
        let resolved = try XCTUnwrap(store.resolve())
        XCTAssertEqual(log.starts, [resolved])
        XCTAssertEqual(store.scopedURL, resolved)
        XCTAssertTrue(log.stops.isEmpty, "kept while the document is open")

        store.forget(b)
        XCTAssertTrue(log.stops.isEmpty, "another window's document leaves it")
        store.forget(a)
        XCTAssertEqual(log.stops, [resolved], "stopped on the URL that started it")
        XCTAssertNil(store.scopedURL)
        store.forget(a)
        XCTAssertEqual(log.stops.count, 1, "stopped once")
    }

    func testResolvingAgainEndsTheEarlierScope() throws {
        let log = ScopeLog()
        let store = scopedStore(defaults(), log)
        store.remember(try tempFile("a"))
        let first = try XCTUnwrap(store.resolve())
        let second = try XCTUnwrap(store.resolve())
        XCTAssertEqual(log.stops, [first])
        XCTAssertEqual(store.scopedURL, second)
    }

    func testMissingFileEndsTheScopeItStarted() throws {
        let log = ScopeLog()
        let store = scopedStore(defaults(), log)
        let url = try tempFile("gone")
        store.remember(url)
        try FileManager.default.removeItem(at: url)
        XCTAssertNil(store.resolve())
        // A bookmark to a deleted file may not resolve at all (no scope);
        // any scope that was started is stopped.
        XCTAssertEqual(log.stops, log.starts)
        XCTAssertNil(store.scopedURL)
    }

    /// No scope started (denied, or resolved by path): nothing to stop.
    func testUnstartedScopeIsNeverStopped() throws {
        let log = ScopeLog()
        log.grants = false
        let d = defaults()
        let store = scopedStore(d, log)
        let url = try tempFile("x")
        store.remember(url)
        XCTAssertNotNil(store.resolve())
        XCTAssertNil(store.scopedURL)
        store.forget(url)
        XCTAssertTrue(log.stops.isEmpty)

        log.grants = true
        store.remember(url)
        d.removeObject(forKey: LastOpenDocument.bookmarkKey)
        XCTAssertNotNil(store.resolve(), "found by path")
        XCTAssertTrue(log.starts.count == 1, "the path fallback starts no scope")
        store.forget(url)
        XCTAssertTrue(log.stops.isEmpty)
    }
}
