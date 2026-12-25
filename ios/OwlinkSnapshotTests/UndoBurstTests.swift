import XCTest
import CedricCore

/// Edits and undos handled with no layout between them, as when keys queue up while the device is busy. TextKit then
/// looked forever for what is below the text's end; what the editor asks must come back.
@MainActor final class UndoBurstTests: XCTestCase {
    private var windows: [UIWindow] = []

    override func tearDown() async throws {
        for w in windows { w.isHidden = true; w.rootViewController = nil }
        windows = []
    }

    private func textView(_ text: String) -> UITextView {
        let doc = TextDocument(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md"))
        doc.language.choose(.markdown)
        doc.text = text
        let editor = EditorViewController(document: doc, readModeOnOpen: false)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.rootViewController = UINavigationController(rootViewController: editor)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        windows.append(window)
        return editor.textView
    }

    /// Ends the test run when the main thread stands still: a hang can't fail a test in any other way.
    private final class Watch: @unchecked Sendable {
        private let lock = NSLock()
        private var at: Date? = Date()
        init() {
            Thread.detachNewThread { [self] in
                while let last = lock.withLock({ at }) {
                    if Date().timeIntervalSince(last) > 30 { fatalError("the main thread hangs after edits and undos") }
                    Thread.sleep(forTimeInterval: 0.5)
                }
            }
        }
        func beat() { lock.withLock { at = Date() } }
        func stop() { lock.withLock { at = nil } }
    }

    private func burst(_ start: String, seed first: UInt64) {
        let tv = textView(start), watch = Watch()
        defer { watch.stop() }
        var seed = first
        func pick(_ n: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int((seed >> 33) % UInt64(n))
        }
        let table = "\n\n|     |     |\n| --- | --- |\n|     |     |\n|     |     |\n"
        for _ in 0..<60 {
            for _ in 0...pick(4) {
                let len = tv.textStorage.length
                switch pick(8) {
                case 0...2: tv.undoManager?.undo()
                case 3: tv.undoManager?.redo()
                case 4: tv.insertText(table)
                case 5: tv.insertText("x")
                case 6: tv.insertText("\n")
                default:
                    let at = pick(len + 1)
                    tv.selectedRange = NSRange(location: at, length: min(pick(8), len - at))
                }
            }
            _ = SyntaxColorizer.visibleRange(tv)
            RunLoop.main.run(until: Date().addingTimeInterval(Double(pick(4)) * 0.01))
            watch.beat()
        }
    }

    func testAShortTextComesBack() {
        for seed in 1...12 { burst("hello world\nTitle line\na\nb\nc\n", seed: UInt64(seed)) }
    }

    /// From 5,000 characters, a line is asked for the character at a point itself.
    func testALongLineAtTheEndComesBack() {
        for seed in 1...3 { burst("hello world\n" + String(repeating: "word ", count: 1_050), seed: UInt64(seed)) }
    }

    func testATextThatEndsOnScreenIsVisibleToItsEnd() {
        for text in ["", "a", "a\n", "hello world\nb\n\n", "hello\n" + String(repeating: "word ", count: 1_050)] {
            let tv = textView(text)
            let r = SyntaxColorizer.visibleRange(tv)
            if tv.contentSize.height < tv.bounds.height { XCTAssertEqual(r, NSRange(location: 0, length: tv.textStorage.length)) }
        }
        let long = textView(String(repeating: "a line\n", count: 2_000))
        let r = SyntaxColorizer.visibleRange(long)
        XCTAssertEqual(r?.location, 0)
        XCTAssertLessThan(r?.length ?? .max, 2_000, "only the lines on screen")
        var times: [Double] = []
        for _ in 0..<200 {
            let t = CACurrentMediaTime()
            _ = SyntaxColorizer.visibleRange(long)
            times.append((CACurrentMediaTime() - t) * 1_000)
        }
        print("visibleRange median ms", times.sorted()[100])
    }
}
