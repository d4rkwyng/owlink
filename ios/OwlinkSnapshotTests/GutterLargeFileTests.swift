import XCTest
import UIKit
import CedricCore

/// astra-209: the line-number gutter must not make TextKit 2 lay a big
/// document out from its start. Its rows come from the viewport's layout
/// fragments, and match the old caret lookups on small documents.
@MainActor
final class GutterLargeFileTests: XCTestCase {
    private var windows: [UIWindow] = []
    private var previousLineNumbers: Any?

    override func setUp() async throws {
        previousLineNumbers = AppSettings.defaults.object(forKey: AppSettings.Key.lineNumbers)
        AppSettings.lineNumbers = true
    }

    override func tearDown() async throws {
        for window in windows { window.isHidden = true; window.rootViewController = nil }
        windows = []
        if let previousLineNumbers { AppSettings.defaults.set(previousLineNumbers, forKey: AppSettings.Key.lineNumbers) }
        else { AppSettings.defaults.removeObject(forKey: AppSettings.Key.lineNumbers) }
        AppSettings.post()
    }

    private func editor(_ text: String, wrap: Bool = true) -> EditorViewController {
        let doc = TextDocument(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt"))
        doc.text = text
        let editor = EditorViewController(document: doc)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.rootViewController = UINavigationController(rootViewController: editor)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        windows.append(window)
        return editor
    }

    private func gutter(in view: UIView) -> LineNumberGutter? {
        if let g = view as? LineNumberGutter { return g }
        return view.subviews.lazy.compactMap { self.gutter(in: $0) }.first
    }

    private func log(_ lines: Int, long: Bool = false) -> String {
        (0..<lines).map { i in
            long && i % 7 == 0
                ? "line \(i) " + String(repeating: "wraps around the view ", count: 6)
                : "line \(i): the quick brown fox jumps over the lazy dog"
        }.joined(separator: "\n") + "\n"
    }

    /// The old rows, from UITextKit caret lookups, for comparison.
    private func caretRows(_ e: EditorViewController) -> [LineNumberGutter.Row] {
        let tv = e.textView
        guard let vr = SyntaxColorizer.visibleRange(tv) else { return [] }
        let index = e.lineIndex
        let first = index.line(containing: vr.location)
        let last = index.line(containing: min(index.length, NSMaxRange(vr)))
        var rows: [LineNumberGutter.Row] = []
        for i in first...max(first, last) {
            guard let pos = tv.position(from: tv.beginningOfDocument, offset: index.starts[i]) else { continue }
            let y = tv.caretRect(for: pos).midY - tv.bounds.minY
            guard y >= 0, y <= tv.bounds.height else { continue }
            rows.append(LineNumberGutter.Row(line: i + 1, midY: y))
        }
        return rows
    }

    private func assertSame(_ a: [LineNumberGutter.Row], _ b: [LineNumberGutter.Row], _ what: String,
                            file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a.map(\.line), b.map(\.line), "\(what): lines", file: file, line: line)
        for (x, y) in zip(a, b) {
            XCTAssertEqual(x.midY, y.midY, accuracy: 0.75, "\(what): line \(x.line) y", file: file, line: line)
        }
    }

    func testGutterRowsMatchCaretLookups() throws {
        for long in [false, true] {
            let e = editor(log(400, long: long))
            let numbers = try XCTUnwrap(gutter(in: e.view))
            for offset in [CGFloat(0), 1500, 5000] {
                e.textView.setContentOffset(CGPoint(x: 0, y: offset), animated: false)
                e.view.layoutIfNeeded()
                e.textView.textLayoutManager?.textViewportLayoutController.layoutViewport()
                e.layoutGutter()
                let expected = caretRows(e)
                XCTAssertGreaterThan(expected.count, 5)
                assertSame(numbers.rows, expected, "long=\(long) offset=\(offset)")
            }
        }
        XCTAssertEqual(windows.compactMap { $0.rootViewController }.count, 2)
    }

    func testAutomationElementsAreLeftOutOnlyForHugeDocuments() throws {
        let small = editor(log(200))
        XCTAssertEqual(small.textView.automationElements?.count ?? 0, UITextView(usingTextLayoutManager: true).automationElements?.count ?? 0)
        XCTAssertLessThanOrEqual(small.textView.textStorage.length, EditorDocumentTextView.automationElementsLimit)
        let big = editor(log(200_000))
        XCTAssertGreaterThan(big.textView.textStorage.length, EditorDocumentTextView.automationElementsLimit)
        XCTAssertEqual(big.textView.automationElements?.count, 0, "a huge text view handed out its automation elements")
    }

    func testBigDocumentGutterDoesNoCaretLookupsAndStaysFast() throws {
        // About 17 MB, the size that stalled the main thread ~28 s.
        let text = log(300_000)
        XCTAssertGreaterThan(text.utf16.count, 16_000_000)
        let tOpen = CFAbsoluteTimeGetCurrent()
        let e = editor(text)
        let openTime = CFAbsoluteTimeGetCurrent() - tOpen
        print("astra-209: first layout of the 17 MB editor took \(openTime) s")
        let numbers = try XCTUnwrap(gutter(in: e.view))
        XCTAssertLessThan(openTime, 5.0, "first layout took \(openTime) s")
        let tv = e.textView
        // Go near the end by text range: TextKit 2's content size is an
        // estimate until laid out, so a content offset is unreliable (iOS 26).
        tv.setContentOffset(CGPoint(x: 0, y: tv.contentSize.height * 0.9), animated: false)
        e.view.layoutIfNeeded()
        tv.textLayoutManager?.textViewportLayoutController.layoutViewport()
        print("astra-209: window \(tv.window != nil) frame \(tv.frame) offset \(tv.contentOffset.y) of content height \(tv.contentSize.height)")
        let lookups = e.gutterCaretLookups
        let walked = e.gutterFragmentsWalked
        let t0 = CFAbsoluteTimeGetCurrent()
        for _ in 0..<5 { e.layoutGutter() }
        let each = (CFAbsoluteTimeGetCurrent() - t0) / 5
        print("astra-209: gutter layout near the end of 17 MB took \(each) s; rows \(numbers.rows.count)")
        XCTAssertEqual(e.gutterCaretLookups, lookups, "the gutter used UITextKit caret lookups")
        XCTAssertGreaterThan(e.gutterFragmentsWalked, walked)
        XCTAssertLessThan(e.gutterFragmentsWalked - walked, 5 * 400, "walked more than the viewport")
        XCTAssertFalse(numbers.rows.isEmpty)
        // iOS 26 keeps the offset near the top here (the content size is
        // still an estimate); where it did scroll, the rows are from the end.
        if tv.contentOffset.y > tv.contentSize.height * 0.5 {
            XCTAssertGreaterThan(numbers.rows.first?.line ?? 0, 200_000)
        }
        XCTAssertLessThan(each, 1.0, "gutter layout took \(each) s")
    }
}
