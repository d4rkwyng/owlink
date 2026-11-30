import XCTest

/// Bookmark All Matches and Clear Bookmarks while the real find navigator's
/// field has the keyboard (iOS parity #41). The Mac's policy: Bookmark All
/// Matches stays on and uses the live search; Clear Bookmarks, a document
/// mutation, is off.
///
/// How enablement is observed: by the menu bar's own key commands, ⌥⌘F2
/// (Bookmark All Matches) and ⇧⌘F2 (Clear Bookmarks). UIKit runs a key
/// command only if the responder chain says it can perform it, and sending
/// one opens nothing, so Find keeps the keyboard (checked before and after
/// each). The ••• menu can't answer this: its Bookmarks items don't ask
/// `canPerformAction`, and opening it may take the keyboard from Find. It is
/// used only to make the first bookmark and, once every command under test
/// has been sent, to read which lines are bookmarked: Delete Bookmarked
/// Lines takes exactly those out of the text.
///
/// A command that does nothing proves something only if its key arrives:
/// - ⇧⌘F2 clears the bookmarks while the text has the keyboard, and
/// - after each ⇧⌘F2 sent to Find, ⌥⌘F2, an F2 chord too, runs from the
///   same focused field.
///
/// iPad only, like the other tests of the menu bar's keys.
extension OwlinkUITests {
    private static let findQuery = "hoot"

    /// Query with matches: ⌥⌘F2 bookmarks every line the live search
    /// matches, beside the bookmark there was. (Without that search it would
    /// take the word under the caret, on the first line only.)
    func testBookmarkAllMatchesStaysEnabledWhileFindHasFocus() throws {
        let (app, tv, field, text) = try openFindWithOneBookmark()
        typeFindQuery(app, field, tv)

        sendBookmarkAllMatches(app, field, tv)

        XCTAssertEqual(tv.value as? String, text, "the text changed while Find had the keyboard")
        let left = try deleteBookmarkedLines(app, tv, before: text)
        let (first, matches) = try bookmarkedAndMatchingLines(text)
        XCTAssertTrue(matches.allSatisfy { !left.contains($0) },
                      "Bookmark All Matches (⌥⌘F2) didn't bookmark the live search's lines while Find had the keyboard. Left:\n\(left.joined(separator: "\n"))")
        XCTAssertEqual(left, lines(of: text, without: matches + [first]),
                       "not exactly the first bookmark and the search's lines were bookmarked")
    }

    /// Query with matches: ⇧⌘F2 leaves the bookmark where it is.
    func testClearBookmarksDisabledWhileFindWithAQueryHasFocus() throws {
        let (app, tv, field, text) = try openFindWithOneBookmark()
        typeFindQuery(app, field, tv)

        sendClearBookmarks(app, field, tv)

        // The same field takes an F2 chord: ⇧⌘F2 wasn't just dropped.
        sendBookmarkAllMatches(app, field, tv)
        try assertFirstBookmarkSurvived(app, tv, text, "with a query in Find")
    }

    /// Nothing in the Find field, as first shown and again after its query
    /// is deleted: ⇧⌘F2 leaves the bookmark where it is.
    func testClearBookmarksDisabledWhileEmptyOrClearedFindHasFocus() throws {
        let (app, tv, field, text) = try openFindWithOneBookmark()

        // Empty (whatever the system may have put there taken out first).
        emptyFindField(app, field, tv)
        sendClearBookmarks(app, field, tv)

        // Cleared: a query typed, then deleted.
        typeFindQuery(app, field, tv)
        emptyFindField(app, field, tv)
        sendClearBookmarks(app, field, tv)

        // The same field takes an F2 chord: ⇧⌘F2 wasn't just dropped.
        typeFindQuery(app, field, tv)
        sendBookmarkAllMatches(app, field, tv)
        try assertFirstBookmarkSurvived(app, tv, text, "with Find's field empty or cleared")
    }

    // MARK: Setup

    /// sample.swift with its first line bookmarked and the system find
    /// navigator up, its field first responder. On the way, ⇧⌘F2 is shown
    /// to clear the bookmarks while the text has the keyboard.
    private func openFindWithOneBookmark() throws -> (XCUIApplication, XCUIElement, XCUIElement, String) {
        guard device == "ipad" else { throw XCTSkip("the menu bar's keys: iPad") }
        let app = launch("sample.swift", fresh: true)
        let tv = editor(app)
        sleep(2) // the simulator hands synthesized keys to the app once it has settled
        XCTAssertFalse(app.alerts.firstMatch.exists,
                       "setup: an alert is over the editor: \(app.alerts.firstMatch.exists ? app.alerts.firstMatch.label : "")")
        beginEditing(app)
        let text = try XCTUnwrap(tv.value as? String)
        _ = try bookmarkedAndMatchingLines(text)
        primeHardwareKeyboard(app)

        // Positive control: ⇧⌘F2 does clear, with the text focused.
        bookmarkFirstLine(app, tv)
        assertHasBookmarks(app, true, "setup: Bookmark Line made no bookmark")
        focusTextAtStart(app, tv)
        app.typeKey(XCUIKeyboardKey.F2.rawValue, modifierFlags: [.command, .shift])
        sleep(1)
        assertHasBookmarks(app, false, "setup: ⇧⌘F2 didn't clear the bookmarks with the text focused, so it can't show Clear is off in Find")

        // The bookmark Clear would otherwise be on for.
        bookmarkFirstLine(app, tv)
        assertHasBookmarks(app, true, "setup: Bookmark Line made no bookmark the second time")
        focusTextAtStart(app, tv)

        app.typeKey("f", modifierFlags: .command)
        let field = findField(app)
        XCTAssertTrue(field.waitForExistence(timeout: 5), "setup: the find navigator didn't open")
        // ⌘F usually gives the field the keyboard; if not, a tap.
        if !waitForKeyboardFocus(field, timeout: 2) { field.tap() }
        XCTAssertTrue(waitForKeyboardFocus(field, timeout: 5), "setup: the Find field didn't take first responder")
        assertFindHasFocus(field, tv, "setup")
        return (app, tv, field, text)
    }

