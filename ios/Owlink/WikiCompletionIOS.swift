import UIKit
import CedricCore

/// `[[` completion on iOS (the Mac's WikiCompletion): in a Markdown or
/// plain-text note, typing `[[` shows the folder's notes in a small list
/// under the caret; typing more filters it, a tap (or Return or Tab on a
/// hardware keyboard, ↑/↓ to move, Esc to close) puts the note's name in
/// place of what was typed and closes the link with `]]` (moving past a
/// `]]` already there). Not in fenced code, not while an IME composes,
/// and gone once the caret leaves the `[[`. What goes in is the name the
/// shared index gives, or the note's path from the root (`[[/Plan]]`)
/// when the name does not open the selected note from here (`linkText`).
///
/// The names come from the root Backlinks and Tags read
/// (`NoteLinksModel.root(for:)`), bounded and listed from the opened
/// folder off the main thread (`NoteLinksModel.listedNotes`) and kept for
/// this editor (read again after `staleAfter`, the old names offered
/// meanwhile). A query is ranked off the main thread by the shared
/// `NoteIndex` and only the latest one's list is shown.
@MainActor
final class WikiCompletionIOS: NSObject, UITableViewDataSource, UITableViewDelegate {
    nonisolated static let maxRows = 50
    nonisolated static let visibleRows = 6
    nonisolated static let width: CGFloat = 300
    /// A listing this old is read again at the next keystroke in the list.
    static let staleAfter: TimeInterval = 30

    enum Key { case up, down, enter, tab, dismiss }

    private weak var editor: EditorViewController?
    let box = UIView()
    let table = UITableView(frame: .zero, style: .plain)
    let note = UILabel()
    private(set) var rows: [NoteIndex.Suggestion] = []
    /// Where the typed name starts in the text, and the name.
    private(set) var start = 0
    private(set) var query = ""
    /// The caret is in a `[[` the list is for (it may be scrolled away).
    private(set) var isActive = false
    /// A ranking is out; `request` names the latest.
    private(set) var ranking = false
    private var request = 0
    private var rankWork: Task<[NoteIndex.Suggestion]?, Never>?
    /// Keys that came while ranking (the Mac's Deferred): ↑/↓ counted,
    /// Return or Tab kept, and answered when that list lands, if no newer
    /// request came and the caret didn't move.
    private struct Held {
        var request: Int
        var selection: NSRange
        var moves = 0
        var key: Key?
    }
    private var held: Held?

    /// The listing is for this note and grant; a change reads it again.
    private struct Place: Equatable {
        var document: URL
        var grant: PreviewFolderGrants.Grant?
    }
    private var place: Place?
    /// The notes, once listed (nil: not yet, or no root).
    private(set) var index: NoteIndex?
    /// The note's folder below the root ("" at the root), as listed.
    private(set) var folder = ""
    /// The last listing found no root Owlink may read.
    private(set) var noRoot = false
    private var listedAt: Date?
    /// Counts listings taken: a list ranked on older names ranks again.
    private var generation = 0
    private var rankedGeneration = -1
    private(set) var listing: Task<Void, Never>?
    private struct Listed: Sendable {
        var index: NoteIndex
        var folder: String
    }
    private var listingWork: Task<Listed?, Never>?

    init(editor: EditorViewController) {
        self.editor = editor
        super.init()
        box.accessibilityIdentifier = "editor.wikiCompletion"
        box.layer.shadowColor = UIColor.black.cgColor
        box.layer.shadowOpacity = 0.18
        box.layer.shadowRadius = 8
        box.layer.shadowOffset = CGSize(width: 0, height: 2)
        box.isHidden = true
        table.backgroundColor = .secondarySystemBackground
        table.layer.cornerRadius = 10
        table.clipsToBounds = true
        table.dataSource = self
        table.delegate = self
        table.rowHeight = Self.rowHeight
        table.separatorStyle = .none
        table.register(UITableViewCell.self, forCellReuseIdentifier: "wc")
        table.accessibilityIdentifier = "editor.wikiCompletion.list"
        note.font = .preferredFont(forTextStyle: .footnote)
        note.adjustsFontForContentSizeCategory = true
        note.textColor = .secondaryLabel
        box.addSubview(table)
        box.addSubview(note)
    }

    static var rowHeight: CGFloat { UIFontMetrics.default.scaledValue(for: 36) }

    var isShown: Bool { isActive && !box.isHidden && box.superview != nil }
    /// The hardware keys are the list's: rows to pick, or a list on its way.
    var wantsKeys: Bool { isShown && (ranking || !rows.isEmpty) }
    /// Escape is the list's even when all it says is that no note matches.
    var wantsEscape: Bool { isShown }
    /// Listing and ranking are done (tests).
    var isSettled: Bool { listing == nil && !ranking }

