import XCTest

/// Bookmark All Matches and Clear Bookmarks while the real find navigator's
/// field has the keyboard (iOS parity #41). The Mac's policy: Bookmark All
/// Matches stays on and uses the live search; Clear Bookmarks, a document
/// mutation, is off.
///
/// How enablement is observed: by key commands in the main menu. UIKit runs
/// one only if the responder chain says it can perform its action, and
/// sending one opens nothing, so Find keeps the keyboard (checked before
/// and after each). The ••• menu can't answer this: its Bookmarks items
/// don't ask `canPerformAction`, and opening it may take the keyboard from
/// Find. It is used only to make the first bookmark and, once every command
/// under test has been sent, to read which lines are bookmarked: Delete
/// Bookmarked Lines takes exactly those out of the text.
///
/// Which keys (`BookmarkChords`, chosen by the setup's positive control):
/// - the menu bar's own, ⌥⌘F2 (Bookmark All Matches) and ⇧⌘F2 (Clear
///   Bookmarks), if a synthesized ⇧⌘F2 clears the bookmarks while the text
///   has the keyboard. On the iOS 27.2 iPad Pro 13-inch simulator it didn't
///   (2026-11-29: Clear Bookmarks stayed on in the ••• menu). The string
///   sent is the binding's (`XCUIKeyboardKey.F2` is U+F705 in the simulator's
///   XCUIAutomation, as MenuBar.functionKeyF2), so the chord is lost on the
///   way: whether XCUITest has no F2 to press there or UIKit doesn't match
///   a hardware F2 to that input is not known from here.
/// - else the test keys ⌃⌥⇧⌘M and ⌃⌥⇧⌘X, hidden key commands only in a
///   launch with `-OwlinkUITestBookmarkKeys` (MenuBar.uiTestBookmarkKeys):
///   the same two actions, so the same `canPerformAction` answers, on a
///   chord XCUITest does deliver (HelpShortcutsUITests' ⌃⌥⇧⌘K). The setup
///   fails if ⌃⌥⇧⌘X doesn't clear the bookmarks with the text focused.
///   Which keys a run used is attached to it ("bookmark keys").
///
/// A command that does nothing proves something only if its key arrives:
/// - the Clear chord in use clears the bookmarks while the text has the
///   keyboard, and
/// - after each Clear chord sent to Find, the Bookmark All Matches chord
///   of the same set runs from the same focused field.
///
/// iPad only, like the other tests of the menu bar's keys.
extension OwlinkUITests {
    private static let findQuery = "hoot"

    /// The keys that send the two commands (see the file's header).
    private enum BookmarkChords {
        case menuBar, testKeys

        var allMatches: (key: String, modifiers: XCUIElement.KeyModifierFlags, name: String) {
            switch self {
            case .menuBar: return (XCUIKeyboardKey.F2.rawValue, [.command, .option], "⌥⌘F2")
            case .testKeys: return ("m", [.control, .option, .shift, .command], "the test key ⌃⌥⇧⌘M")
            }
        }

        var clear: (key: String, modifiers: XCUIElement.KeyModifierFlags, name: String) {
            switch self {
            case .menuBar: return (XCUIKeyboardKey.F2.rawValue, [.command, .shift], "⇧⌘F2")
            case .testKeys: return ("x", [.control, .option, .shift, .command], "the test key ⌃⌥⇧⌘X")
            }
        }
    }

    /// The document with its first line bookmarked and Find's field first
    /// responder, and the keys shown to arrive.
    private struct FindSession {
        let app: XCUIApplication
        let tv: XCUIElement
        let field: XCUIElement
        let text: String
        let chords: BookmarkChords
    }

    /// Query with matches: Bookmark All Matches bookmarks every line the
    /// live search matches, beside the bookmark there was. (Without that
    /// search it would take the word under the caret, on the first line only.)
    func testBookmarkAllMatchesStaysEnabledWhileFindHasFocus() throws {
        let s = try openFindWithOneBookmark()
        typeFindQuery(s.app, s.field, s.tv)

        sendBookmarkAllMatches(s)

        XCTAssertEqual(s.tv.value as? String, s.text, "the text changed while Find had the keyboard")
        let left = try deleteBookmarkedLines(s.app, s.tv, before: s.text)
        let (first, matches) = try bookmarkedAndMatchingLines(s.text)
        XCTAssertTrue(matches.allSatisfy { !left.contains($0) },
                      "Bookmark All Matches (\(s.chords.allMatches.name)) didn't bookmark the live search's lines while Find had the keyboard. Left:\n\(left.joined(separator: "\n"))")
        XCTAssertEqual(left, lines(of: s.text, without: matches + [first]),
                       "not exactly the first bookmark and the search's lines were bookmarked")
    }

