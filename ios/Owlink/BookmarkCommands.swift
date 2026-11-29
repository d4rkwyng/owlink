import UIKit
import CedricCore

// Bookmarks on iOS (the Mac's EditingFeatures and FilterLines): toggle the
// caret's line, Next / Previous (wrapping), Bookmark All Matches, Clear,
// Copy / Delete Bookmarked Lines. Kept per open document only; the markers
// are drawn in the line-number gutter, where a tap toggles a line.
extension EditorViewController {
    /// The caret's line (0-based).
    var caretLine: Int {
        let location = textView.selectedRange.location
        return lineIndex.line(containing: location == NSNotFound ? 0 : min(location, lineIndex.length))
    }

    /// Bookmark Line, or Remove Bookmark when the caret's line has one.
    var bookmarkLineTitle: String {
        bookmarks.contains(caretLine) ? String(localized: "Remove Bookmark") : String(localized: "Bookmark Line")
    }

    /// Not an edit: works read-only too.
    func toggleBookmark(line: Int? = nil) {
        let target = line ?? caretLine
        guard target >= 0, target < max(1, lineIndex.lineCount) else { return }
        bookmarks.toggle(target)
        bookmarksChanged()
    }

    /// Moves the caret to the next or previous bookmark, wrapping. None:
    /// nothing happens.
    func goToBookmark(next: Bool) {
        guard let line = next ? bookmarks.next(after: caretLine) : bookmarks.previous(before: caretLine) else { return }
        revealLine(line + 1)
    }

    func clearBookmarks() {
        guard !bookmarks.isEmpty else { return }
        bookmarks.removeAll()
        bookmarksChanged()
    }

    /// The find navigator's search while it is up and has one (the Mac's
    /// open find bar), for Bookmark All Matches.
    var findNavigatorSearch: (query: String, options: FindOptions)? {
        guard textView.findInteraction?.isFindNavigatorVisible == true else { return nil }
        return regexFind.currentSearch
    }

    /// Bookmarks every line with a match: the find navigator's search when
    /// it is up and has one, else the selection or the word under the
    /// caret (Occurrences.needle: literal, case-sensitive, whole word as
    /// highlighting does). Adds to the bookmarks there are. Not an edit:
    /// works read-only too. Returns how many lines matched; none: nothing
    /// happens.
    @discardableResult
    func bookmarkAllMatches() -> Int {
        bookmarkAllMatches(find: findNavigatorSearch)
    }

    /// `find`: the find navigator's search (nil: not up). As on the Mac, a
    /// search that isn't a valid pattern falls back to the selection; a
    /// valid one that finds nothing bookmarks nothing.
    @discardableResult
    func bookmarkAllMatches(find: (query: String, options: FindOptions)?) -> Int {
        let text = textView.textStorage.string as NSString
        var ranges: [NSRange] = []
        if let find, !find.query.isEmpty, let regex = try? FindEngine.regex(find.query, find.options) {
            ranges = FindEngine.matches(regex, in: text).map(\.range)
        } else {
            let selection = textView.selectedRange
            if selection.location != NSNotFound, NSMaxRange(selection) <= text.length,
               let needle = Occurrences.needle(selection: selection, in: text) {
                ranges = Occurrences.findAll(needle, in: text)
            }
        }
        guard !ranges.isEmpty else { return 0 }
        let lines = Set(ranges.map { lineIndex.line(containing: $0.location) })
        bookmarks.insert(contentsOf: lines)
        bookmarksChanged()
        return lines.count
    }

    /// The bookmarked lines in document order, each ending in a newline
    /// (LineFilter.copying, as on the Mac); nil without bookmarks.
    var bookmarkedLinesText: String? {
        guard !bookmarks.isEmpty else { return nil }
        return LineFilter.copying(lines: bookmarks.lines, in: textView.textStorage.string as NSString)
    }

    /// Copies the bookmarked lines (in order) to the clipboard. Not an
    /// edit: works read-only too. No bookmarks: nothing happens.
    func copyBookmarkedLines() {
        guard let lines = bookmarkedLinesText else { return }
        UIPasteboard.general.string = lines
    }

    var canDeleteBookmarkedLines: Bool { lineEditable && !bookmarks.isEmpty }

    /// Deletes every bookmarked line as one undo step; a bookmark that
    /// stays (on the empty line after a final newline) follows its line,
    /// and Undo puts the lines and their bookmarks back. The edit redraws
    /// the gutter (textViewDidChange, on the next turn).
    func deleteBookmarkedLines() {
        guard canDeleteBookmarkedLines else { return }
        let text = textView.textStorage.string as NSString
        let marked = Set(bookmarks.lines)
        guard let result = LineFilter.removing(in: text, where: { line, _ in marked.contains(line) }) else { return }
        let kept = bookmarks.lines.compactMap { LineFilter.renumber($0, removed: result.removed) }
        applyTextEdit(result.edit, actionName: String(localized: "Delete Bookmarked Lines"), bookmarks: Bookmarks(kept))
    }

    /// Redraws the gutter (shown while there are bookmarks).
    func bookmarksChanged() {
        layoutGutter()
    }

    @objc func toggleBookmarkMenu(_ sender: Any?) { toggleBookmark() }
    @objc func nextBookmarkMenu(_ sender: Any?) { goToBookmark(next: true) }
    @objc func previousBookmarkMenu(_ sender: Any?) { goToBookmark(next: false) }
    @objc func bookmarkAllMatchesMenu(_ sender: Any?) { bookmarkAllMatches() }
    @objc func clearBookmarksMenu(_ sender: Any?) { clearBookmarks() }

    /// The ⋯ menu's Bookmarks submenu; titles and enablement as on the Mac.
    func bookmarksMenu() -> UIMenu {
        let none = bookmarks.isEmpty
        func item(_ title: String, _ id: String, _ symbol: String, enabled: Bool,
                  _ perform: @escaping (EditorViewController) -> Void) -> UIAction {
            let a = UIAction(title: title, image: UIImage(systemName: symbol)) { [weak self] _ in
                guard let self else { return }
                perform(self)
            }
            a.accessibilityIdentifier = id
            if !enabled { a.attributes = .disabled }
            return a
        }
        return UIMenu(title: String(localized: "Bookmarks"), image: UIImage(systemName: "bookmark"), children: [
            item(bookmarkLineTitle, "editor.bookmarkLine", "bookmark", enabled: true) { $0.toggleBookmark() },
            item(String(localized: "Next Bookmark"), "editor.nextBookmark", "chevron.down", enabled: !none) { $0.goToBookmark(next: true) },
            item(String(localized: "Previous Bookmark"), "editor.previousBookmark", "chevron.up", enabled: !none) { $0.goToBookmark(next: false) },
            item(String(localized: "Bookmark All Matches"), "editor.bookmarkAllMatches", "text.badge.star", enabled: true) { $0.bookmarkAllMatches() },
            item(String(localized: "Clear Bookmarks"), "editor.clearBookmarks", "bookmark.slash", enabled: !none) { $0.clearBookmarks() },
            UIMenu(options: .displayInline, children: [
                item(String(localized: "Copy Bookmarked Lines"), "editor.copyBookmarkedLines", "doc.on.doc", enabled: !none) { $0.copyBookmarkedLines() },
                item(String(localized: "Delete Bookmarked Lines"), "editor.deleteBookmarkedLines", "trash", enabled: canDeleteBookmarkedLines) { $0.deleteBookmarkedLines() },
            ]),
        ])
    }
}