    // MARK: The decisions (tested on their own)

    /// A `[[` was just typed before an empty selection.
    nonisolated static func justOpened(_ text: NSString, selection: NSRange) -> Bool {
        guard selection.length == 0, selection.location >= 2, selection.location <= text.length else { return false }
        return text.character(at: selection.location - 1) == 91 && text.character(at: selection.location - 2) == 91
    }

    /// The `[[` the caret is in on its line (the Mac's wikiTyping), with
    /// `start` in the whole text; nil for a selection, marked (IME) text,
    /// a line index that isn't this text's, a caret past
    /// `WikiLinks.maxTypingColumn`, or (when `fences` is given, Markdown)
    /// a line in fenced code.
    nonisolated static func typing(in text: NSString, lines: LineIndex, selection: NSRange, markedText: Bool,
                                   fences: FenceIndex?) -> WikiLinks.Typing? {
        guard selection.location != NSNotFound, selection.length == 0, !markedText else { return nil }
        guard text.length == lines.length, selection.location <= text.length else { return nil }
        let line = lines.line(containing: selection.location)
        let lineStart = lines.starts[line]
        let col = selection.location - lineStart
        guard col >= 2, col <= WikiLinks.maxTypingColumn else { return nil }
        if let fences, fences.isInFence(text, index: lines, line: line) { return nil }
        var units = [unichar](repeating: 0, count: col)
        text.getCharacters(&units, range: NSRange(location: lineStart, length: col))
        guard var t = units.withUnsafeBufferPointer({ WikiLinks.typing(inLine: $0, caret: col) }) else { return nil }
        t.start += lineStart
        return t
    }

    /// The edit a picked note makes (the Mac's wikiInsert): its insert text
    /// in place of what was typed from `start` to the caret, then `]]`,
    /// or just past a `]]` already after the caret. The caret ends after
    /// the `]]`.
    nonisolated static func insertion(_ insert: String, start: Int, caret: Int, in text: NSString) -> TextEdit? {
        guard start >= 0, start <= caret, caret <= text.length else { return nil }
        let after = text.substring(with: NSRange(location: caret, length: min(2, text.length - caret)))
        let range = NSRange(location: start, length: caret - start)
        let end = NSRange(location: start + (insert as NSString).length + 2, length: 0)
        return TextEdit(range: range, replacement: after == "]]" ? insert : insert + "]]", selection: end)
    }

    /// The note `[[text]]` opens from a note in `folder` (its path below
    /// the root, "" at the root), as Open “Note” finds it
    /// (`WikiVault.resolve`): a path from the root for a leading `/`; else
    /// a path from the note's folder, then the root; a bare name in the
    /// note's own folder first; then that name anywhere, the shortest
    /// path. Among `paths` (the notes listed), `.md` implied.
    nonisolated static func opened(_ text: String, from folder: String, paths: [String]) -> String? {
        var t = text.trimmingCharacters(in: .whitespaces)
        let fromRoot = t.hasPrefix("/")
        if fromRoot { t.removeFirst() }
        let parts = t.split(separator: "/")
        guard !parts.isEmpty, !parts.contains("..") else { return nil }
        let names = (t as NSString).pathExtension.isEmpty ? [t + ".md", t] : [t, t + ".md"]
        func at(_ base: String, _ rel: String) -> String { base.isEmpty ? rel : base + "/" + rel }
        if parts.count > 1 || fromRoot {
            for base in fromRoot ? [""] : [folder, ""] {
                for n in names where paths.contains(at(base, n)) { return at(base, n) }
            }
            if fromRoot { return nil }
        } else {
            for n in names where paths.contains(at(folder, n)) { return at(folder, n) }
        }
        func depth(_ p: String) -> Int { p.utf8.reduce(0) { $0 + ($1 == 0x2f ? 1 : 0) } }
        for n in names {
            let suffix = "/" + (parts.count > 1 ? n : (n as NSString).lastPathComponent).lowercased()
            let hits = paths.filter { ("/" + $0).lowercased().hasSuffix(suffix) }
            if let best = hits.min(by: { (depth($0), $0) < (depth($1), $1) }) { return best }
        }
        return nil
    }