    /// Query with matches: Clear Bookmarks leaves the bookmark where it is.
    func testClearBookmarksDisabledWhileFindWithAQueryHasFocus() throws {
        let s = try openFindWithOneBookmark()
        typeFindQuery(s.app, s.field, s.tv)

        sendClearBookmarks(s)

        // The same field takes the set's other chord: Clear's wasn't just dropped.
        sendBookmarkAllMatches(s)
        try assertFirstBookmarkSurvived(s, "with a query in Find")
    }

    /// Nothing in the Find field, as first shown and again after its query
    /// is deleted: Clear Bookmarks leaves the bookmark where it is.
    func testClearBookmarksDisabledWhileEmptyOrClearedFindHasFocus() throws {
        let s = try openFindWithOneBookmark()

        // Empty (whatever the system may have put there taken out first).
        emptyFindField(s.app, s.field, s.tv)
        sendClearBookmarks(s)

        // Cleared: a query typed, then deleted.
        typeFindQuery(s.app, s.field, s.tv)
        emptyFindField(s.app, s.field, s.tv)
        sendClearBookmarks(s)

        // The same field takes the set's other chord: Clear's wasn't just dropped.
        typeFindQuery(s.app, s.field, s.tv)
        sendBookmarkAllMatches(s)
        try assertFirstBookmarkSurvived(s, "with Find's field empty or cleared")
    }

    // MARK: Setup

    /// sample.swift with its first line bookmarked and the system find
    /// navigator up, its field first responder. On the way, a Clear chord
    /// is shown to clear the bookmarks while the text has the keyboard:
    /// the menu bar's ⇧⌘F2, else the test key ⌃⌥⇧⌘X; with neither, the
    /// setup fails.
    private func openFindWithOneBookmark() throws -> FindSession {
        guard device == "ipad" else { throw XCTSkip("the menu bar's keys: iPad") }
        let app = launch("sample.swift", fresh: true, extra: ["-OwlinkUITestBookmarkKeys"])
        let tv = editor(app)
        sleep(2) // the simulator hands synthesized keys to the app once it has settled
        XCTAssertFalse(app.alerts.firstMatch.exists,
                       "setup: an alert is over the editor: \(app.alerts.firstMatch.exists ? app.alerts.firstMatch.label : "")")
        beginEditing(app)
        let text = try XCTUnwrap(tv.value as? String)
        _ = try bookmarkedAndMatchingLines(text)
        primeHardwareKeyboard(app)

        // Positive control: a Clear chord does clear, with the text
        // focused. The menu bar's own first.
        bookmarkFirstLine(app, tv)
        XCTAssertTrue(hasBookmarks(app), "setup: Bookmark Line made no bookmark")
        var chords = BookmarkChords.menuBar
        focusTextAtStart(app, tv)
        app.typeKey(chords.clear.key, modifierFlags: chords.clear.modifiers)
        sleep(1)
        if hasBookmarks(app) {
            chords = .testKeys
            focusTextAtStart(app, tv)
            app.typeKey(chords.clear.key, modifierFlags: chords.clear.modifiers)
            sleep(1)
            XCTAssertFalse(hasBookmarks(app),
                           "setup: neither ⇧⌘F2 nor the test key ⌃⌥⇧⌘X cleared the bookmarks with the text focused, so nothing can show Clear is off in Find")
        }
        XCTAssertEqual(tv.value as? String, text, "setup: the Clear chords changed the text")
        let note = XCTAttachment(string: chords == .menuBar
            ? "⇧⌘F2 cleared the bookmarks with the text focused: the menu bar's F2 chords are used."
            : "⇧⌘F2 left the bookmarks with the text focused (the synthesized F2 chord didn't run the command); ⌃⌥⇧⌘X cleared them: the test keys ⌃⌥⇧⌘M and ⌃⌥⇧⌘X are used.")
        note.name = "\(device)-bookmark keys"
        note.lifetime = .keepAlways
        add(note)

        // The bookmark Clear would otherwise be on for.
        bookmarkFirstLine(app, tv)
        XCTAssertTrue(hasBookmarks(app), "setup: Bookmark Line made no bookmark the second time")
        focusTextAtStart(app, tv)

        app.typeKey("f", modifierFlags: .command)
        let field = findField(app)
        XCTAssertTrue(field.waitForExistence(timeout: 5), "setup: the find navigator didn't open")
        // ⌘F usually gives the field the keyboard; if not, a tap.
        if !waitForKeyboardFocus(field, timeout: 2) { field.tap() }
        XCTAssertTrue(waitForKeyboardFocus(field, timeout: 5), "setup: the Find field didn't take first responder")
        assertFindHasFocus(field, tv, "setup")
        return FindSession(app: app, tv: tv, field: field, text: text, chords: chords)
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

    /// Whether there are bookmarks: Clear Bookmarks in the ••• menu is on
    /// exactly then. For use while the text, not Find, is being driven.
    private func hasBookmarks(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) -> Bool {
        openBookmarksMenu(app)
        let clear = scrolledMenuItem(app, "editor.clearBookmarks", file: file, line: line)
        let has = clear.isEnabled
        // Beside the menu, left of the text (the window's foot may be the keyboard).
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.4)).tap()
        XCTAssertTrue(clear.waitForNonExistence(timeout: 3), "setup: the Bookmarks menu didn't close", file: file, line: line)
        sleep(1)
        return has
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

