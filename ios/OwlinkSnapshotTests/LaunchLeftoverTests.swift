import XCTest
import UIKit
import CedricCore

/// astra-650b: the launch-time form of astra-650. A draft was left by a previous session for path P; before the next
/// launch P is REPLACED by a different file (new identity), by delete + recreate or by an atomic rename. The launch
/// flow (`RecoveryOffer.offerLeftovers` -> `offer`) asks `resolve(r)` for the file to restore into; on the Restore
/// answer it presents the document at that URL with the draft, or, with none, `notFoundAlert`.
///
/// DRIVEN here: `RecoveryOffer.resolve` (the same function `offer` calls, made internal for this test), the store's
/// `settleAtLaunch` decision for its result, and `RecoveryOffer.notFoundAlert` (what `offer` shows when `resolve`
/// returns nil), built and presented. NOT driven: `offerLeftovers`'s guards, `browser.present` of the Restore alert,
/// the Restore button's closure and `presentDocument(at:recovered:)` itself (that needs a live document browser).
/// "No restore writes into the replaced file" is therefore established as: no restore target is offered for it, and
/// its bytes are unchanged.
@MainActor
final class LaunchLeftoverTests: XCTestCase {
    private var windows: [UIWindow] = []
    private var cleanup: [() -> Void] = []

    override func tearDown() async throws {
        for w in windows { w.isHidden = true; w.rootViewController = nil }
        windows = []
        cleanup.forEach { $0() }
        cleanup = []
    }

    private enum Replace { case deleteAndRecreate, atomicRename }

    /// A draft as RecoveryWriter makes it (minimal bookmark, device+inode identity), a store holding it, then P replaced.
    private func leftover(replacedBy how: Replace) throws -> (record: RecoveryRecord, path: URL, store: RecoveryStore) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("owl-650b-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        cleanup.append { try? FileManager.default.removeItem(at: folder) }
        let p = folder.appendingPathComponent("notes.txt")
        try Data("old file\n".utf8).write(to: p)
        let r = RecoveryRecord(documentPath: p.standardizedFileURL.path, displayName: p.lastPathComponent,
                               bookmark: try p.bookmarkData(options: .minimalBookmark),
                               savedAt: Date(timeIntervalSinceNow: -3600), text: "unsaved draft of the old file\n",
                               encoding: .utf8, lineEnding: .lf, fileIdentity: RecoveryRecord.identity(of: p))
        let store = RecoveryStore(directory: folder.appendingPathComponent("recovery"))
        try store.write(r)
        // The app is gone (a crash or a forced quit); before the next launch another file takes the path.
        let before = RecoveryRecord.identity(of: p)
        switch how {
        case .deleteAndRecreate:
            try FileManager.default.removeItem(at: p)
            try Data("a different file\n".utf8).write(to: p)
        case .atomicRename:
            let tmp = folder.appendingPathComponent("tmp.txt")
            try Data("a different file\n".utf8).write(to: tmp)
            XCTAssertEqual(rename(tmp.path, p.path), 0)
        }
        XCTAssertNotEqual(RecoveryRecord.identity(of: p), before, "the file at the path really is another file now")
        return (r, p, store)
    }

    private func assertNoRestoreTarget(_ how: Replace, file: StaticString = #filePath, line: UInt = #line) throws {
        let (r, p, store) = try leftover(replacedBy: how)
        let target = RecoveryOffer.resolve(r)
        XCTAssertNil(target, "no restore target for a draft whose file was replaced (\(how)); got \(String(describing: target?.path))",
                     file: file, line: line)
        // The launch flow still offers the draft (it is not silently dropped): Restore leads to the not-found alert.
        XCTAssertTrue(store.settleAtLaunch(r, at: target), "the draft is still offered", file: file, line: line)
        XCTAssertEqual(try String(contentsOf: p, encoding: .utf8), "a different file\n", "the replaced file's bytes are unchanged",
                       file: file, line: line)
        XCTAssertEqual(store.read(documentPath: r.documentPath)?.text, "unsaved draft of the old file\n", "the draft is kept",
                       file: file, line: line)
    }

    /// astra-650b, delete and recreate.
    func testLaunchLeftoverIsNotRestoredIntoAFileRecreatedAtItsPath() throws {
        try assertNoRestoreTarget(.deleteAndRecreate)
    }

    /// astra-650b, atomic rename over the path.
    func testLaunchLeftoverIsNotRestoredIntoAFileRenamedOverItsPath() throws {
        try assertNoRestoreTarget(.atomicRename)
    }

    /// The bookmark's access to the file ends with the offer: at once when there is nothing to restore into, else
    /// when it is answered or the next draft is looked at.
    func testAnOffersAccessToItsFileEnds() throws {
        let old = (RecoveryOffer.startAccess, RecoveryOffer.stopAccess)
        defer { RecoveryOffer.endAccess(); (RecoveryOffer.startAccess, RecoveryOffer.stopAccess) = old }
        RecoveryOffer.endAccess()
        var started = 0, stopped = 0
        RecoveryOffer.startAccess = { _ in started += 1; return true }
        RecoveryOffer.stopAccess = { _ in stopped += 1 }

        let (replaced, _, _) = try leftover(replacedBy: .atomicRename)
        XCTAssertNil(RecoveryOffer.resolve(replaced))
        XCTAssertEqual(stopped, started, "no target: nothing stays open")

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("access-\(UUID().uuidString).txt")
        try Data("saved".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let r = RecoveryRecord(documentPath: url.path, displayName: "a.txt", bookmark: try url.bookmarkData(), savedAt: Date(), text: "unsaved",
                               encoding: .utf8, lineEnding: .lf, fileIdentity: RecoveryRecord.identity(of: url))
        guard RecoveryOffer.resolve(r) != nil else { return XCTFail("its own file is a target") }
        XCTAssertEqual(started - stopped, 1, "held while it is offered")
        XCTAssertNotNil(RecoveryOffer.resolve(r))
        XCTAssertEqual(started - stopped, 1, "the next look ends the one before")
        RecoveryOffer.endAccess()
        RecoveryOffer.endAccess()
        XCTAssertEqual(started, stopped)
    }

    // BEGIN-PKG-ONLY (the alert builder does not exist at the base)
    /// astra-650b: what the person sees at launch for such a draft: the "different file" wording, Discard / Copy Text.
    func testLaunchLeftoverOfAReplacedFileShowsTheDifferentFileWording() throws {
        for how in [Replace.deleteAndRecreate, .atomicRename] {
            let (r, p, _) = try leftover(replacedBy: how)
            XCTAssertNil(RecoveryOffer.resolve(r))
            let alert = RecoveryOffer.notFoundAlert(for: r) {}
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1024, height: 768))
            let root = UIViewController()
            window.rootViewController = root
            window.makeKeyAndVisible()
            windows.append(window)
            root.present(alert, animated: false)
            let deadline = Date().addingTimeInterval(3)
            while root.presentedViewController !== alert, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            XCTAssertTrue(root.presentedViewController === alert, "\(how): the alert is presented")
            XCTAssertEqual(alert.title, "Unsaved text from a file that was at this path")
            XCTAssertTrue(try XCTUnwrap(alert.message).hasPrefix("A different file (or a rewritten copy of \(p.lastPathComponent)) is at that path now"),
                          "\(how): \(alert.message ?? "nil")")
            XCTAssertEqual(alert.actions.map(\.title), ["Discard", "Later", "Copy Text"])
            window.isHidden = true
        }
    }
    // END-PKG-ONLY
}
