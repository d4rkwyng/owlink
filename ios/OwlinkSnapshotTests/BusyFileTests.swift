import XCTest
import UIKit
import CedricCore

/// A file another app is still writing never freezes the editor or leaves it locked.
@MainActor
final class BusyFileTests: XCTestCase {
    private var windows: [UIWindow] = []

    override func tearDown() async throws {
        for w in windows { w.isHidden = true; w.rootViewController = nil }
        windows = []
    }

    private func editor(_ bytes: Data) throws -> EditorViewController {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true).appendingPathComponent("old.txt")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try bytes.write(to: url)
        let doc = TextDocument(fileURL: url)
        try doc.load(fromContents: bytes, ofType: nil)
        let editor = EditorViewController(document: doc, readModeOnOpen: false)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.rootViewController = UINavigationController(rootViewController: editor)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        windows.append(window)
        return editor
    }

    /// Another app writing `url` until the returned closure is called, or 5 s at most.
    private func writing(_ url: URL) -> () -> Void {
        let started = DispatchSemaphore(value: 0), finish = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            NSFileCoordinator().coordinate(writingItemAt: url, options: [], error: nil) { _ in
                started.signal()
                _ = finish.wait(timeout: .now() + 5)
            }
        }
        started.wait()
        return { finish.signal() }
    }

    private func spin(_ seconds: TimeInterval = 10, until done: () -> Bool) {
        let deadline = Date().addingTimeInterval(seconds)
        while !done(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    }

    private let bytes = Data([0x63, 0x61, 0x66, 0xE9, 0x0A])

    /// FIX (astra-13): Reopen with Encoding read the file on the main thread, so the editor froze until the other app was done.
    func testReopenWaitsOffTheMainThread() throws {
        let e = try editor(bytes)
        let finish = writing(e.document.fileURL)
        var ok: Bool?
        let start = Date()
        e.readAndReopen(with: .macRoman) { ok = $0 }
        XCTAssertLessThan(Date().timeIntervalSince(start), 1, "returns at once")
        XCTAssertNil(ok)
        finish()
        spin { ok != nil }
        XCTAssertEqual(ok, true)
        XCTAssertEqual(e.textView.text, TextCodec.decode(bytes, as: .macRoman)?.text)
    }

    /// Text typed while the file is read is never replaced.
    func testTextTypedWhileReopenReadsStays() throws {
        let e = try editor(bytes)
        let finish = writing(e.document.fileURL)
        var ok: Bool?
        e.readAndReopen(with: .macRoman) { ok = $0 }
        e.applyTextEdit(TextEdit(range: NSRange(location: 0, length: 0), replacement: "typed ", selection: NSRange(location: 6, length: 0)),
                        actionName: "Typing")
        let typed = e.textView.text
        finish()
        spin { ok != nil }
        XCTAssertEqual(ok, false)
        XCTAssertEqual(e.textView.text, typed)
    }

    func testReopenGivesUpOnAFileThatStaysBusy() throws {
        let e = try editor(bytes)
        let before = e.textView.text
        let finish = writing(e.document.fileURL)
        defer { finish() }
        var ok: Bool?
        e.readAndReopen(with: .macRoman, timeout: 0.3) { ok = $0 }
        spin(3) { ok != nil }
        XCTAssertEqual(ok, false)
        XCTAssertEqual(e.textView.text, before)
    }

    /// FIX (astra-599): the editor is locked until Keep Mine or Use Theirs is asked, and that waited for the copy of
    /// the other version without end.
    func testTheQuestionAboutTwoVersionsDoesNotWaitForever() throws {
        let e = try editor(bytes)
        let finish = writing(e.document.fileURL)
        defer { finish() }
        var kept: [Bool] = []
        DocumentCopies.keepDisk(of: e.document, kind: .externalVersion, timeout: 0.3) { kept.append($0) }
        spin(3) { !kept.isEmpty }
        XCTAssertEqual(kept, [false], "asked, and told there is no copy")
    }

    func testTheOtherVersionIsCopied() throws {
        let e = try editor(bytes)
        var kept: [Bool] = []
        DocumentCopies.keepDisk(of: e.document, kind: .externalVersion) { kept.append($0) }
        spin { !kept.isEmpty }
        XCTAssertEqual(kept, [true])
    }

    /// FIX (astra-307): the text sent to a detached preview was kept after its window closed.
    func testAClosedPreviewWindowLetsGoOfTheText() {
        let path = "/tmp/\(UUID().uuidString)/notes.md"
        let target = PreviewWindows.Target(documentPath: path, editorWindow: "w1", title: "notes.md")
        for id in ["p1", "p2"] { DetachedPreviews.registry.register(previewWindow: id, target: target) }
        DetachedPreviews.publish(path: path, snapshot: .init(url: URL(fileURLWithPath: path), markdown: "text", palette: EditorPalettes.light))
        XCTAssertTrue(DetachedPreviews.keepsText(forPath: path))
        DetachedPreviews.detach(window: "p1")
        XCTAssertTrue(DetachedPreviews.keepsText(forPath: path), "the other one still shows it")
        DetachedPreviews.detach(window: "p2")
        XCTAssertFalse(DetachedPreviews.keepsText(forPath: path))
    }
}
