import XCTest
import UIKit
import CedricCore
import CedricAI

/// Settings opens from every way in, with and without Ask Cedric, and the
/// back chevron (Close) takes the editor away whatever it shows over itself
/// (0.5.2 (17), an iPad check). This test bundle has no app or scene,
/// so modal presentations never finish here: the controllers around the
/// editor are stand-ins that report what the app's would (the document
/// browser presenting the editor's navigation controller, a sheet over
/// it). The real round trips are UI tests (OwlinkUITests).
/// A server-style engine for the dismissal tests: every turn takes a moment
/// and ends when cancelled; it counts the requests it was sent.
private actor DismissProbeEngine: OwlChatEngine {
    nonisolated let title = "Dismiss probe"
    nonisolated let scoreKey = "fake"
    nonisolated let contextBudget = 6_000
    nonisolated var usesServer: Bool { true }
    private var turns = 0
    private var cancelled = false

    func turn(_ messages: [OwlChatMessage], tools: [OwlToolSpec], toolbox: OwlToolbox?, maxTokens: Int,
              onText: @escaping @Sendable (String) -> Void) async throws -> OwlTurn {
        turns += 1
        do { try await Task.sleep(for: .milliseconds(60)) } catch { cancelled = true; throw error }
        return .answer("ok")
    }

    func turnCount() -> Int { turns }
    func sawCancel() -> Bool { cancelled }
}

@MainActor
final class SettingsAndCloseTests: XCTestCase {
    /// Stands in for a controller in the presentation chain.
    final class Stand: UIViewController {
        var presented: UIViewController?
        var presenting: UIViewController?
        var dismissing = false
        var forwardTo: UIResponder?
        var dismissCalls = 0
        var presentCalls: [UIViewController] = []
        override func present(_ controller: UIViewController, animated flag: Bool, completion: (() -> Void)? = nil) {
            presentCalls.append(controller)
        }
        override var presentedViewController: UIViewController? { presented }
        override var presentingViewController: UIViewController? { presenting }
        override var isBeingDismissed: Bool { dismissing }
        override var next: UIResponder? { forwardTo ?? super.next }
        override func dismiss(animated flag: Bool, completion: (() -> Void)? = nil) {
            dismissCalls += 1
            completion?()
        }
    }

    final class StandNav: UINavigationController {
        var presented: UIViewController?
        var presenting: UIViewController?
        override var presentedViewController: UIViewController? { presented }
        override var presentingViewController: UIViewController? { presenting }
    }

    private var windows: [UIWindow] = []

    override func tearDown() async throws {
        for window in windows { window.isHidden = true; window.rootViewController = nil }
        windows = []
    }

