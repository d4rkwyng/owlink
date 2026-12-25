import XCTest
import CedricCore

/// What is on screen is asked while the text view lays out and scrolls. The answer must not disturb that: on the Mac,
/// one that asked for layout made the text's height collapse to a screen, and scrolling to the end stayed at the top.
/// (iOS 27.2 took that version too: these tests guard against it, they never failed.)
@MainActor final class ScrollToEndTests: XCTestCase {
    private var windows: [UIWindow] = []

    override func tearDown() async throws {
        for w in windows { w.isHidden = true; w.rootViewController = nil }
        windows = []
    }

    private let text = (0..<600).map { "Line \($0) has a word in it." }.joined(separator: "\n") + "\n"

    private func show(_ controller: UIViewController) {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        windows.append(window)
    }

    private func turns(_ seconds: Double = 0.4) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    /// Down to the end; the height is an estimate, so more than once.
    private func dragToTheEnd(_ tv: UITextView) {
        for _ in 0..<5 {
            let y = tv.contentSize.height + tv.adjustedContentInset.bottom - tv.bounds.height
            tv.setContentOffset(CGPoint(x: 0, y: max(-tv.adjustedContentInset.top, y)), animated: false)
            tv.layoutIfNeeded()
            turns(0.02)
        }
    }

    private func checkScrollingToTheEnd(_ tv: UITextView, _ name: String, jump: (UITextView) -> Void) {
        let line = (tv.font ?? .systemFont(ofSize: 13)).lineHeight
        XCTAssertGreaterThan(tv.contentSize.height, line * 500, "\(name): the text's height once open")
        for round in 1...3 {
            jump(tv)
            turns()
            XCTAssertGreaterThan(tv.contentSize.height, line * 500, "\(name) \(round): the text's height at its end")
            XCTAssertGreaterThan(tv.contentOffset.y, line * 400, "\(name) \(round): scrolled down")
            let shown = SyntaxColorizer.visibleRange(tv) ?? NSRange()
            XCTAssertGreaterThan(shown.location, tv.textStorage.length / 2, "\(name) \(round): the top line on screen")
            XCTAssertGreaterThanOrEqual(NSMaxRange(shown), tv.textStorage.length - 1, "\(name) \(round): the last line is on screen")
            tv.setContentOffset(CGPoint(x: 0, y: -tv.adjustedContentInset.top), animated: false)
            turns(0.2)
        }
    }

    func testTheEditorScrollsToTheEnd() {
        for ext in ["txt", "md", "swift"] {
            let doc = TextDocument(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + ext))
            if ext == "md" { doc.language.choose(.markdown) }
            if ext == "swift" { doc.language.choose(.swift) }
            doc.text = text
            let editor = EditorViewController(document: doc, readModeOnOpen: false)
            show(UINavigationController(rootViewController: editor))
            turns()
            checkScrollingToTheEnd(editor.textView, ext) { dragToTheEnd($0) }
            checkScrollingToTheEnd(editor.textView, ext + " jump") { editor.revealRange(NSRange(location: $0.textStorage.length, length: 0)) }
        }
    }

    /// Asks at every step of the view's own layout.
    private final class AskingTextView: UITextView {
        var asks = false
        private var asking = false
        private(set) var asked = 0
        private func ask() {
            guard asks, !asking else { return }
            asking = true
            _ = SyntaxColorizer.visibleRange(self)
            asked += 1
            asking = false
        }
        override var contentSize: CGSize { didSet { ask() } }
        override var contentOffset: CGPoint { didSet { ask() } }
        override func layoutSubviews() { ask(); super.layoutSubviews(); ask() }
    }

    func testAskingDuringLayoutLeavesTheTextScrollable() {
        let tv = AskingTextView(usingTextLayoutManager: true)
        tv.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        tv.asks = true
        tv.text = text
        let controller = UIViewController()
        controller.view = tv
        show(controller)
        turns()
        checkScrollingToTheEnd(tv, "asking") { dragToTheEnd($0) }
        XCTAssertGreaterThan(tv.asked, 5)
    }
}
