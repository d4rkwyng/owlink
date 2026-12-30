import XCTest
import UIKit
import CedricCore

/// Every iPad window comes back to its own document (astra-284).
@MainActor
final class WindowDocumentsTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("windows-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func file(_ name: String) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try "text\n".write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    func testAWindowReopensItsOwnDocumentWheneverItConnects() {
        func what(own: String? = nil, last: String? = "/b.md", others: [String] = [], first: Bool = true, explicit: Bool = false,
                  setting: Bool = true) -> WindowDocuments.Reopen {
            WindowDocuments.reopen(own: own, last: last, others: others, isFirst: first, openingExplicitFile: explicit, setting: setting)
        }
        XCTAssertEqual(what(own: "/a.md"), .own, "not the one another window opened last")
        XCTAssertEqual(what(own: "/a.md", first: false), .own, "the second window too, and one iPadOS had closed in the background")
        XCTAssertEqual(what(), .last, "a window from before windows kept theirs")
        XCTAssertEqual(what(first: false), .nothing, "a new window starts at the browser")
        XCTAssertEqual(what(others: ["/b.md"]), .nothing, "the other window brings that one back")
        XCTAssertEqual(what(own: "/a.md", explicit: true), .nothing)
        XCTAssertEqual(what(own: "/a.md", setting: false), .nothing)
    }

    /// A window's session (a test host may have none; WindowReopenUITests relaunches with the real one).
    private final class Session: DocumentRecordStorage {
        var userInfo: [String: Any] = [:]
        func stored(_ key: String) -> Any? { userInfo[key] }
        func store(_ value: Any?, _ key: String) { userInfo[key] = value }
    }

    func testEachWindowKeepsItsOwnRecord() throws {
        let session = Session(), window = "this window", last = LastOpenDocument.shared, lastBefore = last.storedPath
        WindowDocuments.useForTests(session, window: window)
        defer {
            WindowDocuments.useForTests(nil, window: window)
            last.forget()
            if let lastBefore { last.remember(URL(fileURLWithPath: lastBefore)) }
        }
        let a = try file("a.md"), b = try file("b.md")
        WindowDocuments.remember(a, in: window)
        XCTAssertNotNil(session.userInfo[LastOpenDocument.pathKey])
        XCTAssertEqual(DetachedPreviews.route(activities: [], session: session.userInfo), .editor, "still a document window")
        // Another window opens a document and closes it: this one's record stays.
        WindowDocuments.remember(b, in: "another window")
        WindowDocuments.forget(b, in: "another window")
        XCTAssertNil(last.storedPath)
        XCTAssertEqual(WindowDocuments.record(window)?.resolve()?.lastPathComponent, "a.md")
        let moved = folder.appendingPathComponent("c.md")
        try FileManager.default.moveItem(at: a, to: moved)
        WindowDocuments.moved(from: a, to: moved, in: window)
        XCTAssertEqual(WindowDocuments.record(window)?.resolve()?.lastPathComponent, "c.md")
        WindowDocuments.forget(moved, in: window)
        XCTAssertNil(session.userInfo[LastOpenDocument.pathKey], "closed: the window starts at the browser")
        XCTAssertNil(session.userInfo[LastOpenDocument.bookmarkKey])
    }

    /// FIX: a file opened before the browser's view is in its window was kept for no window: it wouldn't come back,
    /// and another window could open the same file a second time.
    func testAFileOpenedBeforeTheBrowserIsInItsWindowIsKeptForThatWindow() throws {
        let session = Session(), window = "starting window", last = LastOpenDocument.shared, lastBefore = last.storedPath
        WindowDocuments.useForTests(session, window: window)
        let url = try file("start.md")
        defer {
            WindowDocuments.useForTests(nil, window: window)
            for w in [window, "main"] { OpenDocuments.registry.removeAll(window: w) }
            last.forget()
            if let lastBefore { last.remember(URL(fileURLWithPath: lastBefore)) }
        }
        let browser = DocumentBrowserViewController(sessionID: window)
        XCTAssertNil(browser.viewIfLoaded?.window)
        browser.presentDocument(at: url)
        let end = Date().addingTimeInterval(20)
        while !OpenDocuments.isOpen(url.standardizedFileURL.path), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertEqual(OpenDocuments.registry.owner(ofPath: url.standardizedFileURL.path), window, "another window wouldn't know it is open here")
        XCTAssertNotNil(session.userInfo[LastOpenDocument.pathKey], "the window would come back without it")
    }

    /// FIX: at some launches iOS 26.0 says the window on screen is discarded and lists no open windows. Its files were
    /// forgotten then, and another window could open one of them a second time.
    func testAConnectedWindowIsStillThereWhenTheSystemListsNone() {
        func live(_ listed: [String], _ connected: [String]) -> String? {
            OpenDocuments.live("w", listed: listed, connected: connected, id: { $0 })
        }
        XCTAssertEqual(live([], ["w"]), "w")
        XCTAssertEqual(live(["w"], []), "w", "put away by iPadOS")
        XCTAssertNil(live(["a"], ["b"]), "closed for good")
    }

    /// A draft from a crash is offered once every window is done, by the browser that shows.
    func testTheRecoveryOfferWaitsForEveryWindow() {
        let a = DocumentBrowserViewController(), b = DocumentBrowserViewController()
        defer { RecoveryOffer.reopenCancelled() }
        RecoveryOffer.reopenStarted(a)
        RecoveryOffer.reopenStarted(b)
        RecoveryOffer.reopenFinished(opened: true, browser: a)
        XCTAssertTrue(RecoveryOffer.reopenInFlight, "the other window is still opening its document")
        RecoveryOffer.reopenFinished(opened: true, browser: b)
        XCTAssertFalse(RecoveryOffer.reopenInFlight)
    }
}