    /// What `[[` gets for a picked note. The Mac offers plain-text notes
    /// through NoteIndex (Sources/CedricApp/WikiLinksApp.swift:110 and
    /// Sources/CedricCore/WikiLinks.swift:322), and opens them by stem
    /// (WikiLinksApp.swift:641, WikiLinks.swift:329). Keep those rows on
    /// iOS and use a root-relative path when WikiVault needs it.
    nonisolated static func linkText(for s: NoteIndex.Suggestion, from folder: String, paths: [String]) -> String {
        guard opened(s.insert, from: folder, paths: paths) != s.path else { return s.insert }
        let stem = "/" + (s.path as NSString).deletingPathExtension
        return opened(stem, from: folder, paths: paths) == s.path ? stem : "/" + s.path
    }

    /// Where the list goes for a caret at `caret` (the start of the name)
    /// between `top` and `bottom` (the keyboard, or the text's end): under
    /// the caret when all of it fits, else above it, else on the side with
    /// more room, shortened to the whole rows that fit there (the list
    /// scrolls). nil when not one row fits: never under the keyboard.
    nonisolated static func frame(caret: CGRect, top: CGFloat, bottom: CGFloat, hostWidth: CGFloat,
                                  rows: Int, rowHeight: CGFloat) -> CGRect? {
        guard rowHeight > 0 else { return nil }
        let want = CGFloat(max(1, min(rows, visibleRows))) * rowHeight + 8
        let below = bottom - caret.maxY - 8, above = caret.minY - top - 8
        let under = want <= below || (want > above && below >= above)
        let room = under ? below : above
        let height = want <= room ? want : ((room - 8) / rowHeight).rounded(.down) * rowHeight + 8
        guard height >= rowHeight + 8 else { return nil }
        let width = min(Self.width, hostWidth - 16)
        let x = min(max(8, caret.minX - 8), hostWidth - width - 8)
        return CGRect(x: x, y: under ? caret.maxY + 4 : caret.minY - height - 4, width: width, height: height)
    }

    // MARK: Following the text

    /// The text changed: a `[[` just typed opens the list; typing in it filters.
    func textChanged() {
        guard let editor else { return }
        if isActive { update(); return }
        guard Self.justOpened(editor.textView.textStorage.string as NSString, selection: editor.textView.selectedRange) else { return }
        update()
    }

    /// The caret moved: the list follows it or goes.
    func selectionChanged() {
        if isActive { update() }
    }

    func update() {
        guard let editor, let t = editor.wikiTypingNow(), prepareIndex() else { hide(); return }
        let same = isActive && t.start == start && t.query == query
        start = t.start
        query = t.query
        isActive = true
        // The same text ranked again (newer names): held keys stay with it.
        if !same || rankedGeneration != generation { rank(keepingHeld: same) } else { layout() }
    }

    func hide() {
        isActive = false
        request += 1
        ranking = false
        rankWork?.cancel()
        rankWork = nil
        held = nil
        rows = []
        table.reloadData()
        box.isHidden = true
        box.removeFromSuperview()
    }

    // MARK: The notes

    /// Lists the notes when they aren't for this note and grant, or are
    /// old. False when there is no root to offer names from.
    private func prepareIndex() -> Bool {
        guard let editor else { return false }
        let doc = editor.document.fileURL.standardizedFileURL
        let here = Place(document: doc, grant: editor.folderGrants.grant(for: doc.deletingLastPathComponent()))
        if here != place {
            place = here
            index = nil
            folder = ""
            noRoot = false
            listedAt = nil
            listing?.cancel()
            listingWork?.cancel()
            listing = nil
            listingWork = nil
            generation += 1
        }
        let stale = listedAt.map { Date().timeIntervalSince($0) > Self.staleAfter } ?? true
        if listing == nil, stale { list(here) }
        return !noRoot
    }

    private func list(_ here: Place) {
        let doc = here.document, grant = here.grant, folder = doc.deletingLastPathComponent()
        // The folder probe and the walk run off the main thread.
        let work = Task.detached(priority: .userInitiated) { () -> Listed? in
            let readable = grant == nil && PreviewFolderAccess.canRead(PreviewFolderAccess.facts(folder: folder, document: doc))
            guard let root = NoteLinksModel.root(for: doc, granted: grant?.url, readable: readable),
                  let listed = NoteLinksModel.listedNotes(root: root, document: doc, anchor: grant,
                                                        cancelled: { Task.isCancelled }) else { return nil }
            return Listed(index: listed.index, folder: listed.folder)
        }
        listingWork = work
        listing = Task { [weak self] in
            let found = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard let self, !Task.isCancelled, self.place == here else { return }
            self.listing = nil
            self.listingWork = nil
            self.listedAt = Date()
            self.generation += 1
            self.index = found?.index
            self.folder = found?.folder ?? ""
            self.noRoot = found == nil
            if self.isActive { self.update() }
        }
    }

