import XCTest
import UIKit
import CedricCore

@MainActor
final class BookmarkTests: XCTestCase {
    private var windows: [UIWindow] = []
    private var editors: [EditorViewController] = []
    private var previousLineNumbers: Any?

    override func setUp() async throws {
        previousLineNumbers = AppSettings.defaults.object(forKey: AppSettings.Key.lineNumbers)
    }

    override func tearDown() async throws {
        for editor in editors {
            editor.regexFind.bookmarkSearchGate = nil
            editor.regexFind.cancelBookmarkSearch()
        }
        editors = []
        for window in windows { window.isHidden = true; window.rootViewController = nil }
        windows = []
        if let previousLineNumbers { AppSettings.defaults.set(previousLineNumbers, forKey: AppSettings.Key.lineNumbers) }
        else { AppSettings.defaults.removeObject(forKey: AppSettings.Key.lineNumbers) }
        AppSettings.post()
    }

    private func editor(_ text: String, readOnly: Bool = false) -> EditorViewController {
        let doc = TextDocument(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".swift"))
        doc.language.choose(.swift)
        doc.text = text
        let editor = EditorViewController(document: doc, readModeOnOpen: readOnly)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1024, height: 768))
        window.rootViewController = UINavigationController(rootViewController: editor)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        windows.append(window)
        editors.append(editor)
        return editor
    }

    private func caret(_ editor: EditorViewController, line: Int) {
        editor.textView.selectedRange = NSRange(location: editor.lineIndex.starts[line], length: 0)
    }

    private func gutter(in view: UIView) -> LineNumberGutter? {
        if let g = view as? LineNumberGutter { return g }
        return view.subviews.lazy.compactMap { self.gutter(in: $0) }.first
    }

    private func menuItem(_ editor: EditorViewController, _ id: String) throws -> UIAction {
        try XCTUnwrap(editor.bookmarksMenu().children.compactMap { $0 as? UIAction }.first { $0.accessibilityIdentifier == id })
    }

    // MARK: Toggle, Next / Previous, Clear

    func testToggleCaretLineLeavesTextAlone() {
        let editor = editor("a\nb\nc\n")
        caret(editor, line: 1)
        editor.toggleBookmarkMenu(nil)
        XCTAssertEqual(editor.bookmarks.lines, [1])
        XCTAssertEqual(editor.textView.text, "a\nb\nc\n")
        editor.toggleBookmarkMenu(nil)
        XCTAssertTrue(editor.bookmarks.isEmpty)
        XCTAssertEqual(editor.textView.text, "a\nb\nc\n")
    }

    func testToggleWorksReadOnly() {
        let editor = editor("a\nb\n", readOnly: true)
        XCTAssertTrue(editor.canPerformAction(#selector(EditorViewController.toggleBookmarkMenu(_:)), withSender: nil))
        caret(editor, line: 1)
        editor.toggleBookmarkMenu(nil)
        XCTAssertEqual(editor.bookmarks.lines, [1])
        XCTAssertEqual(editor.textView.text, "a\nb\n")
        XCTAssertFalse(try menuItem(editor, "editor.bookmarkLine").attributes.contains(.disabled))
    }

    func testNextPreviousWrapAndEmptyIsNoOp() {
        let editor = editor("0\n1\n2\n3\n4\n")
        caret(editor, line: 2)
        editor.nextBookmarkMenu(nil)
        editor.previousBookmarkMenu(nil)
        XCTAssertEqual(editor.textView.selectedRange, NSRange(location: editor.lineIndex.starts[2], length: 0))
        editor.bookmarks = Bookmarks([1, 3])
        caret(editor, line: 0)
        editor.nextBookmarkMenu(nil)
        XCTAssertEqual(editor.caretLine, 1)
        XCTAssertEqual(editor.textView.selectedRange, NSRange(location: editor.lineIndex.starts[1], length: 0))
        editor.nextBookmarkMenu(nil)
        XCTAssertEqual(editor.caretLine, 3)
        editor.nextBookmarkMenu(nil)
        XCTAssertEqual(editor.caretLine, 1, "Next wraps to the first")
        editor.previousBookmarkMenu(nil)
        XCTAssertEqual(editor.caretLine, 3, "Previous wraps to the last")
        editor.previousBookmarkMenu(nil)
        XCTAssertEqual(editor.caretLine, 1)
    }

    func testClearBookmarks() {
        let editor = editor("a\nb\nc\n")
        editor.bookmarks = Bookmarks([0, 2])
        editor.clearBookmarksMenu(nil)
        XCTAssertTrue(editor.bookmarks.isEmpty)
    }

    // MARK: Following edits

    func testTypedNewlineAboveMovesBookmarks() {
        let editor = editor("a\nb\nc\n")
        editor.bookmarks = Bookmarks([1, 2])
        editor.textView.textStorage.replaceCharacters(in: NSRange(location: 0, length: 0), with: "\n")
        XCTAssertEqual(editor.bookmarks.lines, [2, 3])
        caret(editor, line: 0)
        editor.textView.insertText("x\n")
        XCTAssertEqual(editor.textView.text, "x\n\na\nb\nc\n")
        XCTAssertEqual(editor.bookmarks.lines, [3, 4])
    }

    func testDeleteLineDropsBookmarkAndUndoRestores() {
        let editor = editor("a\nb\nc\nd\n")
        editor.bookmarks = Bookmarks([1, 2])
        caret(editor, line: 1)
        editor.deleteLine(nil)
        XCTAssertEqual(editor.textView.text, "a\nc\nd\n")
        XCTAssertEqual(editor.bookmarks.lines, [1], "b's bookmark goes, c's moves up with it")
        editor.textView.undoManager?.undo()
        XCTAssertEqual(editor.textView.text, "a\nb\nc\nd\n")
        XCTAssertEqual(editor.bookmarks.lines, [1, 2])
        editor.textView.undoManager?.redo()
        XCTAssertEqual(editor.textView.text, "a\nc\nd\n")
        XCTAssertEqual(editor.bookmarks.lines, [1])
    }

    func testMoveLineTakesBookmarkAndUndoRestores() {
        let editor = editor("a\nb\nc\n")
        editor.bookmarks = Bookmarks([0])
        caret(editor, line: 0)
        editor.moveLineDown(nil)
        XCTAssertEqual(editor.textView.text, "b\na\nc\n")
        XCTAssertEqual(editor.bookmarks.lines, [1])
        editor.textView.undoManager?.undo()
        XCTAssertEqual(editor.textView.text, "a\nb\nc\n")
        XCTAssertEqual(editor.bookmarks.lines, [0])
        editor.textView.undoManager?.redo()
        XCTAssertEqual(editor.textView.text, "b\na\nc\n")
        XCTAssertEqual(editor.bookmarks.lines, [1])
        caret(editor, line: 1)
        editor.moveLineUp(nil)
        XCTAssertEqual(editor.textView.text, "a\nb\nc\n")
        XCTAssertEqual(editor.bookmarks.lines, [0])
    }

    func testMultiLineCommentKeepsBookmarksOnTheirLines() {
        let editor = editor("let a = 1\nlet b = 2\nlet c = 3\n")
        editor.bookmarks = Bookmarks([1, 2])
        editor.textView.selectedRange = NSRange(location: 0, length: (editor.textView.text as NSString).length)
        editor.commentSelection(nil)
        XCTAssertEqual(editor.textView.text, "// let a = 1\n// let b = 2\n// let c = 3\n")
        XCTAssertEqual(editor.bookmarks.lines, [1, 2])
        editor.textView.undoManager?.undo()
        XCTAssertEqual(editor.bookmarks.lines, [1, 2])
    }

    func testSeveralEditsInOneStepKeepBookmarks() {
        let editor = editor("a\nb\nc\nd\n")
        editor.bookmarks = Bookmarks([1, 3])
        // Insert a line above b and rewrite d, applied as one step.
        editor.applyTextEdits([(NSRange(location: 2, length: 0), "new\n"), (NSRange(location: 6, length: 1), "D")],
                              selection: NSRange(location: 0, length: 0), actionName: "Test")
        XCTAssertEqual(editor.textView.text, "a\nnew\nb\nc\nD\n")
        XCTAssertEqual(editor.bookmarks.lines, [2, 4])
    }

    func testReloadClearsBookmarks() {
        let editor = editor("a\nb\n")
        editor.bookmarks = Bookmarks([1])
        editor.document.onReload?()
        XCTAssertTrue(editor.bookmarks.isEmpty)
    }

    // MARK: Menus

    func testMenuTitlesAndEnablement() throws {
        let editor = editor("a\nb\nc\n")
        caret(editor, line: 1)
        XCTAssertEqual(try menuItem(editor, "editor.bookmarkLine").title, "Bookmark Line")
        for id in ["editor.nextBookmark", "editor.previousBookmark", "editor.clearBookmarks"] {
            XCTAssertTrue(try menuItem(editor, id).attributes.contains(.disabled), id)
        }
        for action in [#selector(EditorViewController.nextBookmarkMenu(_:)), #selector(EditorViewController.previousBookmarkMenu(_:)),
                       #selector(EditorViewController.clearBookmarksMenu(_:))] {
            XCTAssertFalse(editor.canPerformAction(action, withSender: nil))
        }
        let command = UICommand(title: "Bookmark Line", action: #selector(EditorViewController.toggleBookmarkMenu(_:)))
        editor.validate(command)
        XCTAssertEqual(command.title, "Bookmark Line")

        editor.toggleBookmarkMenu(nil)
        XCTAssertEqual(try menuItem(editor, "editor.bookmarkLine").title, "Remove Bookmark")
        editor.validate(command)
        XCTAssertEqual(command.title, "Remove Bookmark")
        for id in ["editor.nextBookmark", "editor.previousBookmark", "editor.clearBookmarks"] {
            XCTAssertFalse(try menuItem(editor, id).attributes.contains(.disabled), id)
        }
        for action in [#selector(EditorViewController.nextBookmarkMenu(_:)), #selector(EditorViewController.previousBookmarkMenu(_:)),
                       #selector(EditorViewController.clearBookmarksMenu(_:))] {
            XCTAssertTrue(editor.canPerformAction(action, withSender: nil))
        }
        caret(editor, line: 0)
        XCTAssertEqual(try menuItem(editor, "editor.bookmarkLine").title, "Bookmark Line")
        // In the ⋯ menu.
        // (Under More › since 0.5.2 (18).)
        let more = allSubmenus(editor.moreMenuItems())
        XCTAssertTrue(more.contains { $0.title == "Bookmarks" })
    }

    // MARK: Gutter

    func testGutterMarksBookmarkedRowAndTapToggles() throws {
        AppSettings.lineNumbers = true
        let editor = editor("a\nb\nc\nd\n")
        let window = try XCTUnwrap(editor.view.window)
        let numbers = try XCTUnwrap(gutter(in: editor.view))
        caret(editor, line: 1)
        editor.toggleBookmarkMenu(nil)
        window.layoutIfNeeded()
        editor.layoutGutter()
        XCTAssertFalse(numbers.isHidden)
        XCTAssertEqual(numbers.markedRows, [2])
        XCTAssertTrue(numbers.isUserInteractionEnabled)
        let row = try XCTUnwrap(numbers.rows.first { $0.line == 2 })
        let neighbour = try XCTUnwrap(numbers.rows.first { $0.line == 3 })
        XCTAssertEqual(numbers.line(at: CGPoint(x: 4, y: row.midY + 2)), 2)
        XCTAssertEqual(numbers.line(at: CGPoint(x: 4, y: neighbour.midY - 2)), 3)
        // A tap on row 3 bookmarks it; another on row 2 removes that one.
        numbers.onTapLine?(numbers.line(at: CGPoint(x: 4, y: neighbour.midY))!)
        XCTAssertEqual(editor.bookmarks.lines, [1, 2])
        numbers.onTapLine?(numbers.line(at: CGPoint(x: 4, y: row.midY))!)
        XCTAssertEqual(editor.bookmarks.lines, [2])
        XCTAssertEqual(numbers.markedRows, [3])
        XCTAssertEqual(editor.textView.text, "a\nb\nc\nd\n")
    }

    /// astra-282: a tap beside a wrapped line's later rows bookmarked the next line.
    func testGutterTapBesideAWrappedLine() throws {
        AppSettings.lineNumbers = true
        let editor = editor("a\n" + String(repeating: "wraps around the view ", count: 30) + "\nc\nd\n" + String(repeating: "e\n", count: 200))
        let window = try XCTUnwrap(editor.view.window)
        let numbers = try XCTUnwrap(gutter(in: editor.view))
        window.layoutIfNeeded()
        editor.layoutGutter()
        let wrapped = try XCTUnwrap(numbers.rows.first { $0.line == 2 }), next = try XCTUnwrap(numbers.rows.first { $0.line == 3 })
        let height = numbers.font.lineHeight
        XCTAssertGreaterThan(next.midY - wrapped.midY, height * 3, "it wraps")
        XCTAssertEqual(numbers.line(at: CGPoint(x: 4, y: next.midY - height * 1.2)), 2)
        XCTAssertEqual(numbers.line(at: CGPoint(x: 4, y: next.midY)), 3)
        // Its number scrolled off the top, its last rows still there.
        editor.textView.setContentOffset(CGPoint(x: 0, y: editor.textView.contentOffset.y + wrapped.midY + height), animated: false)
        window.layoutIfNeeded()
        editor.layoutGutter()
        XCTAssertEqual(numbers.rows.first?.line, 3)
        XCTAssertEqual(numbers.line(at: CGPoint(x: 4, y: 2)), 2)
    }

    func testGutterFollowsDeleteLineOnNextTurn() throws {
        AppSettings.lineNumbers = true
        let editor = editor("a\nb\nc\nd\n")
        let window = try XCTUnwrap(editor.view.window)
        let numbers = try XCTUnwrap(gutter(in: editor.view))
        editor.bookmarks = Bookmarks([1, 3])
        editor.layoutGutter()
        XCTAssertEqual(numbers.markedRows, [2, 4])
        caret(editor, line: 0)
        let scheduled = editor.scheduledGutterLayoutCount
        editor.deleteLine(nil)
        XCTAssertEqual(editor.bookmarks.lines, [0, 2])
        XCTAssertFalse(editor.isApplyingTextEdits)
        // The gutter is laid out on the next main-queue turn, not mid-edit.
        XCTAssertEqual(editor.scheduledGutterLayoutCount, scheduled)
        let laidOut = expectation(description: "next turn")
        DispatchQueue.main.async { laidOut.fulfill() }
        wait(for: [laidOut], timeout: 2)
        XCTAssertGreaterThan(editor.scheduledGutterLayoutCount, scheduled)
        XCTAssertEqual(numbers.bookmarked, [1, 3])
        // Row geometry is not settled on that turn in the test host (the
        // scheduled layout finds no visible range yet); check it separately.
        window.layoutIfNeeded()
        editor.layoutGutter()
        XCTAssertEqual(numbers.markedRows, [1, 3])
    }

    func testEditScrollDefersGutterButUserScrollDoesNot() throws {
        AppSettings.lineNumbers = true
        let editor = editor("a\nb\nc\nd\n")
        let numbers = try XCTUnwrap(gutter(in: editor.view))
        editor.bookmarks = Bookmarks([1])
        // A user scroll lays the gutter out at once.
        editor.scrollViewDidScroll(editor.textView)
        XCTAssertEqual(numbers.markedRows, [2])
        // A scroll during an edit waits for the next turn.
        let scheduled = editor.scheduledGutterLayoutCount
        editor.bookmarks = Bookmarks([2])
        editor.isApplyingTextEdits = true
        editor.scrollViewDidScroll(editor.textView)
        editor.isApplyingTextEdits = false
        XCTAssertEqual(editor.scheduledGutterLayoutCount, scheduled)
        let laidOut = expectation(description: "next turn")
        DispatchQueue.main.async { laidOut.fulfill() }
        wait(for: [laidOut], timeout: 2)
        XCTAssertEqual(editor.scheduledGutterLayoutCount, scheduled + 1)
        XCTAssertEqual(numbers.markedRows, [3])
    }

    func testBookmarksShowGutterWithNumbersOff() throws {
        AppSettings.lineNumbers = false
        let editor = editor("a\nb\nc\n")
        let window = try XCTUnwrap(editor.view.window)
        let numbers = try XCTUnwrap(gutter(in: editor.view))
        window.layoutIfNeeded()
        XCTAssertTrue(numbers.isHidden)
        caret(editor, line: 0)
        editor.toggleBookmarkMenu(nil)
        window.layoutIfNeeded()
        XCTAssertFalse(numbers.isHidden)
        XCTAssertEqual(numbers.markedRows, [1])
        editor.clearBookmarksMenu(nil)
        window.layoutIfNeeded()
        XCTAssertTrue(numbers.isHidden)
    }

    // MARK: Bookmark All Matches, Copy / Delete Bookmarked Lines

    /// Puts the pasteboard back as it was after the test.
    private func keepPasteboard() {
        let previous = UIPasteboard.general.items
        addTeardownBlock { @MainActor in UIPasteboard.general.items = previous }
    }

    /// A Bookmarks submenu item, also inside its inline groups.
    private func nestedMenuItem(_ editor: EditorViewController, _ id: String) throws -> UIAction {
        func actions(_ menu: UIMenu) -> [UIAction] {
            menu.children.flatMap { ($0 as? UIAction).map { [$0] } ?? ($0 as? UIMenu).map(actions) ?? [] }
        }
        return try XCTUnwrap(actions(editor.bookmarksMenu()).first { $0.accessibilityIdentifier == id }, id)
    }

    func testBookmarkAllMatchesWithSelection() {
        let text = "foo 1\nbar\nfoo foo\nfood\nxfoo\nfoo\n"
        let editor = editor(text)
        editor.bookmarks = Bookmarks([1])
        editor.textView.selectedRange = NSRange(location: 0, length: 3)
        editor.bookmarkAllMatchesMenu(nil)
        // Whole words, as Mark All: not "food" or "xfoo"; a line with two
        // matches once; the bookmark that was there stays.
        XCTAssertEqual(editor.bookmarks.lines, [0, 1, 2, 5])
        XCTAssertEqual(editor.textView.text, text)
        XCTAssertEqual(editor.textView.selectedRange, NSRange(location: 0, length: 3))
        XCTAssertFalse(editor.textView.undoManager?.canUndo ?? false)
    }

    func testBookmarkAllMatchesUsesTheWordUnderTheCaret() {
        let editor = editor("alpha\nbeta\nalpha beta\n")
        editor.textView.selectedRange = NSRange(location: 7, length: 0)
        XCTAssertEqual(editor.bookmarkAllMatches(), 2)
        XCTAssertEqual(editor.bookmarks.lines, [1, 2])
    }

    /// astra-213: only the first 100,000 were bookmarked, and nothing said so.
    func testBookmarkAllMatchesSaysWhenThereAreTooMany() {
        let editor = editor(String(repeating: "a\n", count: RegexFind.maxReplacements + 1))
        editor.textView.selectedRange = NSRange(location: 0, length: 1)
        XCTAssertEqual(editor.bookmarkAllMatches(), 0)
        XCTAssertTrue(editor.bookmarks.isEmpty)
        XCTAssertEqual(editor.regexFind.lastMessage?.contains("Too many matches"), true)
    }

    func testBookmarkAllMatchesWithNoMatchChangesNothing() {
        let editor = editor("a b\n\nc\n")
        editor.bookmarks = Bookmarks([2])
        // An empty line: no word under the caret.
        caret(editor, line: 1)
        XCTAssertEqual(editor.bookmarkAllMatches(), 0)
        // A selection Occurrences takes no needle from (it spans lines).
        editor.textView.selectedRange = NSRange(location: 0, length: 5)
        editor.bookmarkAllMatchesMenu(nil)
        XCTAssertEqual(editor.bookmarks.lines, [2])
        XCTAssertEqual(editor.textView.text, "a b\n\nc\n")
    }

    /// astra-749: in a huge file the word under the caret is looked for in the background.
    func testBookmarkAllMatchesInAHugeFileDoesNotHoldUpTheEditor() async {
        let text = String(repeating: "beta gamma delta epsilon\n", count: 45_000) + "alpha\nbeta alpha\n"
        XCTAssertGreaterThan((text as NSString).length, Occurrences.backgroundLength)
        let editor = self.editor(text)
        let at = (text as NSString).range(of: "alpha").location
        editor.textView.selectedRange = NSRange(location: at, length: 5)
        var count: Int?
        editor.bookmarkAllMatchesCommand { count = $0 }
        XCTAssertNil(count, "searched on the main thread")
        for _ in 0..<400 where count == nil { try? await Task.sleep(nanoseconds: 25_000_000) }
        XCTAssertEqual(count, 2)
        XCTAssertEqual(editor.bookmarks.lines, [45_000, 45_001])
    }

    func testBookmarkAllMatchesWorksReadOnly() throws {
        let editor = editor("a\nb\na\n", readOnly: true)
        XCTAssertTrue(editor.canPerformAction(#selector(EditorViewController.bookmarkAllMatchesMenu(_:)), withSender: nil))
        XCTAssertFalse(try nestedMenuItem(editor, "editor.bookmarkAllMatches").attributes.contains(.disabled))
        editor.textView.selectedRange = NSRange(location: 0, length: 1)
        editor.bookmarkAllMatchesMenu(nil)
        XCTAssertEqual(editor.bookmarks.lines, [0, 2])
        XCTAssertEqual(editor.textView.text, "a\nb\na\n")
    }

    // The test host may not read the general pasteboard back ("Operation
    // not authorized"), so these check what is written (bookmarkedLinesText)
    // and that a write happened (changeCount), as InvisiblesTests does.
    func testCopyBookmarkedLinesPutsThemInOrderOnThePasteboard() {
        keepPasteboard()
        let editor = editor("a\nb\nc\nd")
        var count = UIPasteboard.general.changeCount
        XCTAssertNil(editor.bookmarkedLinesText)
        editor.copyBookmarkedLines()
        XCTAssertEqual(UIPasteboard.general.changeCount, count, "no bookmarks: the pasteboard is left alone")
        editor.bookmarks = Bookmarks([3, 0, 2])
        XCTAssertEqual(editor.bookmarkedLinesText, "a\nc\nd\n")
        count = UIPasteboard.general.changeCount
        editor.copyBookmarkedLines()
        XCTAssertGreaterThan(UIPasteboard.general.changeCount, count)
        if let copied = UIPasteboard.general.string { XCTAssertEqual(copied, "a\nc\nd\n") }
        XCTAssertEqual(editor.textView.text, "a\nb\nc\nd")
        XCTAssertEqual(editor.bookmarks.lines, [0, 2, 3])
    }

    func testCopyBookmarkedLinesWorksReadOnly() {
        keepPasteboard()
        let editor = editor("a\nb\nc\n", readOnly: true)
        editor.bookmarks = Bookmarks([1])
        XCTAssertEqual(editor.bookmarkedLinesText, "b\n")
        let count = UIPasteboard.general.changeCount
        editor.copyBookmarkedLines()
        XCTAssertGreaterThan(UIPasteboard.general.changeCount, count)
    }

    // MARK: Bookmark All Matches with the find navigator's search

    func testBookmarkAllMatchesUsesTheFindSearchOverTheSelection() {
        let editor = editor("Foo 1\nbar\nfood\nbaz\n")
        editor.textView.selectedRange = NSRange(location: 6, length: 3) // "bar"
        // Plain text, not case-sensitive, anywhere in a word: lines 0 and 2.
        XCTAssertEqual(editor.bookmarkAllMatches(find: ("foo", FindOptions())), 2)
        XCTAssertEqual(editor.bookmarks.lines, [0, 2])
        // A regular expression.
        XCTAssertEqual(editor.bookmarkAllMatches(find: ("^ba.$", FindOptions(regex: true))), 2)
        XCTAssertEqual(editor.bookmarks.lines, [0, 1, 2, 3])
        XCTAssertEqual(editor.textView.text, "Foo 1\nbar\nfood\nbaz\n")
    }

    func testBookmarkAllMatchesFindSearchFallbacks() {
        let editor = editor("foo\nbar\nfoo\n")
        editor.textView.selectedRange = NSRange(location: 0, length: 3)
        // A valid search that finds nothing: nothing, not the selection.
        XCTAssertEqual(editor.bookmarkAllMatches(find: ("zzz", FindOptions())), 0)
        XCTAssertTrue(editor.bookmarks.isEmpty)
        // Not a valid pattern, or no search: the selection.
        XCTAssertEqual(editor.bookmarkAllMatches(find: ("(", FindOptions(regex: true))), 2)
        XCTAssertEqual(editor.bookmarks.lines, [0, 2])
        editor.clearBookmarks()
        XCTAssertEqual(editor.bookmarkAllMatches(find: nil), 2)
        // The find navigator isn't up: no search of its own.
        XCTAssertNil(editor.findNavigatorSearch)
    }

    func testDeleteBookmarkedLinesIsOneUndoStep() {
        let editor = editor("a\nb\nc\nd\ne\n")
        editor.bookmarks = Bookmarks([1, 3])
        caret(editor, line: 4)
        editor.deleteBookmarkedLines()
        XCTAssertEqual(editor.textView.text, "a\nc\ne\n")
        XCTAssertTrue(editor.bookmarks.isEmpty, "every bookmarked line went")
        editor.textView.undoManager?.undo()
        XCTAssertEqual(editor.textView.text, "a\nb\nc\nd\ne\n")
        XCTAssertEqual(editor.bookmarks.lines, [1, 3])
        XCTAssertFalse(editor.textView.undoManager?.canUndo ?? false, "one undo step")
        editor.textView.undoManager?.redo()
        XCTAssertEqual(editor.textView.text, "a\nc\ne\n")
        XCTAssertTrue(editor.bookmarks.isEmpty)
    }

    func testDeleteBookmarkedLinesKeepsBookmarksOnLinesThatStay() {
        // The last bookmark is on the empty line after the final newline:
        // not a line to delete, so it stays and follows.
        let editor = editor("a\nb\nc\n")
        editor.bookmarks = Bookmarks([0, 3])
        editor.deleteBookmarkedLines()
        XCTAssertEqual(editor.textView.text, "b\nc\n")
        XCTAssertEqual(editor.bookmarks.lines, [2])
        editor.textView.undoManager?.undo()
        XCTAssertEqual(editor.textView.text, "a\nb\nc\n")
        XCTAssertEqual(editor.bookmarks.lines, [0, 3])
    }

    func testDeleteBookmarkedLinesDoesNothingReadOnlyOrWithoutBookmarks() {
        let plain = editor("a\nb\n")
        plain.deleteBookmarkedLines()
        XCTAssertEqual(plain.textView.text, "a\nb\n")
        XCTAssertFalse(plain.textView.undoManager?.canUndo ?? false)
        let locked = editor("a\nb\n", readOnly: true)
        locked.bookmarks = Bookmarks([0])
        locked.deleteBookmarkedLines()
        XCTAssertEqual(locked.textView.text, "a\nb\n")
        XCTAssertEqual(locked.bookmarks.lines, [0])
    }

    func testCopyDeleteMenuOrderAndEnablement() throws {
        let editor = editor("a\nb\nc\n")
        // The Mac's order, Copy / Delete after a separator (an inline group).
        let menu = editor.bookmarksMenu()
        XCTAssertEqual(menu.children.compactMap { ($0 as? UIAction)?.accessibilityIdentifier },
                       ["editor.bookmarkLine", "editor.nextBookmark", "editor.previousBookmark", "editor.bookmarkAllMatches",
                        "editor.clearBookmarks"])
        let group = try XCTUnwrap(menu.children.last as? UIMenu)
        XCTAssertTrue(group.options.contains(.displayInline))
        XCTAssertEqual(group.children.map(\.title), ["Copy Bookmarked Lines", "Delete Bookmarked Lines"])
        XCTAssertEqual(group.children.compactMap { ($0 as? UIAction)?.accessibilityIdentifier },
                       ["editor.copyBookmarkedLines", "editor.deleteBookmarkedLines"])
        XCTAssertEqual(try nestedMenuItem(editor, "editor.bookmarkAllMatches").title, "Bookmark All Matches")
        XCTAssertFalse(try nestedMenuItem(editor, "editor.bookmarkAllMatches").attributes.contains(.disabled))
        // No bookmarks: both off.
        XCTAssertTrue(try nestedMenuItem(editor, "editor.copyBookmarkedLines").attributes.contains(.disabled))
        XCTAssertTrue(try nestedMenuItem(editor, "editor.deleteBookmarkedLines").attributes.contains(.disabled))
        editor.bookmarks = Bookmarks([1])
        XCTAssertFalse(try nestedMenuItem(editor, "editor.copyBookmarkedLines").attributes.contains(.disabled))
        XCTAssertFalse(try nestedMenuItem(editor, "editor.deleteBookmarkedLines").attributes.contains(.disabled))

        // Read-only: Copy stays, Delete is off, with or without bookmarks.
        let locked = self.editor("a\nb\nc\n", readOnly: true)
        XCTAssertTrue(try nestedMenuItem(locked, "editor.copyBookmarkedLines").attributes.contains(.disabled))
        XCTAssertTrue(try nestedMenuItem(locked, "editor.deleteBookmarkedLines").attributes.contains(.disabled))
        locked.bookmarks = Bookmarks([1])
        XCTAssertFalse(try nestedMenuItem(locked, "editor.copyBookmarkedLines").attributes.contains(.disabled))
        XCTAssertTrue(try nestedMenuItem(locked, "editor.deleteBookmarkedLines").attributes.contains(.disabled))
    }

    func testMenuItemsPerform() throws {
        keepPasteboard()
        let editor = editor("a\nb\na\n")
        editor.textView.selectedRange = NSRange(location: 0, length: 1)
        try nestedMenuItem(editor, "editor.bookmarkAllMatches").performWithSender(nil, target: nil)
        XCTAssertEqual(editor.bookmarks.lines, [0, 2])
        let count = UIPasteboard.general.changeCount
        try nestedMenuItem(editor, "editor.copyBookmarkedLines").performWithSender(nil, target: nil)
        XCTAssertGreaterThan(UIPasteboard.general.changeCount, count)
        try nestedMenuItem(editor, "editor.deleteBookmarkedLines").performWithSender(nil, target: nil)
        XCTAssertEqual(editor.textView.text, "b\n")
        XCTAssertTrue(editor.bookmarks.isEmpty)
    }

    // MARK: Round 2: line endings, the background search, the menu bar

    /// An editor on `bytes` as read from disk (so the document keeps its mixed endings).
    private func editor(bytes: String) throws -> EditorViewController {
        let doc = TextDocument(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".swift"))
        try doc.load(fromContents: Data(bytes.utf8), ofType: nil)
        doc.language.choose(.swift)
        let editor = EditorViewController(document: doc, readModeOnOpen: false)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1024, height: 768))
        window.rootViewController = UINavigationController(rootViewController: editor)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        windows.append(window)
        return editor
    }

    /// The bytes a save would write.
    private func saved(_ editor: EditorViewController) throws -> String {
        String(decoding: try editor.document.serialized(editor.textView.textStorage.string), as: UTF8.self)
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

    /// The find navigator, up, with its session.
    private func findSession(_ editor: EditorViewController) async throws -> UIFindSession {
        let previous = AppSettings.defaults.object(forKey: AppSettings.Key.findRegex)
        addTeardownBlock { @MainActor in
            if let previous { AppSettings.defaults.set(previous, forKey: AppSettings.Key.findRegex) }
            else { AppSettings.defaults.removeObject(forKey: AppSettings.Key.findRegex) }
        }
        editor.regexFind.setEnabled(true)
        let interaction = try XCTUnwrap(editor.textView.findInteraction)
        interaction.presentFindNavigator(showingReplace: false)
        let visible = try await until { interaction.isFindNavigatorVisible && interaction.activeFindSession != nil }
        XCTAssertTrue(visible, "the find navigator is up")
        return try XCTUnwrap(interaction.activeFindSession)
    }

    /// astra-568: the heading below the paragraph was saved with LF.
    func testReflowLeavesOtherLinesTheirLineEndings() throws {
        let original = "one\ntwo\n# Keep\r\n"
        let editor = try editor(bytes: original)
        editor.textView.selectedRange = NSRange(location: 1, length: 0)
        editor.applyTextTool(.reflowParagraph)
        XCTAssertEqual(editor.textView.text, "one two\n# Keep\n")
        XCTAssertEqual(try saved(editor), "one two\n# Keep\r\n")
        editor.textView.undoManager?.undo()
        XCTAssertEqual(try saved(editor), original)
    }

    func testDeleteBookmarkedLinesLeavesOtherLinesTheirLineEndings() throws {
        let original = "a\nb\nc\r\nd\ne\n"
        let editor = try editor(bytes: original)
        XCTAssertTrue(editor.document.mixedLineEndings)
        XCTAssertEqual(try saved(editor), original)
        editor.bookmarks = Bookmarks([1, 3])
        editor.deleteBookmarkedLines()
        XCTAssertEqual(editor.textView.text, "a\nc\ne\n")
        XCTAssertEqual(try saved(editor), "a\nc\r\ne\n", "c keeps its CRLF")
        XCTAssertTrue(editor.bookmarks.isEmpty)
        editor.textView.undoManager?.undo()
        XCTAssertEqual(try saved(editor), original)
        XCTAssertEqual(editor.bookmarks.lines, [1, 3])
        XCTAssertFalse(editor.textView.undoManager?.canUndo ?? false, "one undo step")
        editor.textView.undoManager?.redo()
        XCTAssertEqual(try saved(editor), "a\nc\r\ne\n")
        XCTAssertTrue(editor.bookmarks.isEmpty)
        editor.textView.undoManager?.undo()
        XCTAssertEqual(try saved(editor), original)
    }

    func testDeleteBookmarkedLinesPutsDeletedLineEndingsBackOnUndo() throws {
        // The deleted lines are the CRLF ones; the last has no newline, so
        // the line before it gives up its own.
        let original = "a\nb\r\nc\nd\r\ne"
        let editor = try editor(bytes: original)
        editor.bookmarks = Bookmarks([1, 4])
        editor.deleteBookmarkedLines()
        XCTAssertEqual(try saved(editor), "a\nc\nd")
        editor.textView.undoManager?.undo()
        XCTAssertEqual(try saved(editor), original)
        XCTAssertEqual(editor.bookmarks.lines, [1, 4])
        editor.textView.undoManager?.redo()
        XCTAssertEqual(try saved(editor), "a\nc\nd")
        editor.textView.undoManager?.undo()
        XCTAssertEqual(try saved(editor), original)
    }

    func testDeleteBookmarkedLinesMatchesLineFilterAtTheEdges() {
        // Runs of lines, the first line, the last line with and without a
        // newline, an empty line kept before a deleted last one, every line.
        let cases: [(String, [Int])] = [
            ("a\nb\nc\nd\ne\n", [0, 1, 3]), ("a\nb\nc", [2]), ("a\nb\nc", [0, 2]), ("a\nb\n\nc", [1, 3]),
            ("a\nb\nc", [0, 1, 2]), ("a\nb\nc\n", [0, 1, 2]), ("a", [0]), ("a\n\n\nb\n", [1, 2]), ("a\nb\nc\n", [2, 3]),
        ]
        for (text, lines) in cases {
            let editor = editor(text)
            editor.bookmarks = Bookmarks(lines)
            let marked = Set(lines)
            let expected = LineFilter.removing(in: text as NSString, where: { line, _ in marked.contains(line) })
            let ns = NSMutableString(string: text)
            if let edit = expected?.edit { ns.replaceCharacters(in: edit.range, with: edit.replacement) }
            editor.deleteBookmarkedLines()
            XCTAssertEqual(editor.textView.text, ns as String, "\(text.debugDescription) \(lines)")
            XCTAssertEqual(editor.textView.selectedRange, expected?.edit.selection, "\(text.debugDescription) \(lines)")
            editor.textView.undoManager?.undo()
            XCTAssertEqual(editor.textView.text, text, "\(text.debugDescription) \(lines)")
            XCTAssertEqual(editor.bookmarks.lines, lines, "\(text.debugDescription) \(lines)")
            editor.textView.undoManager?.redo()
            XCTAssertEqual(editor.textView.text, ns as String, "\(text.debugDescription) \(lines)")
        }
    }

    func testNoOpsSayWhy() {
        let editor = editor("a b\n\nc\n")
        var said: [String] = []
        editor.announceAccessibility = { said.append($0) }
        // No word under the caret: nothing to bookmark.
        caret(editor, line: 1)
        editor.bookmarkAllMatchesMenu(nil)
        XCTAssertEqual(said, ["No matches to bookmark."])
        XCTAssertTrue(editor.bookmarks.isEmpty)
        // A search that finds nothing.
        XCTAssertEqual(editor.bookmarkAllMatches(find: ("zzz", FindOptions())), 0)
        XCTAssertEqual(said, ["No matches to bookmark.", "No matches to bookmark."])
        // Only the empty line after the final newline is bookmarked: Delete is on, and has nothing to delete.
        editor.bookmarks = Bookmarks([3])
        XCTAssertTrue(editor.canDeleteBookmarkedLines)
        editor.deleteBookmarkedLines()
        XCTAssertEqual(said.last, "No bookmarked lines to delete.")
        XCTAssertEqual(said.count, 3)
        XCTAssertEqual(editor.textView.text, "a b\n\nc\n")
        XCTAssertEqual(editor.bookmarks.lines, [3])
        XCTAssertFalse(editor.textView.undoManager?.canUndo ?? false)
        // Something to do: nothing said.
        editor.textView.selectedRange = NSRange(location: 0, length: 1)
        editor.bookmarkAllMatchesMenu(nil)
        editor.deleteBookmarkedLines()
        XCTAssertEqual(editor.textView.text, "\nc\n")
        XCTAssertEqual(said.count, 3)
    }

    /// The UI tests' ⌃⌥⇧⌘M and ⌃⌥⇧⌘X: only in a test build launched with
    /// the argument, hidden, and with the menu bar's own actions.
    func testUITestBookmarkKeysOnlyInATestLaunch() {
        let argument = MenuBar.uiTestBookmarkKeysArgument
        XCTAssertTrue(MenuBar.uiTestBookmarkKeys(arguments: [], enabled: true).isEmpty)
        XCTAssertTrue(MenuBar.uiTestBookmarkKeys(arguments: [argument], enabled: false).isEmpty)
        let keys = MenuBar.uiTestBookmarkKeys(arguments: [argument], enabled: true)
        XCTAssertEqual(keys.map(\.action), [#selector(EditorViewController.bookmarkAllMatchesMenu(_:)),
                                            #selector(EditorViewController.clearBookmarksMenu(_:))])
        XCTAssertEqual(keys.map(\.input), [MenuBar.uiTestBookmarkAllMatchesInput, MenuBar.uiTestClearBookmarksInput])
        for key in keys {
            XCTAssertEqual(key.modifierFlags, [.control, .alternate, .shift, .command])
            XCTAssertTrue(key.attributes.contains(.hidden))
            XCTAssertNotNil(key.propertyList, "the same action and property list as the menu bar's command")
        }
    }

    /// Bookmark All Matches stays on while another text input has the
    /// keyboard; Clear Bookmarks, a document mutation, goes off. A plain
    /// field stands in for Find's.
    func testBookmarkAllMatchesStaysEnabledWhileAnotherTextInputHasFocus() throws {
        let editor = editor("foo\nbar\n")
        let window = try XCTUnwrap(editor.view.window)
        let bookmarkAll = #selector(EditorViewController.bookmarkAllMatchesMenu(_:))
        let clear = #selector(EditorViewController.clearBookmarksMenu(_:))
        XCTAssertFalse(EditorViewController.documentMutationActions.contains(bookmarkAll))
        editor.bookmarks = Bookmarks([1])
        XCTAssertTrue(editor.canPerformAction(clear, withSender: nil))

        let field = UITextField(frame: CGRect(x: 0, y: 0, width: 100, height: 30))
        window.addSubview(field)
        defer {
            field.resignFirstResponder()
            field.removeFromSuperview()
        }
        XCTAssertTrue(field.becomeFirstResponder(), "the other field didn't take first responder")
        XCTAssertTrue(editor.otherTextInputHasFocus, "no other text input has focus")
        XCTAssertTrue(editor.canPerformAction(bookmarkAll, withSender: nil))
        XCTAssertFalse(editor.canPerformAction(clear, withSender: nil), "the focus policy isn't in effect")
    }

    func testBookmarkAllMatchesSearchesThroughTheLiveFindNavigator() async throws {
        let text = "Foo 1\nbar\nfood\nbaz\n"
        let editor = editor(text)
        var said: [String] = []
        editor.announceAccessibility = { said.append($0) }
        XCTAssertNil(editor.findNavigatorSearch)
        let session = try await findSession(editor)
        session.performSearch(query: "foo", options: BookmarkFindOptions())
        let searched = try await until { session.resultCount == 2 }
        XCTAssertTrue(searched, "saw \(session.resultCount) results")
        // The navigator's own search, as RegexFind keeps it.
        XCTAssertEqual(editor.regexFind.currentSearch?.query, "foo")
        XCTAssertEqual(editor.findNavigatorSearch?.query, "foo")
        XCTAssertEqual(editor.findNavigatorSearch?.options.regex, true)
        XCTAssertEqual(editor.findNavigatorSearch?.options.caseSensitive, false)
        // The selection is something else: the search wins.
        editor.textView.selectedRange = NSRange(location: 6, length: 3) // "bar"
        editor.bookmarkAllMatchesMenu(nil)
        XCTAssertTrue(editor.bookmarks.isEmpty, "the search runs off the main thread: nothing yet")
        let done = try await until { !editor.bookmarks.isEmpty }
        XCTAssertTrue(done, "said \(said), search \(String(describing: editor.findNavigatorSearch)), status \(editor.regexFind.status)")
        XCTAssertEqual(editor.bookmarks.lines, [0, 2])
        XCTAssertEqual(editor.textView.text, text)
        // A regular expression, from the ••• menu's item.
        session.performSearch(query: "^ba.$", options: BookmarkFindOptions())
        let again = try await until { session.resultCount == 2 && editor.regexFind.currentSearch?.query == "^ba.$" }
        XCTAssertTrue(again)
        try nestedMenuItem(editor, "editor.bookmarkAllMatches").performWithSender(nil, target: nil)
        let all = try await until { editor.bookmarks.lines == [0, 1, 2, 3] }
        XCTAssertTrue(all, "saw \(editor.bookmarks.lines)")
        // Regex off: the same text is searched for literally.
        editor.clearBookmarks()
        editor.regexFind.setEnabled(false)
        XCTAssertEqual(editor.findNavigatorSearch?.options.regex, false)
        var count: Int?
        editor.bookmarkAllMatchesCommand { count = $0 }
        let literal = try await until { count != nil }
        XCTAssertTrue(literal)
        XCTAssertEqual(count, 0)
        XCTAssertTrue(editor.bookmarks.isEmpty)
        // The navigator goes: the selection again.
        editor.textView.findInteraction?.dismissFindNavigator()
        let gone = try await until { editor.findNavigatorSearch == nil }
        XCTAssertTrue(gone)
        editor.textView.selectedRange = NSRange(location: 6, length: 3)
        editor.bookmarkAllMatchesMenu(nil)
        XCTAssertEqual(editor.bookmarks.lines, [1])
    }

    func testBookmarkAllMatchesGivesUpOnARunawayExpression() async throws {
        // ^(a+)+$ against a long near-match backtracks without end.
        let text = "x\n" + String(repeating: "a", count: 40) + "!\n"
        let editor = editor(text)
        editor.regexFind.timeLimitOverride = 0.2
        var said: [String] = []
        editor.announceAccessibility = { said.append($0) }
        let session = try await findSession(editor)
        session.performSearch(query: "^(a+)+$", options: BookmarkFindOptions())
        let live = try await until(30) { editor.regexFind.status == .timedOut }
        XCTAssertTrue(live)
        XCTAssertEqual(editor.findNavigatorSearch?.query, "^(a+)+$")
        let before = said.count
        var count: Int?
        var completed = false
        // Holds the search until the checks below are done. The timeout only
        // frees a command that waits for the search, which then fails them.
        let release = DispatchSemaphore(value: 0)
        defer {
            editor.regexFind.bookmarkSearchGate = nil
            release.signal()
        }
        editor.regexFind.bookmarkSearchGate = { _ = release.wait(timeout: .now() + 30) }
        editor.bookmarkAllMatchesCommand {
            completed = true
            count = $0
        }
        // No tight wall-clock bound (a loaded runner can stall the main
        // thread). The completion comes on the main thread, which this test
        // has not given up yet, so these two catch a completion run inline.
        XCTAssertNil(count, "the search runs off the main thread")
        XCTAssertFalse(completed, "the command returns without waiting for the search")
        // A command that waited would find the search itself finished.
        XCTAssertTrue(editor.regexFind.bookmarkSearchPending, "the command returns while the search is still pending")
        editor.regexFind.bookmarkSearchGate = nil
        release.signal()
        let done = try await until(30) { count != nil }
        XCTAssertTrue(done)
        XCTAssertEqual(count, 0)
        XCTAssertTrue(editor.bookmarks.isEmpty)
        XCTAssertEqual(Array(said.dropFirst(before)), ["The search took too long. Try a simpler expression."])
        XCTAssertEqual(editor.regexFind.lastMessage, "The search took too long. Try a simpler expression.")
        // The one that searches before it returns is bounded too.
        XCTAssertEqual(editor.bookmarkAllMatches(), 0)
        XCTAssertTrue(editor.bookmarks.isEmpty)
        XCTAssertEqual(said.last, "The search took too long. Try a simpler expression.")
        XCTAssertEqual(said.count, before + 2)
    }

    func testBookmarkAllMatchesSaysTooManyMatches() async throws {
        let editor = editor(String(repeating: "a\n", count: RegexFind.maxReplacements + 1))
        editor.regexFind.timeLimitOverride = 60
        let session = try await findSession(editor)
        session.performSearch(query: "a", options: BookmarkFindOptions())
        let live = try await until(60) { editor.regexFind.status == .tooManyMatches }
        XCTAssertTrue(live)
        var count: Int?
        editor.bookmarkAllMatchesCommand { count = $0 }
        let done = try await until(60) { count != nil }
        XCTAssertTrue(done)
        XCTAssertEqual(count, 0)
        XCTAssertTrue(editor.bookmarks.isEmpty)
        XCTAssertEqual(editor.regexFind.lastMessage, String(localized: "Too many matches (\(RegexFind.maxReplacements)+). Narrow the pattern."))
    }

    func testBookmarkAllMatchesBookmarksNothingIfTheTextChangedMeanwhile() async throws {
        let editor = editor("foo\nbar\nfoo\n")
        var said: [String] = []
        editor.announceAccessibility = { said.append($0) }
        let session = try await findSession(editor)
        session.performSearch(query: "foo", options: BookmarkFindOptions())
        let searched = try await until { session.resultCount == 2 }
        XCTAssertTrue(searched)
        var count: Int?
        editor.bookmarkAllMatchesCommand { count = $0 }
        // Before the search comes back: its ranges are no longer this text's.
        editor.textView.textStorage.replaceCharacters(in: NSRange(location: 0, length: 0), with: "x\n")
        let done = try await until { count != nil }
        XCTAssertTrue(done)
        XCTAssertEqual(count, 0)
        XCTAssertTrue(editor.bookmarks.isEmpty)
        XCTAssertEqual(said.last, "The text changed during the search, so nothing was bookmarked.")
        // Asked again, on the text as it is now.
        count = nil
        editor.bookmarkAllMatchesCommand { count = $0 }
        let again = try await until { count != nil }
        XCTAssertTrue(again)
        XCTAssertEqual(count, 2)
        XCTAssertEqual(editor.bookmarks.lines, [1, 3])
    }

    func testBookmarkAllMatchesRejectsCanonicallyEquivalentTextWithDifferentUTF16Offsets() async throws {
        let text = "e\u{301}e\u{301}\nx\ny\n"
        let editor = editor(text)
        let session = try await findSession(editor)
        session.performSearch(query: "x", options: BookmarkFindOptions())
        let searched = try await until { session.resultCount == 1 }
        XCTAssertTrue(searched)

        var count: Int?
        editor.bookmarkAllMatchesCommand { count = $0 }
        XCTAssertNil(count, "The bookmark search should still be pending.")
        editor.textView.textStorage.replaceCharacters(in: NSRange(location: 0, length: 4), with: "éé")
        let liveText = editor.textView.textStorage.string
        XCTAssertEqual(liveText, text)
        XCTAssertFalse(liveText.utf16.elementsEqual(text.utf16))

        let done = try await until { count != nil }
        XCTAssertTrue(done)
        XCTAssertEqual(count, 0)
        XCTAssertTrue(editor.bookmarks.isEmpty)
    }

    func testClearBookmarksCancelsPendingBookmarkAllMatches() async throws {
        let editor = editor("foo\nbar\nbar\n")
        editor.bookmarks = Bookmarks([2])
        let session = try await findSession(editor)
        session.performSearch(query: "foo", options: BookmarkFindOptions())
        let searched = try await until { session.resultCount == 1 }
        XCTAssertTrue(searched)

        var count: Int?
        editor.bookmarkAllMatchesCommand { count = $0 }
        XCTAssertNil(count, "The bookmark search should still be pending.")
        XCTAssertEqual(editor.bookmarks.lines, [2])
        editor.clearBookmarksMenu(nil)
        XCTAssertTrue(editor.bookmarks.isEmpty)

        // The next live search runs on the same serial queue, after the bookmark search.
        session.performSearch(query: "bar", options: BookmarkFindOptions())
        let searchedAgain = try await until { session.resultCount == 2 }
        XCTAssertTrue(searchedAgain)
        XCTAssertNil(count)
        XCTAssertTrue(editor.bookmarks.isEmpty)
    }

    // MARK: The menu bar's Text › Bookmarks

    func testMenuBarBookmarksEndWithCopyAndDeleteAsOnTheMac() throws {
        let text = try XCTUnwrap(MenuBar.insertions(hasFind: true, hasSpelling: true).map(\.menu).first { $0.title == "Text" })
        let menu = try XCTUnwrap(text.children.compactMap { $0 as? UIMenu }.first { $0.title == "Bookmarks" })
        XCTAssertEqual(menu.children.compactMap { ($0 as? UICommand)?.title },
                       ["Bookmark Line", "Next Bookmark", "Previous Bookmark", "Bookmark All Matches", "Clear Bookmarks"])
        // After a separator (an inline group), in the Mac's order, with no shortcuts.
        XCTAssertEqual(menu.children.count, 6)
        let group = try XCTUnwrap(menu.children.last as? UIMenu)
        XCTAssertTrue(group.options.contains(.displayInline))
        let commands = try group.children.map { try XCTUnwrap($0 as? UICommand) }
        XCTAssertEqual(commands.map(\.title), ["Copy Bookmarked Lines", "Delete Bookmarked Lines"])
        XCTAssertEqual(commands.map(\.action), [#selector(EditorViewController.copyBookmarkedLinesMenu(_:)),
                                                #selector(EditorViewController.deleteBookmarkedLinesMenu(_:))])
        XCTAssertTrue(commands.allSatisfy { !($0 is UIKeyCommand) })
    }

    func testMenuBarCopyAndDeleteValidationAndActions() {
        keepPasteboard()
        let copy = #selector(EditorViewController.copyBookmarkedLinesMenu(_:))
        let delete = #selector(EditorViewController.deleteBookmarkedLinesMenu(_:))
        let editor = editor("a\nb\nc\n")
        // No bookmarks: both off.
        XCTAssertFalse(editor.canPerformAction(copy, withSender: nil))
        XCTAssertFalse(editor.canPerformAction(delete, withSender: nil))
        editor.bookmarks = Bookmarks([1])
        XCTAssertTrue(editor.canPerformAction(copy, withSender: nil))
        XCTAssertTrue(editor.canPerformAction(delete, withSender: nil))
        let count = UIPasteboard.general.changeCount
        editor.copyBookmarkedLinesMenu(nil)
        XCTAssertGreaterThan(UIPasteboard.general.changeCount, count)
        XCTAssertEqual(editor.textView.text, "a\nb\nc\n")
        editor.deleteBookmarkedLinesMenu(nil)
        XCTAssertEqual(editor.textView.text, "a\nc\n")
        XCTAssertTrue(editor.bookmarks.isEmpty)
        XCTAssertFalse(editor.canPerformAction(copy, withSender: nil))
        XCTAssertFalse(editor.canPerformAction(delete, withSender: nil))

        // Read-only: Copy stays (with bookmarks), Delete is off.
        let locked = self.editor("a\nb\nc\n", readOnly: true)
        XCTAssertFalse(locked.canPerformAction(copy, withSender: nil))
        XCTAssertFalse(locked.canPerformAction(delete, withSender: nil))
        locked.bookmarks = Bookmarks([1])
        XCTAssertTrue(locked.canPerformAction(copy, withSender: nil))
        XCTAssertFalse(locked.canPerformAction(delete, withSender: nil))
        let lockedCount = UIPasteboard.general.changeCount
        locked.copyBookmarkedLinesMenu(nil)
        XCTAssertGreaterThan(UIPasteboard.general.changeCount, lockedCount)
        locked.deleteBookmarkedLinesMenu(nil)
        XCTAssertEqual(locked.textView.text, "a\nb\nc\n")
        XCTAssertEqual(locked.bookmarks.lines, [1])
    }
}

@MainActor
private final class BookmarkFindOptions: UITextSearchOptions {
    override var stringCompareOptions: NSString.CompareOptions { [.caseInsensitive] }
    override var wordMatchMethod: UITextSearchOptions.WordMatchMethod { .contains }
}
