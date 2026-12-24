import XCTest
import UIKit
import CedricCore

/// astra-422: Open Quickly read the document's folder on the main thread before its sheet came up.
@MainActor
final class OpenQuicklyFolderTests: XCTestCase {
    private var window: UIWindow?

    override func tearDown() async throws {
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
    }

    private final class Probe: @unchecked Sendable {
        private let lock = NSLock()
        private var _threads: [Bool] = []
        let answers = DispatchSemaphore(value: 0)
        /// For each question: was it asked on the main thread?
        var asked: [Bool] { lock.withLock { _threads } }
        func ask() -> Bool {
            let main = Thread.isMainThread
            lock.withLock { _threads.append(main) }
            if !main { answers.wait() }
            return true
        }
    }

    func testTheSheetComesUpWhileTheFolderIsStillLookedAt() async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let doc = TextDocument(fileURL: folder.appendingPathComponent("a.md"))
        doc.text = "# One\n"
        let editor = EditorViewController(document: doc, readModeOnOpen: false)
        let probe = Probe()
        editor.canReadFolder = { _, _ in probe.ask() }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.rootViewController = UINavigationController(rootViewController: editor)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        self.window = window
        editor.openQuickly()
        XCTAssertNotNil(editor.presentedViewController ?? editor.navigationController?.presentedViewController)
        XCTAssertFalse(probe.asked.contains(true), "the folder was looked at on the main thread")
        // What the sheet calls once it is up (its `.task` does not run in this test's window).
        for _ in 0..<4 { probe.answers.signal() }
        let root = await editor.quickOpenRoot()
        XCTAssertEqual(root?.standardizedFileURL.path, folder.standardizedFileURL.path)
        XCTAssertFalse(probe.asked.isEmpty || probe.asked.contains(true))
    }

    /// astra-138: each sheet that was closed stayed in memory, because its own closures held it.
    func testTheSheetDoesNotHoldItself() {
        let editor = EditorViewController(document: TextDocument(fileURL: URL(fileURLWithPath: "/nowhere/\(UUID().uuidString)/note.md")))
        weak var sheet: UIViewController?
        autoreleasepool {
            let made = editor.quickOpenSheet()
            sheet = made
            XCTAssertNotNil(sheet)
        }
        XCTAssertNil(sheet)
    }
}