    // MARK: The list

    private func rank(keepingHeld: Bool = false) {
        request += 1
        // Keys held for an older request don't carry over to this one.
        if keepingHeld, var h = held { h.request = request; held = h } else { held = nil }
        rankWork?.cancel()
        guard let idx = index else {
            ranking = false
            apply([], ready: false)
            return
        }
        ranking = true
        // Captured here: a main-actor static can't be read in the Sendable closure.
        let token = request, q = query, gen = generation, limit = Self.maxRows
        let work = Task.detached(priority: .userInitiated) { () -> [NoteIndex.Suggestion]? in
            Task.isCancelled ? nil : idx.suggestions(q, limit: limit)
        }
        rankWork = work
        Task { [weak self] in
            let found = await work.value
            // Superseded: the newer request owns the list.
            guard let self, let found, self.request == token, self.ranking, self.query == q else { return }
            self.ranking = false
            self.rankWork = nil
            self.rankedGeneration = gen
            self.apply(found, ready: true)
        }
    }

    private func apply(_ found: [NoteIndex.Suggestion], ready: Bool) {
        rows = found
        var row = 0
        if let h = held {
            held = nil
            // Held keys count only for this request, with the caret where it was.
            if h.request == request, editor?.textView.selectedRange == h.selection {
                row = rows.isEmpty ? 0 : max(0, min(rows.count - 1, h.moves))
                if let key = h.key {
                    // No note for it: the key is the text's.
                    if rows.isEmpty { hide(); editor?.wikiForward(key) } else { accept(row) }
                    return
                }
            }
        }
        note.text = ready ? String(localized: "No matching notes") : String(localized: "Indexing notes…")
        note.isHidden = !rows.isEmpty
        table.reloadData()
        if !rows.isEmpty {
            table.selectRow(at: IndexPath(row: row, section: 0), animated: false, scrollPosition: row == 0 ? .top : .middle)
        }
        layout()
    }

    /// Puts the list by the start of the name (`frame`: under it, or above
    /// when there is no room down to the keyboard, never under the
    /// keyboard), hidden while that is scrolled away or no row fits.
    func layout(keyboardFrame: CGRect? = nil) {
        guard isActive, let editor else { return }
        let tv = editor.textView
        let host: UIView = editor.view
        if box.superview !== host { host.addSubview(box) }
        if host.subviews.last !== box { host.bringSubviewToFront(box) }
        guard let pos = tv.position(from: tv.beginningOfDocument, offset: start) else { box.isHidden = true; return }
        let caret = tv.convert(tv.caretRect(for: pos), to: host)
        let visible = tv.convert(tv.bounds, to: host)
        // The notification has the destination before the guide moves there.
        let keyboardTop = keyboardFrame.map { frame in
            frame.intersects(host.bounds) ? frame.minY : host.safeAreaLayoutGuide.layoutFrame.maxY
        } ?? host.keyboardLayoutGuide.layoutFrame.minY
        let bottom = min(visible.maxY, keyboardTop)
        let top = max(visible.minY, host.safeAreaLayoutGuide.layoutFrame.minY)
        guard caret.maxY > visible.minY, caret.minY < bottom,
              let frame = Self.frame(caret: caret, top: top, bottom: bottom, hostWidth: host.bounds.width,
                                     rows: rows.count, rowHeight: Self.rowHeight) else { box.isHidden = true; return }
        box.frame = frame
        table.frame = box.bounds
        note.frame = box.bounds.insetBy(dx: 12, dy: 4)
        box.layer.shadowPath = UIBezierPath(roundedRect: box.bounds, cornerRadius: 10).cgPath
        box.isHidden = false
    }

    var selectedRow: Int { table.indexPathForSelectedRow?.row ?? 0 }
    var shownNames: [String] { rows.map(\.name) }

    /// A hardware key while the list shows.
    func key(_ key: Key) {
        switch key {
        case .up, .down:
            // The rows shown are for older text: the move waits for the new list.
            if ranking { hold { $0.moves += key == .down ? 1 : -1 }; return }
            guard !rows.isEmpty else { return }
            let next = key == .down ? min(rows.count - 1, selectedRow + 1) : max(0, selectedRow - 1)
            table.selectRow(at: IndexPath(row: next, section: 0), animated: false, scrollPosition: .none)
            table.scrollToRow(at: IndexPath(row: next, section: 0), at: .none, animated: false)
        case .enter, .tab:
            // The list for what was just typed isn't in yet: answer when it is.
            if ranking { hold { $0.key = key }; return }
            // No note to pick: the key is the text's.
            guard !rows.isEmpty else { hide(); editor?.wikiForward(key); return }
            accept(selectedRow)
        case .dismiss:
            hide()
        }
    }

