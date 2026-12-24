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
        regexFind.cancelBookmarkSearch()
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
    /// works read-only too. Returns how many lines matched; none: says so
    /// (the Mac's beep). Searches before it returns, within the live
    /// search's time limit; the menus use bookmarkAllMatchesCommand, whose
    /// search runs off the main thread.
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
            do {
                ranges = try FindEngine.boundedMatches(regex, in: text as String, timeLimit: regexFind.searchTimeLimit(forLength: text.length),
                                                       maxMatches: RegexFind.maxReplacements).map(\.range)
            } catch {
                regexFind.reportBookmarkSearchFailure(error)
                return 0
            }
        } else {
            let selection = textView.selectedRange
            if selection.location != NSNotFound, NSMaxRange(selection) <= text.length,
               let needle = Occurrences.needle(selection: selection, in: text) {
                ranges = Occurrences.findAll(needle, in: text, limit: RegexFind.maxReplacements + 1)
                if tooManyToBookmark(ranges) { return 0 }
            }
        }
        return bookmark(matches: ranges)
    }

    /// More than a search lists: says so, as for the find navigator's
    /// search, rather than bookmarking only the first of them.
    private func tooManyToBookmark(_ ranges: [NSRange]) -> Bool {
        guard ranges.count > RegexFind.maxReplacements else { return false }
        regexFind.reportBookmarkSearchFailure(FindEngine.FindError.tooManyMatches)
        return true
    }

    /// Bookmark All Matches as the menus run it: the find navigator's
    /// search goes through RegexFind's bounded background search, so an
    /// expression that backtracks without end cannot freeze the editor; a
    /// timeout or too many matches is said as Find says it, and nothing is
    /// bookmarked if the text changed meanwhile. Without a search of the
    /// navigator's (or with one that isn't a valid pattern) it is the
    /// selection or the word under the caret, at once unless the file is
    /// huge. `completion` gets
    /// the number of lines that matched.
    func bookmarkAllMatchesCommand(completion: ((Int) -> Void)? = nil) {
        let deliver: @MainActor (RegexFind.SearchOutcome) -> Void = { [weak self] outcome in
            guard let self else { return }
            switch outcome {
            case .matches(let ranges):
                let count = self.bookmark(matches: ranges)
                completion?(count)
            case .textChanged:
                self.bookmarkNotice(String(localized: "The text changed during the search, so nothing was bookmarked."))
                completion?(0)
            case .failed:
                completion?(0)
            }
        }
        if let find = findNavigatorSearch, (try? FindEngine.regex(find.query, find.options)) != nil {
            regexFind.boundedRanges(query: find.query, options: find.options, completion: deliver)
            return
        }
        // A huge file: the word is looked for in the background too (astra-749).
        let text = textView.textStorage.string as NSString, selection = textView.selectedRange
        if text.length > Occurrences.backgroundLength, selection.location != NSNotFound, NSMaxRange(selection) <= text.length,
           let needle = Occurrences.needle(selection: selection, in: text) {
            regexFind.boundedRanges(of: needle, completion: deliver)
            return
        }
        let count = bookmarkAllMatches(find: nil)   // not inside `completion?(…)`: without one it wouldn't run
        completion?(count)
    }

    /// Bookmarks the lines the matches start on (in the current text) and
    /// returns how many; none: says so.
    private func bookmark(matches ranges: [NSRange]) -> Int {
        guard !ranges.isEmpty else {
            bookmarkNotice(String(localized: "No matches to bookmark."))
            return 0
        }
        let lines = Set(ranges.map { lineIndex.line(containing: $0.location) })
        bookmarks.insert(contentsOf: lines)
        bookmarksChanged()
        return lines.count
    }

    /// A command that did nothing says why: a toast, announced to
    /// VoiceOver (where the Mac beeps).
    private func bookmarkNotice(_ message: String) {
        toast(message)
        announceAccessibility(message)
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
    /// and Undo puts the lines and their bookmarks back. Only the lines
    /// themselves are taken out (one edit per run of them), so the lines
    /// between keep their own line endings in a file that mixes them.
    /// Nothing to delete (only that empty last line is bookmarked): says
    /// so. The edit redraws the gutter (textViewDidChange, on the next turn).
    func deleteBookmarkedLines() {
        guard canDeleteBookmarkedLines else { return }
        let text = textView.textStorage.string as NSString
        let marked = Set(bookmarks.lines)
        guard let result = LineFilter.removing(in: text, where: { line, _ in marked.contains(line) }) else {
            bookmarkNotice(String(localized: "No bookmarked lines to delete."))
            return
        }
        let kept = bookmarks.lines.compactMap { LineFilter.renumber($0, removed: result.removed) }
        let index = LineIndex(text)
        var edits: [(range: NSRange, replacement: String)] = []
        var i = 0
        while i < result.removed.count {
            var j = i
            while j + 1 < result.removed.count, result.removed[j + 1] == result.removed[j] + 1 { j += 1 }
            let start = index.starts[result.removed[i]]
            let end = index.starts[result.removed[j]] + index.lineLength(result.removed[j])
            edits.append((NSRange(location: start, length: end - start), ""))
            i = j + 1
        }
        // The last line went and had no newline: the one before it gives
        // up its own (as LineFilter.removing does).
        if let last = edits.last?.range, NSMaxRange(last) == text.length, last.location > 0,
           text.character(at: text.length - 1) != 10 {
            edits[edits.count - 1].range = NSRange(location: last.location - 1, length: last.length + 1)
        }
        applyTextEdits(edits, selection: result.edit.selection, actionName: String(localized: "Delete Bookmarked Lines"),
                       bookmarks: Bookmarks(kept))
    }

    /// Redraws the gutter (shown while there are bookmarks).
    func bookmarksChanged() {
        layoutGutter()
    }

    @objc func toggleBookmarkMenu(_ sender: Any?) { toggleBookmark() }
    @objc func nextBookmarkMenu(_ sender: Any?) { goToBookmark(next: true) }
    @objc func previousBookmarkMenu(_ sender: Any?) { goToBookmark(next: false) }
    @objc func bookmarkAllMatchesMenu(_ sender: Any?) { bookmarkAllMatchesCommand() }
    @objc func clearBookmarksMenu(_ sender: Any?) { clearBookmarks() }
    @objc func copyBookmarkedLinesMenu(_ sender: Any?) { copyBookmarkedLines() }
    @objc func deleteBookmarkedLinesMenu(_ sender: Any?) { deleteBookmarkedLines() }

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
            item(String(localized: "Bookmark All Matches"), "editor.bookmarkAllMatches", "text.badge.star", enabled: true) { $0.bookmarkAllMatchesCommand() },
            item(String(localized: "Clear Bookmarks"), "editor.clearBookmarks", "bookmark.slash", enabled: !none) { $0.clearBookmarks() },
            UIMenu(options: .displayInline, children: [
                item(String(localized: "Copy Bookmarked Lines"), "editor.copyBookmarkedLines", "doc.on.doc", enabled: !none) { $0.copyBookmarkedLines() },
                item(String(localized: "Delete Bookmarked Lines"), "editor.deleteBookmarkedLines", "trash", enabled: canDeleteBookmarkedLines) { $0.deleteBookmarkedLines() },
            ]),
        ])
    }
}