    /// Gives the text the keyboard, the caret at its start (the first line).
    private func focusTextAtStart(_ app: XCUIApplication, _ tv: XCUIElement,
                                  file: StaticString = #filePath, line: UInt = #line) {
        if !hasKeyboardFocus(tv) { tapText(tv) }
        XCTAssertTrue(waitForKeyboardFocus(tv, timeout: 5), "setup: the text didn't take the keyboard", file: file, line: line)
        app.typeKey(XCUIKeyboardKey.upArrow.rawValue, modifierFlags: .command)
        sleep(1)
    }

    private func openBookmarksMenu(_ app: XCUIApplication) {
        openMore(app)
        openSubmenu(app, "More")
        scrolledMenuItem(app, "Bookmarks").tap()
        sleep(1) // the submenu's animation
    }

    private func bookmarkFirstLine(_ app: XCUIApplication, _ tv: XCUIElement) {
        focusTextAtStart(app, tv)
        openBookmarksMenu(app)
        let item = scrolledMenuItem(app, "editor.bookmarkLine")
        XCTAssertEqual(item.label, "Bookmark Line", "setup: the caret's line is bookmarked already")
        item.tap()
        sleep(1) // the menu's closing
    }

    /// Clear Bookmarks in the ••• menu is on exactly when there are
    /// bookmarks. For use while the text, not Find, is being driven.
    private func assertHasBookmarks(_ app: XCUIApplication, _ want: Bool, _ message: String,
                                    file: StaticString = #filePath, line: UInt = #line) {
        openBookmarksMenu(app)
        let clear = scrolledMenuItem(app, "editor.clearBookmarks", file: file, line: line)
        XCTAssertEqual(clear.isEnabled, want, message, file: file, line: line)
        // Beside the menu, left of the text (the window's foot may be the keyboard).
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.4)).tap()
        XCTAssertTrue(clear.waitForNonExistence(timeout: 3), "setup: the Bookmarks menu didn't close", file: file, line: line)
        sleep(1)
    }

    // MARK: Focus and the Find field

    private func hasKeyboardFocus(_ element: XCUIElement) -> Bool {
        element.exists && (element.value(forKey: "hasKeyboardFocus") as? Bool ?? false)
    }

    private func waitForKeyboardFocus(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
        let focused = XCTNSPredicateExpectation(predicate: NSPredicate { [self] _, _ in hasKeyboardFocus(element) }, object: nil)
        return XCTWaiter().wait(for: [focused], timeout: timeout) == .completed
    }

    private func assertFindHasFocus(_ field: XCUIElement, _ tv: XCUIElement, _ state: String,
                                    file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(hasKeyboardFocus(field), "\(state): the Find field isn't first responder", file: file, line: line)
        XCTAssertFalse(hasKeyboardFocus(tv), "\(state): the text has the keyboard, not Find", file: file, line: line)
    }

    private func findFieldIsEmpty(_ field: XCUIElement) -> Bool {
        let value = field.value as? String ?? ""
        return value.isEmpty || value == field.placeholderValue
    }

    /// Types the query into the focused field (no tap: app-level typing goes
    /// to whatever has the keyboard) and waits for the navigator's count.
    private func typeFindQuery(_ app: XCUIApplication, _ field: XCUIElement, _ tv: XCUIElement,
                               file: StaticString = #filePath, line: UInt = #line) {
        assertFindHasFocus(field, tv, "before typing the query", file: file, line: line)
        if !findFieldIsEmpty(field) { emptyFindField(app, field, tv, file: file, line: line) }
        app.typeText(Self.findQuery)
        XCTAssertEqual(field.value as? String, Self.findQuery, "the query isn't in the Find field", file: file, line: line)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'of'")).firstMatch.waitForExistence(timeout: 5),
                      "the find navigator showed no match count", file: file, line: line)
        sleep(1) // the search
        assertFindHasFocus(field, tv, "after typing the query", file: file, line: line)
    }

    /// Deletes what the focused field holds, by the keyboard.
    private func emptyFindField(_ app: XCUIApplication, _ field: XCUIElement, _ tv: XCUIElement,
                                file: StaticString = #filePath, line: UInt = #line) {
        assertFindHasFocus(field, tv, "before emptying Find", file: file, line: line)
        if !findFieldIsEmpty(field) {
            let count = (field.value as? String ?? "").count
            app.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: count))
        }
        XCTAssertTrue(findFieldIsEmpty(field), "the Find field isn't empty: \(String(describing: field.value))", file: file, line: line)
        sleep(1)
        assertFindHasFocus(field, tv, "after emptying Find", file: file, line: line)
    }

    // MARK: The commands under test

    private func sendFromFind(_ app: XCUIApplication, _ field: XCUIElement, _ tv: XCUIElement,
                              _ modifiers: XCUIElement.KeyModifierFlags, _ command: String,
                              file: StaticString, line: UInt) {
        assertFindHasFocus(field, tv, "before \(command)", file: file, line: line)
        app.typeKey(XCUIKeyboardKey.F2.rawValue, modifierFlags: modifiers)
        sleep(2) // the command, and Bookmark All Matches' background search
        assertFindHasFocus(field, tv, "after \(command)", file: file, line: line)
    }

    private func sendBookmarkAllMatches(_ app: XCUIApplication, _ field: XCUIElement, _ tv: XCUIElement,
                                        file: StaticString = #filePath, line: UInt = #line) {
        sendFromFind(app, field, tv, [.command, .option], "⌥⌘F2", file: file, line: line)
    }

    private func sendClearBookmarks(_ app: XCUIApplication, _ field: XCUIElement, _ tv: XCUIElement,
                                    file: StaticString = #filePath, line: UInt = #line) {
        sendFromFind(app, field, tv, [.command, .shift], "⇧⌘F2", file: file, line: line)
    }

    // MARK: Which lines were bookmarked

    /// The first line (bookmarked by the setup) and the lines the query
    /// matches, which must not include it.
    private func bookmarkedAndMatchingLines(_ text: String) throws -> (first: String, matches: [String]) {
        let all = text.components(separatedBy: "\n")
        let first = try XCTUnwrap(all.first)
        let matches = all.filter { $0.localizedCaseInsensitiveContains(Self.findQuery) }
        XCTAssertFalse(first.isEmpty, "setup: the sample's first line is empty")
        XCTAssertEqual(all.filter { $0 == first }.count, 1, "setup: the sample's first line isn't unique")
        XCTAssertFalse(first.localizedCaseInsensitiveContains(Self.findQuery), "setup: the query matches the first line")
        XCTAssertGreaterThan(matches.count, 1, "setup: the query doesn't match several lines")
        return (first, matches)
    }

    private func lines(of text: String, without removed: [String]) -> [String] {
        // By content: the first line is unique, and every copy of a
        // matching line matches too.
        text.components(separatedBy: "\n").filter { !removed.contains($0) }
    }

    /// Delete Bookmarked Lines from the ••• menu (after the last command
    /// sent to Find): the lines left, which show what was bookmarked.
    private func deleteBookmarkedLines(_ app: XCUIApplication, _ tv: XCUIElement, before: String) throws -> [String] {
        openBookmarksMenu(app)
        let delete = scrolledMenuItem(app, "editor.deleteBookmarkedLines")
        XCTAssertTrue(delete.isEnabled, "Delete Bookmarked Lines is off: no bookmarks left, or the text isn't editable")
        delete.tap()
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value != %@", before), object: tv)
        XCTAssertEqual(XCTWaiter().wait(for: [changed], timeout: 5), .completed, "Delete Bookmarked Lines changed nothing")
        return try XCTUnwrap(tv.value as? String).components(separatedBy: "\n")
    }

    /// After ⇧⌘F2 and then ⌥⌘F2 from Find: the first line's bookmark is
    /// still there (it goes with Delete Bookmarked Lines), and the matches
    /// went too, so the F2 chords did arrive.
    private func assertFirstBookmarkSurvived(_ app: XCUIApplication, _ tv: XCUIElement, _ text: String, _ state: String,
                                             file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(tv.value as? String, text, "\(state): the text changed while Find had the keyboard", file: file, line: line)
        let left = try deleteBookmarkedLines(app, tv, before: text)
        let (first, matches) = try bookmarkedAndMatchingLines(text)
        XCTAssertTrue(matches.allSatisfy { !left.contains($0) },
                      "\(state): not proven. ⌥⌘F2 didn't run from Find, so ⇧⌘F2 may not have arrived either", file: file, line: line)
        XCTAssertFalse(left.contains(first),
                       "\(state): Clear Bookmarks (⇧⌘F2) ran while Find had the keyboard; the first bookmark is gone", file: file, line: line)
        XCTAssertEqual(left, lines(of: text, without: matches + [first]),
                       "\(state): not exactly the first bookmark and the search's lines were bookmarked", file: file, line: line)
    }
}