    private func sendFromFind(_ s: FindSession, _ chord: (key: String, modifiers: XCUIElement.KeyModifierFlags, name: String),
                              file: StaticString, line: UInt) {
        assertFindHasFocus(s.field, s.tv, "before \(chord.name)", file: file, line: line)
        let query = s.field.value as? String
        s.app.typeKey(chord.key, modifierFlags: chord.modifiers)
        sleep(2) // the command, and Bookmark All Matches' background search
        assertFindHasFocus(s.field, s.tv, "after \(chord.name)", file: file, line: line)
        XCTAssertEqual(s.field.value as? String, query, "\(chord.name) typed into the Find field", file: file, line: line)
    }

    private func sendBookmarkAllMatches(_ s: FindSession, file: StaticString = #filePath, line: UInt = #line) {
        sendFromFind(s, s.chords.allMatches, file: file, line: line)
    }

    private func sendClearBookmarks(_ s: FindSession, file: StaticString = #filePath, line: UInt = #line) {
        sendFromFind(s, s.chords.clear, file: file, line: line)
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

    /// After the Clear chord and then Bookmark All Matches' from Find: the
    /// first line's bookmark is still there (it goes with Delete Bookmarked
    /// Lines), and the matches went too, so the chords did arrive.
    private func assertFirstBookmarkSurvived(_ s: FindSession, _ state: String,
                                             file: StaticString = #filePath, line: UInt = #line) throws {
        let (app, tv, text) = (s.app, s.tv, s.text)
        let (allMatches, clear) = (s.chords.allMatches.name, s.chords.clear.name)
        XCTAssertEqual(tv.value as? String, text, "\(state): the text changed while Find had the keyboard", file: file, line: line)
        let left = try deleteBookmarkedLines(app, tv, before: text)
        let (first, matches) = try bookmarkedAndMatchingLines(text)
        XCTAssertTrue(matches.allSatisfy { !left.contains($0) },
                      "\(state): not proven. Bookmark All Matches (\(allMatches)) didn't run from Find, so Clear Bookmarks (\(clear)) may not have arrived either",
                      file: file, line: line)
        // Only the matches went: the first bookmark was cleared. Another
        // line went in its place: the setup bookmarked the wrong line.
        if left.contains(first), left != lines(of: text, without: matches) {
            XCTFail("\(state): setup: the bookmark wasn't on the first line. Left:\n\(left.joined(separator: "\n"))", file: file, line: line)
        }
        XCTAssertFalse(left.contains(first),
                       "\(state): Clear Bookmarks (\(clear)) ran while Find had the keyboard; the first bookmark is gone", file: file, line: line)
        XCTAssertEqual(left, lines(of: text, without: matches + [first]),
                       "\(state): not exactly the first bookmark and the search's lines were bookmarked", file: file, line: line)
    }
}