    private func editor(readMode: Bool = true) -> (StandNav, EditorViewController) {
        let doc = TextDocument(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md"))
        doc.language.choose(.markdown)
        doc.text = "# Owls\n"
        let editor = EditorViewController(document: doc, readModeOnOpen: readMode)
        let nav = StandNav(rootViewController: editor)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = nav
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        windows.append(window)
        return (nav, editor)
    }

    /// A controller whose view is in a window, as a shown sheet's is.
    private func shownSheet() -> Stand {
        let s = Stand()
        let w = UIWindow(frame: CGRect(x: 0, y: 0, width: 10, height: 10))
        w.addSubview(s.view)
        w.isHidden = false
        windows.append(w)
        return s
    }

    // MARK: Where Settings goes

    func testSettingsGoesOnTheNavigationControllerWithNothingUp() {
        let (nav, editor) = editor()
        XCTAssertTrue(editor.sheetPresenter() === nav)
    }

    /// Ask Cedric up: Settings goes on top of it (the conversation stays).
    func testSettingsGoesOverAskCedric() {
        let (nav, editor) = editor()
        let ask = shownSheet()
        nav.presented = ask
        XCTAssertTrue(editor.sheetPresenter() === ask)
    }

    /// Never on a sheet on its way out, nor on one no longer on screen.
    func testSettingsSkipsAGoingOrDetachedSheet() {
        let (nav, editor) = editor()
        let going = shownSheet()
        going.dismissing = true
        nav.presented = going
        XCTAssertTrue(editor.sheetPresenter() === nav)
        nav.presented = Stand() // its view never in a window
        XCTAssertTrue(editor.sheetPresenter() === nav)
    }

    // MARK: Menu-bar commands (⌘, Settings…, ⌘W Close)

    /// The editor in the app's navigation controller.
    private func editorInNav() -> (EditorNavigationController, EditorViewController) {
        let (_, e) = editor()
        e.navigationController?.setViewControllers([], animated: false)
        return (EditorNavigationController(rootViewController: e), e)
    }

    /// From the editor's navigation controller (where a sheet over the
    /// editor hands its commands on), the commands reach the editor.
    func testMenuCommandsReachTheEditorFromItsNavigationController() {
        let (nav, editor) = editorInNav()
        for action in [#selector(EditorViewController.showSettings), #selector(EditorViewController.closeDocument),
                       #selector(EditorViewController.askCedric)] {
            XCTAssertTrue(nav.target(forAction: action, withSender: nil) as AnyObject? === editor, "\(action)")
        }
    }

    /// From a sheet over the editor (the chain goes sheet → its presenter).
    func testMenuCommandsReachTheEditorFromASheet() {
        let (nav, editor) = editorInNav()
        let sheet = Stand()
        sheet.forwardTo = nav
        XCTAssertTrue(sheet.target(forAction: #selector(EditorViewController.showSettings), withSender: nil) as AnyObject? === editor,
                      "⌘, from Ask Cedric's sheet doesn't reach the editor")
    }

    /// With nothing first responder in the editor: the window's scene
    /// delegate and the browser hand the command to the editor shown.
    func testMenuCommandsReachTheEditorFromTheScene() {
        let (nav, editor) = editorInNav()
        let browser = Stand()
        browser.presented = nav
        let scene = SceneDelegate()
        let window = UIWindow(frame: .zero)
        window.rootViewController = browser
        scene.window = window
        windows.append(window)
        XCTAssertTrue(scene.target(forAction: #selector(EditorViewController.showSettings), withSender: nil) as AnyObject? === editor)
        // No editor up: nothing to route to.
        browser.presented = nil
        XCTAssertFalse(scene.target(forAction: #selector(EditorViewController.showSettings), withSender: nil) is EditorViewController)
    }

    /// ⌘, is Owlink's Settings…: in place of the app menu's own item
    /// when there is one (it opened the system Settings app), ahead of the
    /// system's behavior, and in the menu bar once either way.
    func testCommaSettingsIsOwlinksSettings() {
        func settings(_ all: [MenuBar.Insertion]) -> [(UIKeyCommand, MenuBar.Place)] {
            all.flatMap { i in Self.commands(i.menu).filter { $0.action == #selector(EditorViewController.showSettings) }.map { ($0, i.place) } }
        }
        let withAppMenu = settings(MenuBar.insertions(hasFind: true, hasSpelling: true, hasAppSettings: true))
        XCTAssertEqual(withAppMenu.count, 1)
        XCTAssertEqual(withAppMenu.first?.1, .replacing(.preferences))
        XCTAssertEqual(withAppMenu.first?.0.input, ",")
        XCTAssertEqual(withAppMenu.first?.0.modifierFlags, .command)
        XCTAssertEqual(withAppMenu.first?.0.wantsPriorityOverSystemBehavior, true)
        let without = settings(MenuBar.insertions(hasFind: true, hasSpelling: true, hasAppSettings: false))
        XCTAssertEqual(without.count, 1)
        XCTAssertEqual(without.first?.1, .after(.view))
    }

    /// 0.5.2 (18) gate: ⇧⌘P didn't reach the editor on the iPads. The
    /// shortcuts the system, UIKit, `UITextView` or `WKWebView` can take
    /// ahead of Owlink's (Close Window, zoom, bold / italic, history, …)
    /// claim priority over the system's behavior, with or without the app
    /// menu's Settings….
    func testContestableShortcutsAreClaimed() {
        let contestable: [(String, UIKeyModifierFlags, String)] = [
            ("w", .command, "⌘W"), ("p", [.command, .shift], "⇧⌘P"), ("p", [.command, .alternate], "⌥⌘P"),
            ("+", .command, "⌘+"), ("=", .command, "⌘="), ("-", .command, "⌘-"), ("0", .command, "⌘0"),
            ("b", .command, "⌘B"), ("i", .command, "⌘I"), ("]", .command, "⌘]"), ("[", .command, "⌘["),
            ("s", .command, "⌘S"), ("l", .command, "⌘L"), ("k", .command, "⌘K"), ("n", [.command, .alternate], "⌥⌘N"),
            ("/", .command, "⌘/"), (",", .command, "⌘,"),
        ]
        for hasAppSettings in [true, false] {
            let all = MenuBar.insertions(hasFind: true, hasSpelling: true, hasAppSettings: hasAppSettings)
                .flatMap { Self.commands($0.menu) }
            for (input, modifiers, name) in contestable {
                let keys = all.filter { $0.input == input && $0.modifierFlags == modifiers }
                XCTAssertFalse(keys.isEmpty, "\(name) isn't in the menu bar (hasAppSettings: \(hasAppSettings))")
                for k in keys {
                    XCTAssertTrue(k.wantsPriorityOverSystemBehavior,
                                  "\(name) (\(k.title)) doesn't claim priority over the system (hasAppSettings: \(hasAppSettings))")
                }
            }
        }
    }

    /// astra-130: ⇧⌘K was both Delete Line and Ask Cedric…. As on the Mac
    /// it is Delete Line, and Ask Cedric… is ⌥⌘/.
    func testNoTwoMenuCommandsShareAShortcut() {
        let all = MenuBar.insertions(hasFind: true, hasSpelling: true, hasAppSettings: true).flatMap { Self.commands($0.menu) }
        var seen: [String: String] = [:]
        for key in all {
            guard let input = key.input else { continue }
            let shortcut = "\(key.modifierFlags.rawValue) \(input)"
            if let other = seen[shortcut] { XCTFail("\(other) and \(key.title) share \(input)") }
            seen[shortcut] = key.title
        }
        func action(_ input: String, _ modifiers: UIKeyModifierFlags) -> [Selector] {
            all.filter { $0.input == input && $0.modifierFlags == modifiers }.compactMap(\.action)
        }
        XCTAssertEqual(action("k", [.command, .shift]), [#selector(EditorViewController.deleteLine(_:))])
        XCTAssertEqual(action("/", [.command, .alternate]), [#selector(EditorViewController.askCedric)])
    }

    // MARK: -OwlinkOpen / -OwlinkFreshSample (Debug launch fixtures)

    /// Everything under `directory` that isn't a directory (hidden files
    /// and symlinks too, never followed), as sorted paths relative to it.
    private func files(under directory: URL) throws -> [String] {
        let fm = FileManager.default
        return try fm.subpathsOfDirectory(atPath: directory.path).filter { sub in
            let attributes = try fm.attributesOfItem(atPath: directory.appendingPathComponent(sub).path)
            return attributes[.type] as? FileAttributeType != .typeDirectory
        }.sorted()
    }

    /// The bytes of every readable file under `directory`, by relative path.
    private func snapshot(of directory: URL) throws -> [String: Data] {
        var all: [String: Data] = [:]
        for sub in try files(under: directory) {
            if let data = try? Data(contentsOf: directory.appendingPathComponent(sub)) { all[sub] = data }
        }
        return all
    }

    /// `url`'s path below `directory` (both with symlinks resolved), or
    /// nil if it isn't inside it.
    private func relativePath(of url: URL, in directory: URL) -> String? {
        let base = directory.resolvingSymlinksInPath().standardizedFileURL.path
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        guard path.hasPrefix(base + "/") else { return nil }
        return String(path.dropFirst(base.count + 1))
    }

    /// The file itself (a symlink's own number, not its target's).
    private func inode(_ url: URL, file: StaticString = #filePath, line: UInt = #line) throws -> UInt64 {
        let number = try FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber] as? NSNumber
        return try XCTUnwrap(number, "no file number for \(url.path)", file: file, line: line).uint64Value
    }

    /// Sol r9 (must-fix 1): a fresh launch's document is in a place of its
    /// own: inside the documents directory, still named `name` (the title
    /// the editor shows), and never Documents/<name> itself, a name a
    /// user's file can have. Returns its path below `docs`.
    private func isolatedPath(_ opened: URL?, named name: String, in docs: URL,
                              file: StaticString = #filePath, line: UInt = #line) throws -> String {
        let opened = try XCTUnwrap(opened, "the fresh launch has no document to open", file: file, line: line)
        let relative = try XCTUnwrap(relativePath(of: opened, in: docs),
                                     "the fresh sample is outside the documents directory: \(opened.path)", file: file, line: line)
        XCTAssertEqual(opened.lastPathComponent, name, "the fresh sample's display name changed", file: file, line: line)
        XCTAssertNotEqual(relative, name, "the fresh sample was put at Documents/\(name), a name a user's file can have",
                          file: file, line: line)
        return relative
    }

    /// 0.5.2 (18) gate: `-OwlinkFreshSample` left an earlier test's
    /// recovery record for the sample (and `copyItem` kept the bundle's
    /// older date, which the record beat), so "Owlink closed with unsaved
    /// changes in README.md. Restore?" covered the next test and held
    /// ⇧⌘P. The fresh sample, published where nothing was, clears that
    /// path's record (by its path and its resolved path) and is dated now;
    /// other documents' records stay.
    ///
    /// Sol r9: from a vacant destination. An occupied one is never
    /// published over (`testFreshSampleLeavesAnExistingDestinationAlone`).
    func testFreshSampleClearsItsRecoveryRecordOnly() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("FreshSample-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        let bundle = root.appendingPathComponent("Samples", isDirectory: true)
        let docs = root.appendingPathComponent("Documents", isDirectory: true)
        let link = root.appendingPathComponent("Linked", isDirectory: true)
        try fm.createDirectory(at: bundle, withIntermediateDirectories: true)
        try fm.createDirectory(at: docs, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: link, withDestinationURL: docs)
        let old = Date(timeIntervalSince1970: 1_600_000_000)
        let sample = bundle.appendingPathComponent("README.md")
        try Data("# Sample\n".utf8).write(to: sample)
        try fm.setAttributes([.modificationDate: old], ofItemAtPath: sample.path)
        // Nothing at the destination (reached through the link); only an
        // earlier test's recovery records for it are left.
        let url = link.appendingPathComponent("README.md")
        let other = docs.appendingPathComponent("Other.md")
        try Data("other\n".utf8).write(to: other)

        let store = RecoveryStore(directory: root.appendingPathComponent("Recovery", isDirectory: true))
        func record(_ path: String) -> RecoveryRecord {
            RecoveryRecord(documentPath: path, displayName: (path as NSString).lastPathComponent, bookmark: nil,
                           savedAt: old.addingTimeInterval(60), text: "unsaved", encoding: .utf8, lineEnding: .lf)
        }
        let path = url.standardizedFileURL.path
        let resolved = link.resolvingSymlinksInPath().appendingPathComponent("README.md").standardizedFileURL.path
        XCTAssertNotEqual(path, resolved, "the test's link didn't give the document two paths")
        let otherPath = other.standardizedFileURL.path
        for p in [path, resolved, otherPath] { try store.write(record(p)) }
        XCTAssertNotNil(store.read(documentPath: path))

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertTrue(TestLaunch.prepareFreshSample(sample, at: url, recovery: store, now: now),
                      "the sample wasn't published at a vacant destination")

        XCTAssertEqual(try Data(contentsOf: url), Data("# Sample\n".utf8), "the sample wasn't copied fresh")
        let modified = try XCTUnwrap(fm.attributesOfItem(atPath: url.path)[.modificationDate] as? Date)
        XCTAssertEqual(modified.timeIntervalSince1970, now.timeIntervalSince1970, accuracy: 1,
                       "the fresh copy kept the bundle sample's date")
        XCTAssertNil(store.read(documentPath: path), "the fresh sample's recovery record is still there")
        XCTAssertNil(store.read(documentPath: resolved), "the fresh sample's recovery record (resolved path) is still there")
        XCTAssertNil(store.pending(documentPath: path, documentModified: modified))
        XCTAssertEqual(store.read(documentPath: otherPath), record(otherPath), "another document's recovery record was cleared")
        XCTAssertEqual(store.all().map(\.documentPath), [otherPath])
        XCTAssertEqual(try Data(contentsOf: other), Data("other\n".utf8))
        XCTAssertEqual(try files(under: docs), ["Other.md", "README.md"], "a staged copy was left behind")
    }

    /// Sol r9 (must-fix 1 and 3): the fresh sample is published
    /// exclusively. Whatever already has the destination's name (a file
    /// the user imported, a locked file, a symlink, a dangling symlink, a
    /// folder) is not the app's to replace: it is never swapped out,
    /// moved aside or unlinked, its recovery record stays, and nothing
    /// staged is left beside it.
    func testFreshSampleLeavesAnExistingDestinationAlone() throws {
        enum Occupant: CaseIterable { case file, lockedFile, symlink, danglingSymlink, directory }
        let fm = FileManager.default
        for occupant in Occupant.allCases {
            let root = fm.temporaryDirectory.appendingPathComponent("FreshSampleOccupied-\(UUID().uuidString)", isDirectory: true)
            let (docs, bundle, _, store) = try launchFixture(in: root)
            let url = docs.appendingPathComponent("README.md")
            defer {
                try? fm.setAttributes([.immutable: false], ofItemAtPath: url.path)
                try? fm.removeItem(at: root)
            }
            let sample = try XCTUnwrap(bundle.url(forResource: "README", withExtension: "md", subdirectory: "Samples"))
            let user = Data("My notes\r\n".utf8)
            // What a symlink at the destination names: outside Documents.
            let target = root.appendingPathComponent("Imported.md")
            switch occupant {
            case .file, .lockedFile:
                try user.write(to: url)
            case .symlink:
                try user.write(to: target)
                try fm.createSymbolicLink(at: url, withDestinationURL: target)
            case .danglingSymlink:
                try fm.createSymbolicLink(at: url, withDestinationURL: target)
            case .directory:
                try fm.createDirectory(at: url, withIntermediateDirectories: false)
                try user.write(to: url.appendingPathComponent("note.md"))
            }
            let old = Date(timeIntervalSince1970: 1_600_000_000)
            let now = Date(timeIntervalSince1970: 1_800_000_000)
            let paths = Set([url.standardizedFileURL.path, target.standardizedFileURL.path,
                             url.resolvingSymlinksInPath().standardizedFileURL.path])
            var records: [String: RecoveryRecord] = [:]
            for path in paths {
                let record = RecoveryRecord(documentPath: path, displayName: (path as NSString).lastPathComponent, bookmark: nil,
                                            savedAt: old, text: "unsaved", encoding: .utf8, lineEnding: .lf)
                try store.write(record)
                records[path] = record
            }
            if occupant == .lockedFile { try fm.setAttributes([.immutable: true], ofItemAtPath: url.path) }
            let number = try inode(url)
            let before = try files(under: root)

            let published = TestLaunch.prepareFreshSample(sample, at: url, recovery: store, now: now)
            try? fm.setAttributes([.immutable: false], ofItemAtPath: url.path)

            XCTAssertFalse(published, "\(occupant): the sample was published over what was there")
            XCTAssertEqual(try? inode(url), number, "\(occupant): what was at the destination was replaced or moved")
            switch occupant {
            case .file, .lockedFile:
                XCTAssertEqual(try? Data(contentsOf: url), user, "\(occupant): the user's file changed")
            case .symlink:
                XCTAssertEqual(try? fm.destinationOfSymbolicLink(atPath: url.path), target.path, "\(occupant): the link went")
                XCTAssertEqual(try? Data(contentsOf: target), user, "\(occupant): the linked file changed")
            case .danglingSymlink:
                XCTAssertEqual(try? fm.destinationOfSymbolicLink(atPath: url.path), target.path, "\(occupant): the link went")
                XCTAssertFalse(fm.fileExists(atPath: target.path), "\(occupant): something was written through the link")
            case .directory:
                XCTAssertEqual(try? Data(contentsOf: url.appendingPathComponent("note.md")), user,
                               "\(occupant): the folder's file changed")
            }
            for (path, record) in records {
                XCTAssertEqual(store.read(documentPath: path), record, "\(occupant): the recovery record for \(path) was cleared")
            }
            XCTAssertEqual(try files(under: root), before, "\(occupant): something was added, removed or left staged")
        }
    }

    /// Astra / Sol (18): a sample that can't be put in place keeps the
    /// recovery record (the unsaved text is still offered), and says so.
    /// Nothing staged is left behind.
    ///
    /// Sol r9: a document already at the destination is one of the ways
    /// it can't be put in place, locked or not: the document stays as it
    /// was. Only a vacant destination is published to, and only then is
    /// the record cleared.
    func testFreshSampleThatFailsKeepsTheRecoveryRecord() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("FreshSampleFail-\(UUID().uuidString)", isDirectory: true)
        let docs = root.appendingPathComponent("Documents", isDirectory: true)
        try fm.createDirectory(at: docs, withIntermediateDirectories: true)
        let url = docs.appendingPathComponent("README.md")
        defer {
            try? fm.setAttributes([.immutable: false], ofItemAtPath: url.path)
            try? fm.removeItem(at: root)
        }
        let old = Date(timeIntervalSince1970: 1_600_000_000)
        let store = RecoveryStore(directory: root.appendingPathComponent("Recovery", isDirectory: true))
        let path = url.standardizedFileURL.path
        let record = RecoveryRecord(documentPath: path, displayName: "README.md", bookmark: nil,
                                    savedAt: old.addingTimeInterval(60), text: "unsaved",
                                    encoding: .utf8, lineEnding: .lf)
        try store.write(record)
        let queue = DispatchQueue(label: "test.fresh-sample")
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        // No sample to copy, nothing at the destination: fails before
        // anything is staged, and nothing is created.
        let missing = root.appendingPathComponent("Samples/README.md")
        XCTAssertFalse(TestLaunch.prepareFreshSample(missing, at: url, recovery: store, queue: queue, now: now))
        XCTAssertEqual(store.read(documentPath: path), record, "no sample: the recovery record was cleared")
        XCTAssertEqual(try files(under: docs), [], "no sample: something was created")

        // A document an earlier run (or the user) left there.
        let earlier = Data("# Sample\nhoot roundtrip\n".utf8)
        try earlier.write(to: url)
        try fm.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
        let number = try inode(url)

        func checkKept(_ when: String, file: StaticString = #filePath, line: UInt = #line) throws {
            XCTAssertEqual(store.read(documentPath: path), record, "\(when): the recovery record was cleared", file: file, line: line)
            XCTAssertEqual(try inode(url), number, "\(when): the document was replaced", file: file, line: line)
            let modified = try XCTUnwrap(fm.attributesOfItem(atPath: url.path)[.modificationDate] as? Date, file: file, line: line)
            XCTAssertEqual(modified.timeIntervalSince1970, old.timeIntervalSince1970, accuracy: 1,
                           "\(when): the document was redated", file: file, line: line)
            XCTAssertEqual(store.pending(documentPath: path, documentModified: modified), record,
                           "\(when): the unsaved text is no longer offered", file: file, line: line)
            XCTAssertEqual(try Data(contentsOf: url), earlier, "\(when): the document changed", file: file, line: line)
            XCTAssertEqual(try files(under: docs), ["README.md"],
                           "\(when): a staged copy was left behind", file: file, line: line)
        }

        XCTAssertFalse(TestLaunch.prepareFreshSample(missing, at: url, recovery: store, queue: queue, now: now))
        try checkKept("no sample")

        // With a sample: the document is locked, then not. Either way it
        // is somebody's document and is not published over.
        let samples = root.appendingPathComponent("Samples", isDirectory: true)
        try fm.createDirectory(at: samples, withIntermediateDirectories: true)
        let sample = samples.appendingPathComponent("README.md")
        try Data("# Sample\n".utf8).write(to: sample)
        try fm.setAttributes([.immutable: true], ofItemAtPath: url.path)
        XCTAssertFalse(TestLaunch.prepareFreshSample(sample, at: url, recovery: store, queue: queue, now: now))
        try fm.setAttributes([.immutable: false], ofItemAtPath: url.path)
        try checkKept("destination occupied and locked")
        XCTAssertFalse(TestLaunch.prepareFreshSample(sample, at: url, recovery: store, queue: queue, now: now),
                       "the sample was published over an existing document")
        try checkKept("destination occupied")
        XCTAssertTrue(fm.fileExists(atPath: sample.path), "the sample itself went")

        // The destination vacated (by the test, not the app): the same
        // call goes through and only then clears the record.
        try fm.removeItem(at: url)
        XCTAssertTrue(TestLaunch.prepareFreshSample(sample, at: url, recovery: store, queue: queue, now: now))
        XCTAssertEqual(try Data(contentsOf: url), Data("# Sample\n".utf8))
        XCTAssertNil(store.read(documentPath: path))
        XCTAssertEqual(try files(under: docs), ["README.md"], "a staged copy was left behind")
    }

    /// Sol r3 (18): a failed swap that moved the document aside (named in
    /// the error's `NSFileOriginalItemLocationKey`) and left nothing at
    /// its place has it put back; with something already there, nothing
    /// is moved.
    func testFreshSampleRestoresARelocatedOriginal() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("FreshSampleRelocated-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let url = root.appendingPathComponent("README.md")
        let aside = root.appendingPathComponent(".aside-README.md")
        let original = Data("# Original\n".utf8)
        try original.write(to: aside)
        let error = NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError,
                            userInfo: [TestLaunch.originalItemLocationKey: aside])

        TestLaunch.restoreOriginalIfRelocated(error: error, to: url)
        XCTAssertEqual(try Data(contentsOf: url), original, "the relocated original wasn't put back")
        XCTAssertFalse(fm.fileExists(atPath: aside.path), "the relocated copy was left behind")

        // Something already at `url`: left as it is, the other copy too.
        try Data("# Other\n".utf8).write(to: aside)
        TestLaunch.restoreOriginalIfRelocated(error: error, to: url)
        XCTAssertEqual(try Data(contentsOf: url), original, "the document was overwritten")
        XCTAssertTrue(fm.fileExists(atPath: aside.path))

        // No location in the error: nothing happens.
        try fm.removeItem(at: url)
        TestLaunch.restoreOriginalIfRelocated(error: NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError), to: url)
        XCTAssertFalse(fm.fileExists(atPath: url.path))
        XCTAssertTrue(fm.fileExists(atPath: aside.path))
    }

    private func launchFixture(in root: URL) throws -> (URL, Bundle, Data, RecoveryStore) {
        let fm = FileManager.default
        let bundleURL = root.appendingPathComponent("Fixture.bundle", isDirectory: true)
        let samples = bundleURL.appendingPathComponent("Samples", isDirectory: true)
        let docs = root.appendingPathComponent("Documents", isDirectory: true)
        try fm.createDirectory(at: samples, withIntermediateDirectories: true)
        try fm.createDirectory(at: docs, withIntermediateDirectories: true)
        let sampleText = Data("# Sample\n".utf8)
        try sampleText.write(to: samples.appendingPathComponent("README.md"))
        let bundle = try XCTUnwrap(Bundle(url: bundleURL))
        let store = RecoveryStore(directory: root.appendingPathComponent("Recovery", isDirectory: true))
        return (docs, bundle, sampleText, store)
    }

    /// The launch arguments do nothing unless enabled (a Release build).
    /// Enabled (Sol r9, must-fix 1): a fresh launch leaves the user's
    /// Documents/README.md and its recovery record alone and opens a
    /// sample in a place of its own.
    func testLaunchArgumentsAreIgnoredWhenNotEnabled() throws {
        TestLaunch.resetFreshSampleClaim()
        defer { TestLaunch.resetFreshSampleClaim() }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let (docs, bundle, sample, store) = try launchFixture(in: root)
        let url = docs.appendingPathComponent("README.md")
        let args = ["-OwlinkOpen", "README.md", "-OwlinkFreshSample"]
        func launch(enabled: Bool) -> URL? {
            TestLaunch.documentToOpen(arguments: args, documentsDirectory: docs, bundle: bundle,
                                      recovery: store, queue: nil, enabled: enabled)
        }
        XCTAssertFalse(TestLaunch.active(arguments: args, enabled: false))
        XCTAssertNil(launch(enabled: false))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: docs.path), [])

        TestLaunch.resetFreshSampleClaim()
        let user = Data("My notes\r\n".utf8)
        try user.write(to: url)
        let number = try inode(url)
        let path = url.standardizedFileURL.path
        let record = RecoveryRecord(documentPath: path, displayName: "README.md", bookmark: nil,
                                    savedAt: Date(timeIntervalSince1970: 100), text: "unsaved", encoding: .utf8, lineEnding: .lf)
        try store.write(record)
        XCTAssertNil(launch(enabled: false))
        XCTAssertEqual(try Data(contentsOf: url), user)
        XCTAssertEqual(store.read(documentPath: path), record)
        XCTAssertFalse(TestLaunch.freshSampleConsumed)

        XCTAssertTrue(TestLaunch.active(arguments: args, enabled: true))
        let opened = launch(enabled: true)
        let relative = try isolatedPath(opened, named: "README.md", in: docs)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(opened)), sample, "the fresh launch doesn't open the sample")
        XCTAssertEqual(try Data(contentsOf: url), user, "the fresh launch changed the user's Documents/README.md")
        XCTAssertEqual(try inode(url), number, "the fresh launch replaced the user's Documents/README.md")
        XCTAssertEqual(store.read(documentPath: path), record, "the fresh launch cleared the user's file's recovery record")
        XCTAssertEqual(try files(under: docs), ["README.md", relative].sorted(), "something else was written or left staged")
    }

    /// Sol r9 (must-fix 1): a fresh launch never uses Documents/<name>,
    /// taken or vacant (a sync client can put the user's file there at
    /// any moment). Each fresh launch gets a place of its own: a later
    /// process's fresh launch leaves an earlier one's document alone.
    func testFreshLaunchOpensASampleInAPlaceOfItsOwn() throws {
        TestLaunch.resetFreshSampleClaim()
        defer { TestLaunch.resetFreshSampleClaim() }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("FreshSampleIsolated-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        let (docs, bundle, sample, store) = try launchFixture(in: root)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let args = ["Owlink", "-OwlinkOpen", "README.md", "-OwlinkFreshSample"]
        func launch() -> URL? {
            TestLaunch.documentToOpen(arguments: args, documentsDirectory: docs, bundle: bundle,
                                      recovery: store, queue: nil, now: now)
        }

        // Documents/README.md vacant: still not used.
        let first = launch()
        let firstPath = try isolatedPath(first, named: "README.md", in: docs)
        let firstURL = try XCTUnwrap(first)
        XCTAssertEqual(try Data(contentsOf: firstURL), sample)
        let modified = try XCTUnwrap(fm.attributesOfItem(atPath: firstURL.path)[.modificationDate] as? Date)
        XCTAssertEqual(modified.timeIntervalSince1970, now.timeIntervalSince1970, accuracy: 1, "the fresh copy isn't dated now")
        XCTAssertFalse(fm.fileExists(atPath: docs.appendingPathComponent("README.md").path),
                       "the fresh launch took Documents/README.md")
        XCTAssertEqual(try files(under: docs), [firstPath], "something else was written or left staged")

        // Edited there; then another process's fresh launch.
        let edited = Data("# Sample\nedited\r\n".utf8)
        try edited.write(to: firstURL)
        TestLaunch.resetFreshSampleClaim()
        let second = launch()
        let secondPath = try isolatedPath(second, named: "README.md", in: docs)
        XCTAssertNotEqual(secondPath, firstPath, "a second fresh launch reused the first one's place")
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(second)), sample)
        XCTAssertEqual(try Data(contentsOf: firstURL), edited, "a second fresh launch wrote over the first one's document")
        XCTAssertEqual(try files(under: docs), [firstPath, secondPath].sorted(), "something else was written or left staged")
    }

    /// Sol r9 (must-fix 2): a fixture name is one path component. A name
    /// that is empty, `.`, `..` or has a slash in it is refused: no
    /// document is handed back (not even one that exists there: it is
    /// outside the folder, or not the name asked for), and nothing is
    /// written, inside the documents directory or out of it.
    func testLaunchFixtureNamesAreASinglePathComponent() throws {
        let fm = FileManager.default
        let names = ["", ".", "..", "../Outside.md", "../New.md", "Sub/README.md", "Sub/New.md", "/README.md",
                     "Sub/../README.md", "../Documents/README.md", "README.md/"]
        for fresh in [false, true] {
            for name in names {
                TestLaunch.resetFreshSampleClaim()
                defer { TestLaunch.resetFreshSampleClaim() }
                let root = fm.temporaryDirectory.appendingPathComponent("FixtureName-\(UUID().uuidString)", isDirectory: true)
                defer { try? fm.removeItem(at: root) }
                let (docs, bundle, sample, store) = try launchFixture(in: root)
                // The user's files, where such names would land; and
                // samples wherever such a name could find one.
                let sub = docs.appendingPathComponent("Sub", isDirectory: true)
                try fm.createDirectory(at: sub, withIntermediateDirectories: false)
                let user = Data("My notes\r\n".utf8)
                for file in [docs.appendingPathComponent("README.md"), sub.appendingPathComponent("README.md"),
                             root.appendingPathComponent("Outside.md")] {
                    try user.write(to: file)
                }
                let samples = bundle.bundleURL.appendingPathComponent("Samples", isDirectory: true)
                try fm.createDirectory(at: samples.appendingPathComponent("Sub", isDirectory: true), withIntermediateDirectories: false)
                for file in [samples.appendingPathComponent("Sub/README.md"), samples.appendingPathComponent("Sub/New.md"),
                             bundle.bundleURL.appendingPathComponent("Outside.md"), bundle.bundleURL.appendingPathComponent("New.md")] {
                    try sample.write(to: file)
                }
                let record = RecoveryRecord(documentPath: docs.appendingPathComponent("README.md").standardizedFileURL.path,
                                            displayName: "README.md", bookmark: nil, savedAt: Date(timeIntervalSince1970: 100),
                                            text: "unsaved", encoding: .utf8, lineEnding: .lf)
                try store.write(record)
                let before = try snapshot(of: root)
                let args = ["Owlink", "-OwlinkOpen", name] + (fresh ? ["-OwlinkFreshSample"] : [])
                let opened = TestLaunch.documentToOpen(arguments: args, documentsDirectory: docs, bundle: bundle,
                                                       recovery: store, queue: nil)
                let what = "name \"\(name)\", fresh: \(fresh)"
                XCTAssertNil(opened, "\(what): a document was handed back")
                let after = try snapshot(of: root)
                XCTAssertEqual(after.keys.sorted(), before.keys.sorted(), "\(what): a file was written, removed or left staged")
                XCTAssertEqual(after, before, "\(what): a file's bytes changed")
                XCTAssertEqual(store.read(documentPath: record.documentPath), record, "\(what): a recovery record was cleared")
            }
        }
    }

    #if DEBUG
    /// The destination's state when the sample is staged, and what turns
    /// up there mid-staging. Sol r9: in none of them is anything at the
    /// destination published over. `.unchanged` (the same file there
    /// before and after staging) used to be replaced; it is the user's.
    func testFreshSampleNeverOverwritesADestinationThatChangedDuringStaging() throws {
        enum Destination: CaseIterable { case absent, replaced, unchanged }
        let fm = FileManager.default
        for scenario in Destination.allCases {
            let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? fm.removeItem(at: root) }
            let (docs, bundle, _, store) = try launchFixture(in: root)
            let sample = try XCTUnwrap(bundle.url(forResource: "README", withExtension: "md", subdirectory: "Samples"))
            let url = docs.appendingPathComponent("README.md")
            let moved = docs.appendingPathComponent("old.md")
            let original = Data("old fixture".utf8)
            let incoming = Data("user file\r\n".utf8)
            let old = Date(timeIntervalSince1970: 1_600_000_000)
            if scenario != .absent {
                try original.write(to: url)
                try fm.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
            }
            let number: UInt64? = try scenario == .absent ? nil : inode(url)
            let path = url.standardizedFileURL.path
            let now = Date(timeIntervalSince1970: 1_800_000_000)
            let record = RecoveryRecord(documentPath: path, displayName: "README.md", bookmark: nil,
                                        savedAt: now, text: "unsaved", encoding: .utf8, lineEnding: .lf)
            try store.write(record)
            // Whether staging got as far as the seam. With a file already
            // at the destination the publish may refuse before staging.
            var staged = false
            if scenario != .unchanged {
                TestLaunch.afterStaged = {
                    staged = true
                    do {
                        if scenario == .replaced { try fm.moveItem(at: url, to: moved) }
                        try incoming.write(to: url, options: .withoutOverwriting)
                    } catch { XCTFail("Failed to change the destination during staging: \(error)") }
                }
            }
            defer { TestLaunch.afterStaged = nil }
            let published = TestLaunch.prepareFreshSample(sample, at: url, recovery: store, now: now)
            XCTAssertFalse(published, "\(scenario)")
            XCTAssertEqual(store.read(documentPath: path), record, "\(scenario): the recovery record was cleared")
            switch scenario {
            case .absent:
                XCTAssertTrue(staged, "the sample was never staged for a vacant destination: nothing arrived mid-staging")
                XCTAssertEqual(try Data(contentsOf: url), incoming, "\(scenario)")
            case .replaced:
                if staged {
                    XCTAssertEqual(try Data(contentsOf: url), incoming, "\(scenario)")
                    XCTAssertEqual(try Data(contentsOf: moved), original, "\(scenario)")
                    XCTAssertEqual(try inode(moved), number, "\(scenario)")
                } else {
                    XCTAssertEqual(try Data(contentsOf: url), original, "\(scenario)")
                    XCTAssertEqual(try inode(url), number, "\(scenario)")
                }
            case .unchanged:
                XCTAssertEqual(try Data(contentsOf: url), original, "the sample was published over an existing file")
                XCTAssertEqual(try inode(url), number, "the existing file was replaced")
                let date = try XCTUnwrap(fm.attributesOfItem(atPath: url.path)[.modificationDate] as? Date)
                XCTAssertEqual(date.timeIntervalSince1970, old.timeIntervalSince1970, accuracy: 1, "the existing file was redated")
            }
            XCTAssertEqual(try files(under: docs),
                           scenario == .replaced && staged ? ["README.md", "old.md"] : ["README.md"],
                           "\(scenario): a staged copy was left behind")
        }
    }

    /// Sol r9 (must-fix 2): the folder the launch was given is the only
    /// one written into. If, once it is settled and before the sample is
    /// staged, the folder is moved away and another put at its path (a
    /// Files move, a sync client), or the symlink that led to it is
    /// pointed somewhere else, nothing is created or published in the
    /// folder now at that path, and the user's files in the original are
    /// as they were. Fresh or not (the plain copy has the same hazard).
    func testLaunchFixtureIsNeverWrittenIntoAFolderThatTookTheAuthorizedOnesPlace() throws {
        enum Change: CaseIterable { case parentMoved, symlinkRetargeted }
        let fm = FileManager.default
        for fresh in [false, true] {
            for change in Change.allCases {
                TestLaunch.resetFreshSampleClaim()
                defer { TestLaunch.resetFreshSampleClaim() }
                let root = fm.temporaryDirectory.appendingPathComponent("FixtureParent-\(UUID().uuidString)", isDirectory: true)
                defer { try? fm.removeItem(at: root) }
                let (docs, bundle, _, store) = try launchFixture(in: root)
                let user = Data("My notes\r\n".utf8)
                try user.write(to: docs.appendingPathComponent("Notes.md"))
                let theirs = Data("not this app's\r\n".utf8)
                let movedDocs = root.appendingPathComponent("Moved", isDirectory: true)
                let elsewhere = root.appendingPathComponent("Elsewhere", isDirectory: true)
                let link = root.appendingPathComponent("Linked", isDirectory: true)
                // What the launch is given, the folder behind it at that
                // moment, and the folder that takes its place.
                let authorized: URL
                let original: URL
                let replacement: URL
                switch change {
                case .parentMoved:
                    authorized = docs
                    original = movedDocs
                    replacement = docs
                case .symlinkRetargeted:
                    try fm.createDirectory(at: elsewhere, withIntermediateDirectories: false)
                    try theirs.write(to: elsewhere.appendingPathComponent("Keep.md"))
                    try fm.createSymbolicLink(at: link, withDestinationURL: docs)
                    authorized = link
                    original = docs
                    replacement = elsewhere
                }
                var calls = 0
                TestLaunch.beforeStaging = {
                    calls += 1
                    guard calls == 1 else { return }
                    do {
                        switch change {
                        case .parentMoved:
                            try fm.moveItem(at: docs, to: movedDocs)
                            try fm.createDirectory(at: docs, withIntermediateDirectories: false)
                            try theirs.write(to: docs.appendingPathComponent("Keep.md"))
                        case .symlinkRetargeted:
                            try fm.removeItem(at: link)
                            try fm.createSymbolicLink(at: link, withDestinationURL: elsewhere)
                        }
                    } catch { XCTFail("Failed to change the folder before staging: \(error)") }
                }
                defer { TestLaunch.beforeStaging = nil }
                let args = ["Owlink", "-OwlinkOpen", "README.md"] + (fresh ? ["-OwlinkFreshSample"] : [])
                let opened = TestLaunch.documentToOpen(arguments: args, documentsDirectory: authorized, bundle: bundle,
                                                       recovery: store, queue: nil)
                TestLaunch.beforeStaging = nil
                let what = "\(change), fresh: \(fresh)"
                XCTAssertEqual(calls, 1, "\(what): the seam before staging didn't run once: the folder never changed under the launch")
                XCTAssertEqual(try files(under: replacement), ["Keep.md"],
                               "\(what): a file was created or published in the folder that took the authorized one's place")
                XCTAssertEqual(try Data(contentsOf: replacement.appendingPathComponent("Keep.md")), theirs, "\(what)")
                XCTAssertEqual(try Data(contentsOf: original.appendingPathComponent("Notes.md")), user,
                               "\(what): the user's file in the authorized folder changed")
                XCTAssertFalse(try files(under: original).contains { $0.contains(".fresh-") },
                               "\(what): a staged copy was left in the authorized folder")
                if let opened, fm.fileExists(atPath: opened.path) {
                    XCTAssertNil(relativePath(of: opened, in: replacement),
                                 "\(what): the launch opens a document in the folder that took the authorized one's place")
                }
            }
        }
    }
    #endif

    /// Astra / Sol (18): `-OwlinkFreshSample` is acted on once per process,
    /// so a second window (⌥⌘N) doesn't wipe the document under the first.
    /// The real launch path, twice: the first opens a fresh sample; after
    /// an edit (and its unsaved text recorded), the second opens the same,
    /// edited document and leaves the record offered.
    ///
    /// Sol r9: a README.md already in Documents (an earlier run's, or the
    /// user's own) and its recovery record are left exactly as they were
    /// by both launches; the fresh sample is in a place of its own.
    func testFreshSampleIsClaimedOncePerProcess() throws {
        TestLaunch.resetFreshSampleClaim()
        defer { TestLaunch.resetFreshSampleClaim() }
        XCTAssertFalse(TestLaunch.claimFreshSample(requested: false))
        XCTAssertFalse(TestLaunch.freshSampleConsumed, "a launch without the flag used up the claim")

        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("FreshSampleOnce-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        let (docs, bundle, sampleText, store) = try launchFixture(in: root)
        let url = docs.appendingPathComponent("README.md")
        let old = Date(timeIntervalSince1970: 1_600_000_000)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func record(_ path: String, _ savedAt: Date) -> RecoveryRecord {
            RecoveryRecord(documentPath: path, displayName: "README.md", bookmark: nil,
                           savedAt: savedAt, text: "unsaved", encoding: .utf8, lineEnding: .lf)
        }
        // Already in Documents, with unsaved text recorded for it.
        let leftover = Data("# Sample\nhoot roundtrip\n".utf8)
        try leftover.write(to: url)
        try fm.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
        let number = try inode(url)
        let leftoverPath = url.standardizedFileURL.path
        let leftoverRecord = record(leftoverPath, old.addingTimeInterval(60))
        try store.write(leftoverRecord)
        func checkLeftover(_ when: String, file: StaticString = #filePath, line: UInt = #line) throws {
            XCTAssertEqual(try Data(contentsOf: url), leftover, "\(when) changed Documents/README.md", file: file, line: line)
            XCTAssertEqual(try inode(url), number, "\(when) replaced Documents/README.md", file: file, line: line)
            let modified = try XCTUnwrap(fm.attributesOfItem(atPath: url.path)[.modificationDate] as? Date, file: file, line: line)
            XCTAssertEqual(modified.timeIntervalSince1970, old.timeIntervalSince1970, accuracy: 1,
                           "\(when) redated Documents/README.md", file: file, line: line)
            XCTAssertEqual(store.pending(documentPath: leftoverPath, documentModified: modified), leftoverRecord,
                           "\(when) cleared the recovery record of Documents/README.md", file: file, line: line)
        }
        let args = ["Owlink", "-OwlinkOpen", "README.md", "-OwlinkFreshSample"]
        func launch() -> URL? {
            TestLaunch.documentToOpen(arguments: args, documentsDirectory: docs, bundle: bundle,
                                      recovery: store, queue: nil, now: now)
        }

        // Launch 1 (the first window).
        let first = launch()
        XCTAssertTrue(TestLaunch.freshSampleConsumed)
        let relative = try isolatedPath(first, named: "README.md", in: docs)
        let opened = try XCTUnwrap(first)
        XCTAssertEqual(try Data(contentsOf: opened), sampleText, "launch 1 didn't put the sample in fresh")
        try checkLeftover("launch 1")
        XCTAssertEqual(try files(under: docs), ["README.md", relative].sorted(), "launch 1 wrote something else or left a staged copy")

        // An edit in the first window, saved, then more typed and recorded.
        let edited = Data("# Sample\nedited in window 1\n".utf8)
        try edited.write(to: opened)
        let editedAt = now.addingTimeInterval(30)
        try fm.setAttributes([.modificationDate: editedAt], ofItemAtPath: opened.path)
        let path = opened.standardizedFileURL.path
        let unsaved = record(path, editedAt.addingTimeInterval(30))
        try store.write(unsaved)

        // Launch 2 (⌥⌘N), same arguments, same process: the same document.
        XCTAssertEqual(launch()?.standardizedFileURL, opened.standardizedFileURL,
                       "a second window doesn't open the first window's document")
        XCTAssertEqual(try Data(contentsOf: opened), edited, "a second window put the sample over the edited document")
        let modified = try XCTUnwrap(fm.attributesOfItem(atPath: opened.path)[.modificationDate] as? Date)
        XCTAssertEqual(modified.timeIntervalSince1970, editedAt.timeIntervalSince1970, accuracy: 1,
                       "a second window redated the document")
        XCTAssertEqual(store.pending(documentPath: path, documentModified: modified), unsaved,
                       "a second window cleared the first's recovery record")
        try checkLeftover("launch 2")
        XCTAssertEqual(try files(under: docs), ["README.md", relative].sorted(), "launch 2 wrote something else or left a staged copy")
        XCTAssertFalse(TestLaunch.claimFreshSample(requested: true), "the claim came back")
    }

    /// ⌘B, ⌘] and ⌘/ are refused by the editor while the Find field or
    /// Ask Cedric's field has the keyboard (the gate, both ways), and
    /// each does edit once the text has it back (the positive control).
    /// That the keys themselves are delivered is the UI test's to show
    /// (`testDocumentEditShortcutsLeaveTextUnchangedWhileFindHasFocus`):
    /// this scene-less bundle can't deliver an action through
    /// `UIApplication.sendAction` (Sol r9, should-fix 4).
    func testDocumentEditShortcutsLeaveTheTextAloneWhileTheFindOrAskFieldHasTheKeyboard() throws {
        let (nav, editor) = editor(readMode: false)
        let window = try XCTUnwrap(editor.view.window)
        let ask = askSheet()
        let actions = [#selector(EditorViewController.markdownBoldMenu(_:)),
                       #selector(EditorViewController.indentLines(_:)),
                       #selector(EditorViewController.commentSelection(_:))]
        for inAsk in [false, true] {
            window.makeKey()
            XCTAssertTrue(editor.textView.becomeFirstResponder())
            editor.textView.selectedRange = NSRange(location: 2, length: 4)
            nav.presented = inAsk ? ask : nil
            let container: UIView = try XCTUnwrap(inAsk ? ask.view : editor.view)
            let field = UITextField(frame: CGRect(x: 0, y: 0, width: 100, height: 30))
            container.addSubview(field)
            container.window?.makeKey()
            XCTAssertTrue(field.becomeFirstResponder())
            for action in actions {
                XCTAssertTrue(field.isFirstResponder)
                XCTAssertFalse(editor.canPerformAction(action, withSender: field), "\(action), Ask focused: \(inAsk)")
            }
            XCTAssertTrue(field.resignFirstResponder())
            field.removeFromSuperview()
            nav.presented = nil
            window.makeKey()
            XCTAssertTrue(editor.textView.becomeFirstResponder())
            for action in actions {
                editor.textView.selectedRange = NSRange(location: 2, length: 4)
                let before = try XCTUnwrap(editor.textView.text)
                let bytes = try editor.document.serialized(before)
                // The positive control invokes the action the way the
                // responder chain would once the gate allows it, proving
                // the action edits when it's allowed.
                XCTAssertTrue(editor.textView.isFirstResponder)
                XCTAssertTrue(editor.canPerformAction(action, withSender: editor.textView))
                XCTAssertTrue(editor.responds(to: action))
                editor.perform(action, with: editor.textView)
                XCTAssertNotEqual(editor.textView.text, before, "\(action)")
                XCTAssertNotEqual(try editor.document.serialized(editor.textView.text), bytes)
            }
        }
    }

    /// Astra / Sol (18): ⌘B, ⌘] and ⌘/ claim priority over the system's
    /// keys, so with the Find field (a field in the editor's window) or
    /// Ask Cedric's field (in its sheet's window) taking the typing they'd
    /// change the document behind it. They're off while it has the
    /// keyboard and back once it lets go; ⌘, ⌘W ⌘S and ⇧⌘P stay on.
    func testDocumentEditsStayOffWhileAnotherFieldHasTheKeyboard() throws {
        let (nav, editor) = editor(readMode: false)
        let edits = [#selector(EditorViewController.markdownBoldMenu(_:)), #selector(EditorViewController.indentLines(_:)),
                     #selector(EditorViewController.commentSelection(_:))]
        let kept = [#selector(EditorViewController.showSettings), #selector(EditorViewController.closeDocument),
                    #selector(EditorViewController.saveDocument), #selector(EditorViewController.togglePreview)]
        func check(_ editsOn: Bool, _ when: String, file: StaticString = #filePath, line: UInt = #line) {
            for action in edits {
                XCTAssertEqual(editor.canPerformAction(action, withSender: nil), editsOn, "\(action) \(when)", file: file, line: line)
            }
            for action in kept {
                XCTAssertTrue(editor.canPerformAction(action, withSender: nil), "\(action) \(when)", file: file, line: line)
            }
        }
        check(true, "with nothing else focused")
        XCTAssertTrue(editor.textView.becomeFirstResponder())
        XCTAssertFalse(editor.otherTextInputHasFocus, "the editor's own text view counted as another field")
        check(true, "with the text focused")

        // The Find field: in the editor's window.
        let window = try XCTUnwrap(editor.view.window)
        let find = UITextField(frame: CGRect(x: 0, y: 0, width: 100, height: 30))
        window.addSubview(find)
        XCTAssertTrue(find.becomeFirstResponder())
        check(false, "with the Find field focused")
        XCTAssertTrue(find.resignFirstResponder())
        check(true, "after the Find field let go")
        find.removeFromSuperview()

        // Ask Cedric's field: in its sheet's own window here.
        let ask = askSheet()
        nav.presented = ask
        let field = UITextField(frame: CGRect(x: 0, y: 0, width: 10, height: 10))
        ask.view.addSubview(field)
        let askWindow = try XCTUnwrap(ask.view.window, "Ask Cedric's sheet isn't in a window")
        askWindow.makeKey()
        askWindow.layoutIfNeeded()
        XCTAssertTrue(field.becomeFirstResponder())
        check(false, "with Ask Cedric's field focused")
        XCTAssertTrue(editor.canPerformAction(#selector(EditorViewController.askCedric), withSender: nil))
        XCTAssertTrue(field.resignFirstResponder())
        check(true, "after Ask Cedric's field let go")
        nav.presented = nil
        field.removeFromSuperview()

        // A text view that isn't the editor's (a sheet's notes, say).
        window.makeKey()
        let other = UITextView(frame: CGRect(x: 0, y: 0, width: 100, height: 60))
        window.addSubview(other)
        XCTAssertTrue(other.becomeFirstResponder())
        XCTAssertTrue(editor.otherTextInputHasFocus, "another text view didn't count")
        check(false, "with another text view focused")
        XCTAssertTrue(other.resignFirstResponder())
        check(true, "after the other text view let go")
        other.removeFromSuperview()

        // Clear Bookmarks: on with a bookmark, off while another field
        // has the keyboard, back after.
        let clear = #selector(EditorViewController.clearBookmarksMenu(_:))
        XCTAssertTrue(editor.textView.becomeFirstResponder())
        editor.toggleBookmarkMenu(nil)
        XCTAssertFalse(editor.bookmarks.isEmpty, "the bookmark wasn't added")
        XCTAssertTrue(editor.canPerformAction(clear, withSender: nil), "Clear Bookmarks off with a bookmark")
        for input in [UITextField(frame: CGRect(x: 0, y: 0, width: 100, height: 30)),
                      UITextView(frame: CGRect(x: 0, y: 0, width: 100, height: 60))] as [UIView] {
            window.addSubview(input)
            XCTAssertTrue(input.becomeFirstResponder())
            XCTAssertFalse(editor.canPerformAction(clear, withSender: nil), "Clear Bookmarks on with \(type(of: input)) focused")
            XCTAssertTrue(input.resignFirstResponder())
            XCTAssertTrue(editor.canPerformAction(clear, withSender: nil), "Clear Bookmarks off after \(type(of: input)) let go")
            input.removeFromSuperview()
        }

        // The preview (a web view) doesn't count: edits, preview, Go to
        // Line and zoom all stay on with it shown beside the text and
        // focused. (Alone, it hides the text, and edits are off:
        // HiddenTextCommandTests.)
        let preserved = [#selector(EditorViewController.togglePreview), #selector(EditorViewController.toggleFocusPreview),
                         #selector(EditorViewController.goToLine), #selector(EditorViewController.biggerFont),
                         #selector(EditorViewController.smallerFont), #selector(EditorViewController.actualSizeFont)]
        func checkPreserved(_ when: String, file: StaticString = #filePath, line: UInt = #line) {
            for action in preserved {
                XCTAssertTrue(editor.canPerformAction(action, withSender: nil), "\(action) \(when)", file: file, line: line)
            }
        }
        checkPreserved("with the text focused")
        window.traitOverrides.horizontalSizeClass = .regular
        window.updateTraitsIfNeeded()
        editor.togglePreview()
        window.layoutIfNeeded()
        XCTAssertTrue(editor.sideBySide, "the text isn't beside the preview")
        let web = try XCTUnwrap(editor.preview?.web, "the preview has no web view")
        XCTAssertNotNil(web.window, "the preview's web view isn't in the window")
        // The web view hands first responder to a subview (its content
        // view), and may only take it once laid out and given a turn.
        func hasFirstResponder(in view: UIView) -> Bool {
            view.isFirstResponder || view.subviews.contains { hasFirstResponder(in: $0) }
        }
        window.makeKey()
        web.layoutIfNeeded()
        _ = web.becomeFirstResponder()
        if !hasFirstResponder(in: web) {
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            _ = web.becomeFirstResponder()
        }
        XCTAssertTrue(hasFirstResponder(in: web), "the preview's web view didn't take first responder")
        XCTAssertFalse(editor.otherTextInputHasFocus, "the preview counted as another field")
        check(true, "with the preview shown")
        checkPreserved("with the preview shown")
        XCTAssertTrue(editor.canPerformAction(clear, withSender: nil), "Clear Bookmarks off with the preview shown")

        // …and with another field focused while the preview is up, edits
        // go off but the preview, Go to Line and zoom stay.
        let findOverPreview = UITextField(frame: CGRect(x: 0, y: 0, width: 100, height: 30))
        window.addSubview(findOverPreview)
        XCTAssertTrue(findOverPreview.becomeFirstResponder())
        check(false, "with the Find field focused over the preview")
        checkPreserved("with the Find field focused over the preview")
        XCTAssertTrue(findOverPreview.resignFirstResponder())
        findOverPreview.removeFromSuperview()
        check(true, "after the Find field let go over the preview")
        editor.togglePreview()
    }

    /// Records what `MenuBar.apply` does to the system's menus.
    @MainActor final class RecordingBuilder: MenuBar.Editing {
        var present: Set<UIMenu.Identifier>
        var replaced: [(UIMenu.Identifier, UIMenu)] = []
        var inserted: [UIMenu] = []
        init(present: Set<UIMenu.Identifier>) { self.present = present }
        func menu(for identifier: UIMenu.Identifier) -> UIMenu? {
            present.contains(identifier) ? UIMenu(title: identifier.rawValue, identifier: identifier, children: []) : nil
        }
        func remove(menu identifier: UIMenu.Identifier) { present.remove(identifier) }
        func insertChild(_ menu: UIMenu, atStartOfMenu identifier: UIMenu.Identifier) { inserted.append(menu) }
        func insertChild(_ menu: UIMenu, atEndOfMenu identifier: UIMenu.Identifier) { inserted.append(menu) }
        func insertSibling(_ menu: UIMenu, afterMenu identifier: UIMenu.Identifier) { inserted.append(menu) }
        func replace(menu identifier: UIMenu.Identifier, with menu: UIMenu) { replaced.append((identifier, menu)) }
        var settingsInserted: [UIKeyCommand] {
            inserted.flatMap { SettingsAndCloseTests.commands($0) }.filter { $0.action == #selector(EditorViewController.showSettings) }
        }
    }

    /// Runs `MenuBar.apply` as at launch, counting the rebuilds it asks for.
    private func applyMenuBar(_ builder: RecordingBuilder, rebuilds: inout Int) {
        var count = 0
        let saved = MenuBar.requestRebuild
        MenuBar.requestRebuild = { _ in count += 1 }
        MenuBar.apply(to: builder)
        MenuBar.requestRebuild = saved
        rebuilds += count
    }

    /// The pending retry's timer fires (UIKit's rebuild recorded, not
    /// done). Returns whether it asked UIKit for a rebuild.
    @discardableResult private func fireRetry() -> Bool {
        var asked = false
        let saved = MenuBar.rebuildMenus
        MenuBar.rebuildMenus = { asked = true }
        MenuBar.firePendingRetryForTesting()
        MenuBar.rebuildMenus = saved
        return asked
    }

    /// 0.5.2 (18): with the app menu's Settings… there, the whole
    /// `.preferences` menu is replaced by Owlink's (not only its children,
    /// which could leave the system's ⌘, to open the system Settings app),
    /// its ⌘, ahead of the system's, and Settings… is not also in the
    /// Cedric menu. No rebuild is needed.
    func testAppMenuSettingsIsReplacedWhole() {
        MenuBar.resetRebuildForTesting()
        defer { MenuBar.resetRebuildForTesting() }
        let builder = RecordingBuilder(present: [.preferences, .find, .spelling, .format])
        var rebuilds = 0
        applyMenuBar(builder, rebuilds: &rebuilds)
        let prefs = builder.replaced.filter { $0.0 == .preferences }
        XCTAssertEqual(prefs.count, 1, "the app menu's Settings… wasn't replaced")
        XCTAssertNotEqual(prefs.first?.1.identifier, .preferences)
        XCTAssertEqual(prefs.first?.1.identifier, MenuBar.settingsMenuIdentifier)
        let keys = prefs.first.map { Self.commands($0.1) } ?? []
        XCTAssertEqual(keys.count, 1)
        XCTAssertEqual(keys.first?.action, #selector(EditorViewController.showSettings))
        XCTAssertEqual(keys.first?.input, ",")
        XCTAssertEqual(keys.first?.modifierFlags, .command)
        XCTAssertEqual(keys.first?.wantsPriorityOverSystemBehavior, true)
        XCTAssertTrue(builder.settingsInserted.isEmpty, "Settings… is in the menu bar twice")
        XCTAssertEqual(rebuilds, 0)
    }

    /// No Settings… in the app menu when the menu is built (the system
    /// adds it later, or never): Settings… goes in the Cedric menu, once,
    /// and the menu is built again, so a `.preferences` the system adds
    /// afterwards is replaced and cannot keep ⌘,. Here the first rebuild
    /// finds it, so that one rebuild is all (more while it is still
    /// missing: testAbsentAppMenuSettingsOnRetryKeepsRebuildingUntilReplaced).
    func testWithoutAppMenuSettingsTheMenuIsBuiltAgainOnce() {
        MenuBar.resetRebuildForTesting()
        defer { MenuBar.resetRebuildForTesting() }
        var rebuilds = 0
        let first = RecordingBuilder(present: [.find, .spelling, .format])
        applyMenuBar(first, rebuilds: &rebuilds)
        XCTAssertTrue(first.replaced.isEmpty)
        XCTAssertEqual(first.settingsInserted.count, 1)
        XCTAssertEqual(first.settingsInserted.first?.input, ",")
        XCTAssertEqual(first.settingsInserted.first?.wantsPriorityOverSystemBehavior, true)
        XCTAssertEqual(rebuilds, 1, "no rebuild asked for without the app menu's Settings…")
        // The rebuild: the system's item is there now, and is replaced.
        let again = RecordingBuilder(present: [.preferences, .find, .spelling, .format])
        applyMenuBar(again, rebuilds: &rebuilds)
        XCTAssertEqual(again.replaced.filter { $0.0 == .preferences }.count, 1)
        XCTAssertTrue(again.settingsInserted.isEmpty)
        // Still none (a system without that item): no endless rebuilds.
        // (The first build's retry is still pending, so this build asks
        // for no other; that retry, when it fires, rebuilds, since this
        // build has no Settings…: testPresentThenAbsentAppMenuSettingsRetriesAgain.)
        applyMenuBar(RecordingBuilder(present: [.find, .spelling]), rebuilds: &rebuilds)
        XCTAssertEqual(rebuilds, 1)
    }

    /// Sol's ordering (0.5.2 (18) review): the first build has no
    /// `.preferences`, nor does the rebuild it asks for. That second build
    /// doesn't give up: it asks for another, and the build that does find
    /// `.preferences` replaces it whole, after which no more are asked for.
    func testAbsentAppMenuSettingsOnRetryKeepsRebuildingUntilReplaced() {
        MenuBar.resetRebuildForTesting()
        defer { MenuBar.resetRebuildForTesting() }
        var rebuilds = 0
        let first = RecordingBuilder(present: [.find, .spelling, .format])
        applyMenuBar(first, rebuilds: &rebuilds)
        XCTAssertTrue(first.replaced.isEmpty)
        XCTAssertEqual(first.settingsInserted.count, 1)
        XCTAssertEqual(rebuilds, 1, "no rebuild asked for without the app menu's Settings…")
        // The retry fires and asks UIKit for the rebuild.
        XCTAssertTrue(fireRetry(), "the pending retry didn't ask for a rebuild")
        // The rebuild: still no Settings… in the app menu.
        let second = RecordingBuilder(present: [.find, .spelling, .format])
        applyMenuBar(second, rebuilds: &rebuilds)
        XCTAssertTrue(second.replaced.isEmpty)
        XCTAssertEqual(second.settingsInserted.count, 1)
        XCTAssertEqual(rebuilds, 2, "gave up after one rebuild that still had no app menu Settings…")
        XCTAssertFalse(MenuBar.appSettingsReplaced)
        // A later build has it: replaced whole, Settings… not also in the Cedric menu.
        let third = RecordingBuilder(present: [.preferences, .find, .spelling, .format])
        applyMenuBar(third, rebuilds: &rebuilds)
        let prefs = third.replaced.filter { $0.0 == .preferences }
        XCTAssertEqual(prefs.count, 1, "the app menu's Settings… wasn't replaced when it came")
        XCTAssertEqual(prefs.first?.1.identifier, MenuBar.settingsMenuIdentifier)
        let keys = prefs.first.map { Self.commands($0.1) } ?? []
        XCTAssertEqual(keys.first?.action, #selector(EditorViewController.showSettings))
        XCTAssertEqual(keys.first?.input, ",")
        XCTAssertEqual(keys.first?.wantsPriorityOverSystemBehavior, true)
        XCTAssertTrue(third.settingsInserted.isEmpty, "Settings… is in the menu bar twice")
        XCTAssertTrue(MenuBar.appSettingsReplaced)
        XCTAssertEqual(rebuilds, 2, "a rebuild was asked for after Settings… was replaced")
        // The retry `second` scheduled is still pending; it fires after
        // the replacement, does nothing, and is gone.
        XCTAssertTrue(MenuBar.retryPendingForTesting)
        XCTAssertFalse(fireRetry(), "the stale retry asked for a rebuild after Settings… was replaced")
        XCTAssertFalse(MenuBar.retryPendingForTesting)
        // Replaced: later builds (with `.preferences` present) and a scene
        // becoming active ask for none.
        let fourth = RecordingBuilder(present: [.preferences, .find, .spelling])
        applyMenuBar(fourth, rebuilds: &rebuilds)
        XCTAssertEqual(fourth.replaced.filter { $0.0 == .preferences }.count, 1)
        XCTAssertTrue(MenuBar.appSettingsReplaced)
        var activations = 0
        let saved = MenuBar.requestRebuild
        MenuBar.requestRebuild = { _ in activations += 1 }
        MenuBar.sceneDidActivate()
        MenuBar.requestRebuild = saved
        XCTAssertEqual(rebuilds, 2)
        XCTAssertFalse(MenuBar.retryPendingForTesting)
        XCTAssertEqual(activations, 0)
    }

    /// A system that never adds the app menu's Settings…: the rebuilds
    /// stop at the cap (no endless loop), each later than the one before
    /// (never only the next main-queue turn), and Settings… stays in the
    /// Cedric menu every time.
    func testRebuildsForAppMenuSettingsStopAtTheCap() {
        MenuBar.resetRebuildForTesting()
        defer { MenuBar.resetRebuildForTesting() }
        var attempts: [Int] = []
        let saved = MenuBar.requestRebuild
        MenuBar.requestRebuild = { attempts.append($0) }
        defer { MenuBar.requestRebuild = saved }
        for _ in 0..<(MenuBar.maxAppSettingsRebuilds + 5) {
            let b = RecordingBuilder(present: [.find, .spelling, .format])
            MenuBar.apply(to: b)
            XCTAssertEqual(b.settingsInserted.count, 1)
            fireRetry() // the next build is the rebuild it asks for
        }
        MenuBar.sceneDidActivate()
        XCTAssertEqual(attempts, Array(1...MenuBar.maxAppSettingsRebuilds))
        XCTAssertFalse(MenuBar.appSettingsReplaced)
        XCTAssertGreaterThan(MenuBar.rebuildDelay(attempt: 1), 0)
        for n in 1..<MenuBar.maxAppSettingsRebuilds {
            XCTAssertLessThanOrEqual(MenuBar.rebuildDelay(attempt: n), MenuBar.rebuildDelay(attempt: n + 1))
        }
        XCTAssertLessThanOrEqual(MenuBar.rebuildDelay(attempt: MenuBar.maxAppSettingsRebuilds), 8)
    }

    /// A scene becoming active before any build found `.preferences` asks
    /// for a rebuild, which replaces it once it is there.
    func testSceneActivationAsksForARebuildUntilAppMenuSettingsIsReplaced() {
        MenuBar.resetRebuildForTesting()
        defer { MenuBar.resetRebuildForTesting() }
        var rebuilds = 0
        applyMenuBar(RecordingBuilder(present: [.find, .spelling, .format]), rebuilds: &rebuilds)
        // Its retry has fired (and its rebuild hasn't come, or still had
        // no Settings…): none is pending when the scene becomes active.
        fireRetry()
        var activations = 0
        let saved = MenuBar.requestRebuild
        MenuBar.requestRebuild = { _ in activations += 1 }
        MenuBar.sceneDidActivate()
        MenuBar.requestRebuild = saved
        XCTAssertEqual(activations, 1, "becoming active didn't ask for a rebuild")
        let later = RecordingBuilder(present: [.preferences, .find, .spelling, .format])
        applyMenuBar(later, rebuilds: &rebuilds)
        XCTAssertEqual(later.replaced.filter { $0.0 == .preferences }.count, 1)
        XCTAssertTrue(MenuBar.appSettingsReplaced)
    }

    /// Astra's hole (0.5.2 (18) review, round 2): replaced once was
    /// recorded for the life of the process, so a later build without
    /// `.preferences` (the Cedric menu's Settings… back, the system's
    /// item gone) never retried, and a system item added after it took
    /// ⌘, again. Now the current build decides: present → absent starts
    /// the retries again, and the late `.preferences` is replaced.
    func testPresentThenAbsentAppMenuSettingsRetriesAgain() {
        MenuBar.resetRebuildForTesting()
        defer { MenuBar.resetRebuildForTesting() }
        var rebuilds = 0
        let present = RecordingBuilder(present: [.preferences, .find, .spelling, .format])
        applyMenuBar(present, rebuilds: &rebuilds)
        XCTAssertEqual(present.replaced.filter { $0.0 == .preferences }.count, 1)
        XCTAssertTrue(MenuBar.appSettingsReplaced)
        XCTAssertEqual(rebuilds, 0)
        XCTAssertFalse(MenuBar.retryPendingForTesting)
        // A later build without it: Settings… in the Cedric menu, and a retry.
        let absent = RecordingBuilder(present: [.find, .spelling, .format])
        applyMenuBar(absent, rebuilds: &rebuilds)
        XCTAssertTrue(absent.replaced.isEmpty)
        XCTAssertEqual(absent.settingsInserted.count, 1)
        XCTAssertFalse(MenuBar.appSettingsReplaced, "replaced stuck from an earlier build")
        XCTAssertEqual(rebuilds, 1, "present → absent didn't start the retries again")
        XCTAssertTrue(fireRetry(), "the retry after present → absent didn't ask for a rebuild")
        XCTAssertEqual(MenuBar.appSettingsRebuilds, 1)
        // Still absent on that rebuild: the next retry.
        applyMenuBar(RecordingBuilder(present: [.find, .spelling, .format]), rebuilds: &rebuilds)
        XCTAssertEqual(rebuilds, 2)
        XCTAssertTrue(fireRetry())
        // The late `.preferences`: replaced whole, nothing more asked for.
        let late = RecordingBuilder(present: [.preferences, .find, .spelling, .format])
        applyMenuBar(late, rebuilds: &rebuilds)
        let prefs = late.replaced.filter { $0.0 == .preferences }
        XCTAssertEqual(prefs.count, 1, "the late app menu Settings… wasn't replaced")
        XCTAssertEqual(prefs.first?.1.identifier, MenuBar.settingsMenuIdentifier)
        XCTAssertTrue(late.settingsInserted.isEmpty, "Settings… is in the menu bar twice")
        XCTAssertTrue(MenuBar.appSettingsReplaced)
        XCTAssertEqual(rebuilds, 2)
        XCTAssertFalse(MenuBar.retryPendingForTesting)
    }

    /// Sol's must-fix (0.5.2 (18) review, round 2): the cap counted
    /// timers queued, so a burst of builds and scene activations queued
    /// overlapping timers and spent the budget at once. Now a burst
    /// before the first timer fires leaves one retry pending; the budget
    /// is spent by retries delivered, one at a time, on the doubling
    /// back-off up to its eight-second plateau; and a retry whose time
    /// comes after `.preferences` was replaced does nothing.
    func testABurstOfBuildsAndActivationsLeavesOneRetryPending() {
        MenuBar.resetRebuildForTesting()
        defer { MenuBar.resetRebuildForTesting() }
        var scheduled: [Int] = []
        let saved = MenuBar.requestRebuild
        MenuBar.requestRebuild = { scheduled.append($0) }
        defer { MenuBar.requestRebuild = saved }
        // The burst, before any timer fires.
        for _ in 0..<5 {
            MenuBar.apply(to: RecordingBuilder(present: [.find, .spelling, .format]))
            MenuBar.sceneDidActivate()
        }
        XCTAssertEqual(scheduled, [1], "overlapping retries were scheduled")
        XCTAssertTrue(MenuBar.retryPendingForTesting)
        XCTAssertEqual(MenuBar.appSettingsRebuilds, 0, "a retry counted before it was delivered")
        // Delivered one at a time: each fire, then its rebuild (and another
        // burst) schedules exactly the next, until the cap.
        for n in 1...MenuBar.maxAppSettingsRebuilds {
            XCTAssertTrue(fireRetry(), "retry \(n) didn't ask for a rebuild")
            XCTAssertEqual(MenuBar.appSettingsRebuilds, n)
            XCTAssertFalse(MenuBar.retryPendingForTesting)
            for _ in 0..<3 {
                MenuBar.apply(to: RecordingBuilder(present: [.find, .spelling, .format]))
                MenuBar.sceneDidActivate()
            }
        }
        XCTAssertEqual(scheduled, Array(1...MenuBar.maxAppSettingsRebuilds))
        XCTAssertFalse(MenuBar.retryPendingForTesting, "a retry past the cap")
        XCTAssertFalse(fireRetry())
        // The back-off: a quarter second, doubling, then eight seconds.
        XCTAssertEqual(scheduled.map { MenuBar.rebuildDelay(attempt: $0) },
                       [0.25, 0.5, 1, 2, 4, 8, 8, 8, 8, 8, 8, 8])
        XCTAssertEqual(MenuBar.rebuildDelay(attempt: 40), 8)
    }

    /// A retry pending when a build replaces `.preferences` does nothing
    /// when its time comes: no rebuild, not counted.
    func testARetryAfterReplacementDoesNotRebuild() {
        MenuBar.resetRebuildForTesting()
        defer { MenuBar.resetRebuildForTesting() }
        var rebuilds = 0
        applyMenuBar(RecordingBuilder(present: [.find, .spelling, .format]), rebuilds: &rebuilds)
        XCTAssertEqual(rebuilds, 1)
        XCTAssertTrue(MenuBar.retryPendingForTesting)
        // Another build (the system's own) finds and replaces it first.
        applyMenuBar(RecordingBuilder(present: [.preferences, .find, .spelling, .format]), rebuilds: &rebuilds)
        XCTAssertTrue(MenuBar.appSettingsReplaced)
        XCTAssertFalse(fireRetry(), "a retry after replacement asked for a rebuild")
        XCTAssertEqual(MenuBar.appSettingsRebuilds, 0, "a skipped retry was counted")
        XCTAssertFalse(MenuBar.retryPendingForTesting)
        XCTAssertEqual(rebuilds, 1)
        MenuBar.sceneDidActivate()
        XCTAssertFalse(MenuBar.retryPendingForTesting, "becoming active scheduled a retry with Settings… replaced")
    }

    /// ⌘, is also on the responders that stay in the chain whatever holds
    /// the keys: the editor's navigation controller and Ask Cedric's sheet
    /// (whose commands go on to it). Untitled, so it is not listed a second
    /// time, and ahead of the system's ⌘, (the system Settings app).
    func testCommaIsClaimedOnTheNavigationControllerAndAskSheet() {
        let (nav, editor) = editorInNav()
        func settingsKeys(_ r: UIResponder) -> [UIKeyCommand] {
            (r.keyCommands ?? []).filter { $0.input == "," && $0.modifierFlags == .command }
        }
        for (name, r) in [("navigation controller", nav as UIResponder), ("Ask Cedric's sheet", askSheet() as UIResponder)] {
            let keys = settingsKeys(r)
            XCTAssertEqual(keys.count, 1, "\(name): no ⌘,")
            XCTAssertEqual(keys.first?.action, #selector(EditorViewController.showSettings), name)
            XCTAssertEqual(keys.first?.wantsPriorityOverSystemBehavior, true, name)
            XCTAssertEqual(keys.first?.title, "", name)
        }
        XCTAssertTrue(nav.target(forAction: #selector(EditorViewController.showSettings), withSender: nil) as AnyObject? === editor)
    }

    static func commands(_ menu: UIMenu) -> [UIKeyCommand] {
        menu.children.flatMap { e -> [UIKeyCommand] in
            if let m = e as? UIMenu { return commands(m) }
            return (e as? UIKeyCommand).map { [$0] } ?? []
        }
    }

    // MARK: Commands over a modal (Codex review of 0.5.2 (17), must-fix 1)

    typealias Routing = EditorCommandRouting

    /// The policy: everything with nothing up or over Ask Cedric; over
    /// another sheet only Settings, Close and Save; over an alert nothing.
    func testWhatAModalLeavesAvailable() {
        let goToLine = #selector(EditorViewController.goToLine)
        let settings = #selector(EditorViewController.showSettings)
        let close = #selector(EditorViewController.closeDocument)
        let save = #selector(EditorViewController.saveDocument)
        let ask = #selector(EditorViewController.askCedric)
        for action in [goToLine, settings, close, save, ask] {
            XCTAssertTrue(Routing.allows(action, over: .none), "\(action)")
            XCTAssertTrue(Routing.allows(action, over: .askCedric), "\(action)")
            XCTAssertFalse(Routing.allows(action, over: .alert), "\(action)")
        }
        XCTAssertFalse(Routing.allows(goToLine, over: .sheet))
        XCTAssertFalse(Routing.allows(ask, over: .sheet))
        for action in [settings, close, save] { XCTAssertTrue(Routing.allows(action, over: .sheet), "\(action)") }
    }

    /// What is over the editor: the topmost live controller decides.
    func testTheModalOverTheEditor() {
        let (nav, _) = editor()
        XCTAssertEqual(Routing.modal(over: nav), .none)
        let settings = shownSheet()
        nav.presented = settings
        XCTAssertEqual(Routing.modal(over: nav), .sheet)
        let alert = UIAlertController(title: "Go to Line", message: nil, preferredStyle: .alert)
        let w = UIWindow(frame: CGRect(x: 0, y: 0, width: 10, height: 10))
        w.addSubview(alert.view)
        w.isHidden = false
        windows.append(w)
        settings.presented = alert
        XCTAssertEqual(Routing.modal(over: nav), .alert)
        settings.presented = nil
        nav.presented = askSheet()
        XCTAssertEqual(Routing.modal(over: nav), .askCedric)
        // On its way out: not over the editor any more.
        let going = shownSheet()
        going.dismissing = true
        nav.presented = going
        XCTAssertEqual(Routing.modal(over: nav), .none)
    }

    private func askSheet() -> AskSheetHost {
        let host = AskSheetHost(rootView: AskCedricView(model: AskCedricModel(fileName: "README.md", language: .markdown)))
        let w = UIWindow(frame: CGRect(x: 0, y: 0, width: 10, height: 10))
        w.addSubview(host.view)
        w.isHidden = false
        windows.append(w)
        return host
    }

    /// The editor applies the policy itself, so the navigation controller,
    /// browser and scene (which ask it) apply it too: ⌘L is off over
    /// Settings and an alert, on over Ask Cedric; ⌘, and ⌘W stay on over a
    /// sheet.
    func testTheEditorAppliesThePolicy() {
        let (nav, editor) = editor()
        let goToLine = #selector(EditorViewController.goToLine)
        XCTAssertTrue(editor.canPerformAction(#selector(EditorViewController.showStatistics), withSender: nil))
        nav.presented = askSheet()
        XCTAssertTrue(editor.canPerformAction(#selector(EditorViewController.showStatistics), withSender: nil))
        nav.presented = shownSheet()
        XCTAssertFalse(editor.canPerformAction(#selector(EditorViewController.showStatistics), withSender: nil))
        XCTAssertFalse(editor.canPerformAction(goToLine, withSender: nil))
        XCTAssertFalse(editor.canPerformAction(#selector(EditorViewController.askCedric), withSender: nil))
        XCTAssertTrue(editor.canPerformAction(#selector(EditorViewController.showSettings), withSender: nil))
        XCTAssertTrue(editor.canPerformAction(#selector(EditorViewController.closeDocument), withSender: nil))
    }

    /// What the editor presents goes on top of the sheet it shows (Go to
    /// Line over Ask Cedric was refused: the navigation controller was
    /// already presenting).
    func testTheEditorPresentsOnTopOfASheet() {
        let (nav, editor) = editor()
        let sheet = shownSheet()
        nav.presented = sheet
        editor.goToLine()
        XCTAssertEqual(sheet.presentCalls.count, 1)
        XCTAssertTrue(sheet.presentCalls.first is UIAlertController)
    }

    /// Opening Ask Cedric again keeps the open conversation.
    func testAskCedricOpensOnce() {
        let (_, editor) = editor()
        editor.askCedric()
        let first = editor.askModel
        XCTAssertNotNil(first)
        XCTAssertTrue(editor.askIsOpen)
        editor.askCedric()
        XCTAssertTrue(editor.askModel === first, "a second Ask Cedric replaced the open conversation")
    }


    /// astra-353: the browser's gear opened a Settings that ⌘, didn't know was there.
    func testTheBrowsersSettingsIsTheOneCommandCommaLooksFor() {
        XCTAssertTrue(UIHostingSettings.make() is SettingsHost)
    }

    /// astra-350: Focus Preview stopped an answer in the Ask Cedric sheet.
    func testFocusPreviewLeavesTheAskSheetRunning() async throws {
        let (_, editor) = editor()
        let engine = DismissProbeEngine()
        let model = try await startLongAsk(editor, engine: engine)
        XCTAssertNil(editor.askPanel)
        editor.toggleFocusPreview()
        XCTAssertTrue(editor.focusOn)
        // A stop shows only once the request has ended.
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertTrue(model.running)
        model.stop()
        let deadline = Date().addingTimeInterval(10)
        while model.running, Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(model.running)
    }

    // MARK: Ask Cedric going away without Done (astra-758)

    /// A long whole-document review on a server engine, running in the
    /// editor's own Ask model.
    private func startLongAsk(_ editor: EditorViewController, engine: DismissProbeEngine) async throws -> AskCedricModel {
        editor.askCedric()
        let model = try XCTUnwrap(editor.askModel)
        let text = (1...2000).map { "Line \($0): some text in this document" }.joined(separator: "\n")
        model.makeSnapshot = { OwlDocumentSnapshot(text: text, generation: 0) }
        model.settingsProvider = { .default }
        model.makeEngine = { _ in engine }
        model.refreshScope()
        model.selectScope(.wholeDocument)
        model.ask("What does this document say?")
        let deadline = Date().addingTimeInterval(10)
        while await engine.turnCount() < 1, Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        let first = await engine.turnCount()
        XCTAssertGreaterThanOrEqual(first, 1, "the review never reached the engine")
        XCTAssertTrue(model.running)
        return model
    }

    private func askSheetHost(_ editor: EditorViewController) throws -> UIViewController {
        // `askSheet` is private and weak; read it the way the tests cannot otherwise.
        let value = Mirror(reflecting: editor).children.first { $0.label == "askSheet" }?.value
        return try XCTUnwrap(value as? UIViewController, "no Ask sheet was presented")
    }

    /// Swiping the sheet down stops what it was doing: the model, the
    /// engine's request, and the chunks still to come.
    func testSwipeDismissStopsTheAskModel() async throws {
        let (_, editor) = editor()
        let engine = DismissProbeEngine()
        let model = try await startLongAsk(editor, engine: engine)
        defer { model.stop() }
        let host = try askSheetHost(editor)
        // What UIKit calls after an interactive dismiss.
        editor.presentationControllerDidDismiss(try XCTUnwrap(host.presentationController))
        try await Task.sleep(for: .milliseconds(100))
        let atDismiss = await engine.turnCount()
        try await Task.sleep(for: .milliseconds(500))
        let later = await engine.turnCount()
        let cancelled = await engine.sawCancel()
        print("astra-758 A: requests at dismissal+100ms \(atDismiss), 500ms later \(later), engine saw cancel \(cancelled), model.running \(model.running)")
        XCTAssertFalse(model.running, "the swiped-away Ask model is still running")
        XCTAssertTrue(cancelled, "the engine never saw a cancel after the swipe")
        XCTAssertEqual(later, atDismiss, "more chunks were sent after the swipe")
    }

    /// Opening Ask Cedric again after the sheet went away stops the old
    /// model (without Done) rather than leaving it running unseen.
    func testAskAgainStopsTheOldModel() async throws {
        let (_, editor) = editor()
        let engine = DismissProbeEngine()
        let old = try await startLongAsk(editor, engine: engine)
        defer { old.stop() }
        let host = try askSheetHost(editor)
        // The sheet's view is gone (viewDidDisappear), nothing else.
        (host as? AskSheetHost)?.onGone?()
        editor.askCedric()
        XCTAssertFalse(editor.askModel === old, "no new model was built")
        let deadline = ContinuousClock.now + .seconds(3)
        var cancelled = await engine.sawCancel()
        while (old.running || !cancelled) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
            cancelled = await engine.sawCancel()
        }
        XCTAssertFalse(old.running, "the replaced Ask model is still running")
        XCTAssertTrue(cancelled, "the engine never saw a cancel for the replaced model")
    }

    // MARK: Close

    /// Close dismisses from the controller that presented the editor (the
    /// browser): the editor goes with any sheet over it. Dismissing the
    /// editor itself only took the sheet away.
    func testCloseDismissesFromTheBrowser() async throws {
        let (nav, editor) = editor()
        let browser = Stand()
        nav.presenting = browser
        nav.presented = shownSheet()
        let done = expectation(description: "dismissed")
        editor.dismissEditor { done.fulfill() }
        await fulfillment(of: [done], timeout: 2)
        XCTAssertEqual(browser.dismissCalls, 1)
    }
}