    /// Keeps a key for the list being ranked, bound to this request and selection.
    private func hold(_ change: (inout Held) -> Void) {
        guard let tv = editor?.textView else { return }
        var h = held.flatMap { $0.request == request ? $0 : nil } ?? Held(request: request, selection: tv.selectedRange)
        change(&h)
        held = h
    }

    /// Row `r` picked (the tests call it too): taken only when the rows
    /// shown are for the text as it is, not while a newer list ranks.
    func activate(_ r: Int) {
        guard !ranking, r >= 0 else { return }
        accept(r)
    }

    private func accept(_ row: Int) {
        guard row < rows.count, let editor else { return }
        let s = rows[row], at = start
        // Insert the target as Open “Note” resolves it from here.
        let text = index.map { Self.linkText(for: s, from: folder, paths: $0.paths) } ?? s.insert
        hide()
        editor.wikiInsert(text, start: at)
    }

    func numberOfSections(in tableView: UITableView) -> Int { 1 }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { rows.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "wc", for: indexPath)
        guard indexPath.row < rows.count else { return cell }
        let s = rows[indexPath.row]
        var c = UIListContentConfiguration.cell()
        c.text = s.name
        c.secondaryText = s.folder.isEmpty ? nil : s.folder
        c.prefersSideBySideTextAndSecondaryText = true
        c.textProperties.font = .preferredFont(forTextStyle: .callout)
        c.textProperties.numberOfLines = 1
        c.secondaryTextProperties.font = .preferredFont(forTextStyle: .footnote)
        c.secondaryTextProperties.color = .secondaryLabel
        c.secondaryTextProperties.numberOfLines = 1
        c.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 12)
        cell.contentConfiguration = c
        cell.backgroundColor = .clear
        cell.accessibilityIdentifier = "editor.wikiCompletion.row"
        cell.accessibilityLabel = s.folder.isEmpty ? s.name : "\(s.name), \(s.folder)"
        return cell
    }

    /// No row is picked by touch while the rows are for older text.
    func tableView(_ tableView: UITableView, willSelectRowAt indexPath: IndexPath) -> IndexPath? {
        ranking ? nil : indexPath
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        activate(indexPath.row)
    }
}

extension EditorViewController {
    /// The `[[` being typed here, when completion applies: a Markdown or
    /// plain-text note, editable, not in large mode (see
    /// `WikiCompletionIOS.typing`).
    func wikiTypingNow() -> WikiLinks.Typing? {
        guard noteLinksApply, editGate.isEditable, textView.isEditable, writingLargeReason == nil else { return nil }
        return WikiCompletionIOS.typing(in: textView.textStorage.string as NSString, lines: lineIndex,
                                        selection: textView.selectedRange, markedText: textView.markedTextRange != nil,
                                        fences: document.language.language == .markdown ? markdownFenceIndex : nil)
    }

    /// textViewDidChange: made at the first `[[` in an eligible note.
    func wikiTextChanged() {
        if let c = wikiCompletion { c.textChanged(); return }
        guard noteLinksApply,
              WikiCompletionIOS.justOpened(textView.textStorage.string as NSString, selection: textView.selectedRange) else { return }
        let c = WikiCompletionIOS(editor: self)
        wikiCompletion = c
        c.textChanged()
    }

    /// Return or Tab the list had no note for, typed as usual: the
    /// editor's own handling first (list continuation, indent, a table's
    /// next cell), then the plain character.
    func wikiForward(_ key: WikiCompletionIOS.Key) {
        guard key == .enter || key == .tab, editGate.isEditable, textView.isEditable else { return }
        if key == .tab, markdownEditable { handleMarkdownTab(forward: true); return }
        let typed = key == .tab ? "\t" : "\n"
        if textView(textView, shouldChangeTextIn: textView.selectedRange, replacementText: typed) { textView.insertText(typed) }
    }

    /// A picked note, as one undoable edit through the editor's own path
    /// (the document is marked edited as for typing).
    func wikiInsert(_ insert: String, start: Int) {
        guard editGate.isEditable, textView.isEditable, textView.markedTextRange == nil else { return }
        let sel = textView.selectedRange
        guard sel.length == 0,
              let edit = WikiCompletionIOS.insertion(insert, start: start, caret: sel.location,
                                                     in: textView.textStorage.string as NSString) else { return }
        applyTextEdit(edit, actionName: String(localized: "Insert Link"))
    }
}
