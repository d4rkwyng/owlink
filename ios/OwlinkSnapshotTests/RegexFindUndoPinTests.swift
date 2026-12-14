import XCTest
import UIKit
import CedricCore

@MainActor
private final class FindTestOptions: UITextSearchOptions {
    var matchCase = false
    var wholeWord = false
    var startsWith = false
    override var stringCompareOptions: NSString.CompareOptions { matchCase ? [] : [.caseInsensitive] }
    override var wordMatchMethod: UITextSearchOptions.WordMatchMethod {
        wholeWord ? .fullWord : startsWith ? .startsWith : .contains
    }
}

@MainActor
final class RegexFindUndoPinTests: XCTestCase {
    private var windows: [UIWindow] = []

    override func setUp() async throws {
        AppSettings.defaults.removeObject(forKey: AppSettings.Key.findRegex)
    }

    override func tearDown() async throws {
        AppSettings.defaults.removeObject(forKey: AppSettings.Key.findRegex)
        for window in windows { window.isHidden = true; window.rootViewController = nil }
        windows = []
    }

    private func editor(_ text: String) -> EditorViewController {
        let document = TextDocument(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt"))
        document.text = text
        let editor = EditorViewController(document: document, readModeOnOpen: false)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.rootViewController = UINavigationController(rootViewController: editor)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        editor.regexFind.setEnabled(true)
        windows.append(window)
        return editor
    }

    /// Polls (up to a deadline) rather than sleeping a fixed time.
    private func until(_ timeout: TimeInterval = 10, _ condition: () -> Bool) async throws -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { return false }
            try await Task.sleep(for: .milliseconds(20))
        }
        return true
    }

    private func session(_ editor: EditorViewController) throws -> UIFindSession {
        let interaction = try XCTUnwrap(editor.textView.findInteraction)
        return try XCTUnwrap(editor.textView.findInteraction(interaction, sessionFor: editor.textView))
    }

    private func search(_ session: UIFindSession, _ query: String, _ options: UITextSearchOptions,
                        expecting count: Int, file: StaticString = #filePath, line: UInt = #line) async throws {
        session.performSearch(query: query, options: options)
        let reached = try await until { session.resultCount == count }
        XCTAssertTrue(reached, "expected \(count) results, saw \(session.resultCount)", file: file, line: line)
    }

    private func textRange(_ range: NSRange, in view: UITextView) throws -> UITextRange {
        let start = try XCTUnwrap(view.position(from: view.beginningOfDocument, offset: range.location))
        let end = try XCTUnwrap(view.position(from: start, offset: range.length))
        return try XCTUnwrap(view.textRange(from: start, to: end))
    }

    /// FIX: Undo must restore the precomposed character without consuming X.
    func testFIXSingleReplaceKeepsFollowingCharacterOnUndo() async throws {
        let original = "\u{E9}X"
        let editor = editor(original)
        editor.textView.becomeFirstResponder()
        let session = try session(editor)
        try await search(session, "(\u{E9})", FindTestOptions(), expecting: 1)

        let find = editor.regexFind
        let range = try textRange(NSRange(location: 0, length: 1), in: editor.textView)
        find.replace(foundTextRange: range, document: nil, withText: "e\u{301}")
        XCTAssertEqual(Array(editor.textView.text.utf16), Array("e\u{301}X".utf16))
        editor.textView.undoManager?.undo()
        XCTAssertEqual(Array(editor.textView.text.utf16), Array(original.utf16))
    }

    /// FIX: Each decomposed replacement shifts the next undo range by one UTF-16 unit.
    func testFIXReplaceAllUndoesAdjacentCanonicalMatches() async throws {
        let original = "\u{E9}\u{E9}X\u{E9}Y"
        let expected = "e\u{301}e\u{301}Xe\u{301}Y"
        let editor = editor(original)
        editor.textView.becomeFirstResponder()
        let session = try session(editor)
        let options = FindTestOptions()
        let pattern = "(\u{E9})"
        try await search(session, pattern, options, expecting: 3)

        session.replaceAll(searchQuery: pattern, replacementString: "e\u{301}", options: options)
        let replaced = try await until { Array(editor.textView.text.utf16) == Array(expected.utf16) }
        XCTAssertTrue(replaced)
        editor.textView.undoManager?.undo()
        XCTAssertEqual(Array(editor.textView.text.utf16), Array(original.utf16))
    }

    /// FIX: $1 preserves the emoji or CJK prefix while every é expands, including the last one at EOF.
    func testFIXReplaceAllUndoesUnicodeCapturesThroughEndOfText() async throws {
        let original = "😀\u{E9}中文\u{E9}X😀\u{E9}"
        let expected = "😀e\u{301}中文e\u{301}X😀e\u{301}"
        let editor = editor(original)
        editor.textView.becomeFirstResponder()
        let session = try session(editor)
        let options = FindTestOptions()
        let pattern = "(😀|中文)\u{E9}"
        try await search(session, pattern, options, expecting: 3)

        session.replaceAll(searchQuery: pattern, replacementString: "$1e\u{301}", options: options)
        let replaced = try await until { Array(editor.textView.text.utf16) == Array(expected.utf16) }
        XCTAssertTrue(replaced)
        editor.textView.undoManager?.undo()
        XCTAssertEqual(Array(editor.textView.text.utf16), Array(original.utf16))
    }

    /// FIX: a doubled emoji ($1$1) is replaced and undone to the original UTF-16 (a changed-length replacement), then
    /// a canonically equal replacement (e-acute -> e + combining acute) in the same text is replaced and undone too.
    func testFIXSingleReplaceUndoesDoubledEmojiCapture() async throws {
        let original = "\u{1F600}Z\u{E9}"
        let editor = editor(original)
        editor.textView.becomeFirstResponder()
        let session = try session(editor)
        try await search(session, "(\u{1F600})", FindTestOptions(), expecting: 1)

        let find = editor.regexFind
        let range = try textRange(NSRange(location: 0, length: 2), in: editor.textView)
        find.replace(foundTextRange: range, document: nil, withText: "$1$1")
        XCTAssertEqual(Array(editor.textView.text.utf16), Array("\u{1F600}\u{1F600}Z\u{E9}".utf16))
        editor.textView.undoManager?.undo()
        XCTAssertEqual(Array(editor.textView.text.utf16), Array(original.utf16))

        try await search(session, "(\u{E9})", FindTestOptions(), expecting: 1)
        let acute = try textRange(NSRange(location: 3, length: 1), in: editor.textView)
        find.replace(foundTextRange: acute, document: nil, withText: "e\u{301}")
        XCTAssertEqual(Array(editor.textView.text.utf16), Array("\u{1F600}Ze\u{301}".utf16))
        editor.textView.undoManager?.undo()
        XCTAssertEqual(Array(editor.textView.text.utf16), Array(original.utf16))
    }

    /// FIX: a length-changing single Replace on the last line of a multi-line text with no trailing newline:
    /// undo restores the exact original UTF-16.
    func testFIXSingleReplaceOnUnterminatedLastLineUndoes() async throws {
        let original = "first line\nsecond line\nlast \u{E9}"
        let editor = editor(original)
        editor.textView.becomeFirstResponder()
        let session = try session(editor)
        try await search(session, "(\u{E9})", FindTestOptions(), expecting: 1)

        let length = (original as NSString).length
        let range = try textRange(NSRange(location: length - 1, length: 1), in: editor.textView)
        editor.regexFind.replace(foundTextRange: range, document: nil, withText: "e\u{301}")
        XCTAssertEqual(Array(editor.textView.text.utf16), Array("first line\nsecond line\nlast e\u{301}".utf16))
        editor.textView.undoManager?.undo()
        XCTAssertEqual(Array(editor.textView.text.utf16), Array(original.utf16))
    }

    /// FIX: Replace All (a match on every line, the last line unterminated, replacement longer than the match):
    /// undo restores the exact original UTF-16.
    func testFIXReplaceAllOnUnterminatedLastLineUndoes() async throws {
        let original = "\u{E9} one\n\u{E9} two\nlast \u{E9}"
        let expected = "e\u{301} one\ne\u{301} two\nlast e\u{301}"
        let editor = editor(original)
        editor.textView.becomeFirstResponder()
        let session = try session(editor)
        let options = FindTestOptions()
        let pattern = "(\u{E9})"
        try await search(session, pattern, options, expecting: 3)

        session.replaceAll(searchQuery: pattern, replacementString: "e\u{301}", options: options)
        let replaced = try await until { Array(editor.textView.text.utf16) == Array(expected.utf16) }
        XCTAssertTrue(replaced)
        editor.textView.undoManager?.undo()
        XCTAssertEqual(Array(editor.textView.text.utf16), Array(original.utf16))
    }

    /// GUARD: With regex off, the system replaces only the first cat and undoes it.
    func testGUARDSystemSingleReplaceAndUndo() async throws {
        let original = "cat X cat"
        let editor = editor(original)
        editor.textView.becomeFirstResponder()
        editor.regexFind.setEnabled(false)
        let session = try session(editor)
        try await search(session, "cat", FindTestOptions(), expecting: 2)

        let find = editor.regexFind
        let range = try textRange(NSRange(location: 0, length: 3), in: editor.textView)
        find.replace(foundTextRange: range, document: nil, withText: "dog")
        XCTAssertEqual(Array(editor.textView.text.utf16), Array("dog X cat".utf16))
        editor.textView.undoManager?.undo()
        XCTAssertEqual(Array(editor.textView.text.utf16), Array(original.utf16))
    }

    /// GUARD: One undo restores all ASCII captures across lines, including the unterminated last line.
    func testGUARDReplaceAllASCIICapturesAndUndo() async throws {
        let original = "one 12 two 34\nthree 56"
        let expected = "12:one 34:two\n56:three"
        let editor = editor(original)
        editor.textView.becomeFirstResponder()
        let session = try session(editor)
        let options = FindTestOptions()
        let pattern = "([a-z]+) ([0-9]+)"
        try await search(session, pattern, options, expecting: 3)

        session.replaceAll(searchQuery: pattern, replacementString: "$2:$1", options: options)
        let replaced = try await until { Array(editor.textView.text.utf16) == Array(expected.utf16) }
        XCTAssertTrue(replaced)
        editor.textView.undoManager?.undo()
        XCTAssertEqual(Array(editor.textView.text.utf16), Array(original.utf16))
    }
}
