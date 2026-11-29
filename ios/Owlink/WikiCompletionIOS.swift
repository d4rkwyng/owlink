import UIKit
import CedricCore

/// `[[` completion on iOS (the Mac's WikiCompletion): in a Markdown or
/// plain-text note, typing `[[` shows the folder's notes in a small list
/// under the caret; typing more filters it, a tap (or Return or Tab on a
/// hardware keyboard, ↑/↓ to move, Esc to close) puts the note's name in
/// place of what was typed and closes the link with `]]` (moving past a
/// `]]` already there). Not in fenced code, not while an IME composes,
/// and gone once the caret leaves the `[[`.
///
/// The names come from the root Backlinks and Tags read
/// (`NoteLinksModel.root(for:)`, held to the grant or the note's own folder
/// by `NoteLinksModel.completionRoot`), listed off the main thread the
/// same way (`NoteLinksModel.listedNotes`) and kept for this editor (read
/// again after `staleAfter`, the old names offered meanwhile). With no
/// such root nothing is offered. A query is ranked off the main thread by
/// the shared `NoteIndex`; only the latest one's list is shown.
@MainActor
final class WikiCompletionIOS: NSObject, UITableViewDataSource, UITableViewDelegate {
    static let maxRows = 50
    static let visibleRows = 6
    static let width: CGFloat = 300
    /// A listing this old is read again at the next keystroke in the list.
    static let staleAfter: TimeInterval = 30

    enum Key { case up, down, accept, dismiss }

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
    /// Return or Tab that came while ranking: taken when that list lands,
    /// if no newer request came and the caret didn't move.
    private var pendingAccept: (request: Int, selection: NSRange)?

    /// The listing is for this note and grant; a change reads it again.
    private struct Place: Equatable {
        var document: URL
        var grant: PreviewFolderGrants.Grant?
    }
    private var place: Place?
    /// The notes, once listed (nil: not yet, or no root).
    private(set) var index: NoteIndex?
    /// The last listing found no root Owlink may read.
    private(set) var noRoot = false
    private var listedAt: Date?
    /// Counts listings taken: a list ranked on older names ranks again.
    private var generation = 0
    private var rankedGeneration = -1
    private(set) var listing: Task<Void, Never>?
    private var listingWork: Task<NoteIndex?, Never>?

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
        let changed = !isActive || t.start != start || t.query != query || rankedGeneration != generation
        start = t.start
        query = t.query
        isActive = true
        if changed { rank() } else { layout() }
    }

    func hide() {
        isActive = false
        request += 1
        ranking = false
        rankWork?.cancel()
        rankWork = nil
        pendingAccept = nil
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
        let work = Task.detached(priority: .userInitiated) { () -> NoteIndex? in
            let readable = grant == nil && PreviewFolderAccess.canRead(PreviewFolderAccess.facts(folder: folder, document: doc))
            guard let root = NoteLinksModel.completionRoot(NoteLinksModel.root(for: doc, granted: grant?.url, readable: readable),
                                                           document: doc, granted: grant?.url),
                  NoteLinksModel.relativePath(of: doc, under: root) != nil else { return nil }
            return NoteLinksModel.listedNotes(root: root, anchor: grant, cancelled: { Task.isCancelled })?.index
        }
        listingWork = work
        listing = Task { [weak self] in
            let found = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard let self, !Task.isCancelled, self.place == here else { return }
            self.listing = nil
            self.listingWork = nil
            self.listedAt = Date()
            self.generation += 1
            self.index = found
            self.noRoot = found == nil
            if self.isActive { self.update() }
        }
    }

    // MARK: The list

    private func rank() {
        request += 1
        // Keys held for an older request don't carry over to this one.
        pendingAccept = nil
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
        if let p = pendingAccept {
            pendingAccept = nil
            if p.request == request, editor?.textView.selectedRange == p.selection {
                if rows.isEmpty { hide() } else { accept(0) }
                return
            }
        }
        note.text = ready ? String(localized: "No matching notes") : String(localized: "Indexing notes…")
        note.isHidden = !rows.isEmpty
        table.reloadData()
        if !rows.isEmpty {
            table.selectRow(at: IndexPath(row: 0, section: 0), animated: false, scrollPosition: .top)
        }
        layout()
    }

    /// Puts the list under the start of the name (above it when there is
    /// no room down to the keyboard), hidden while that is scrolled away.
    func layout() {
        guard isActive, let editor else { return }
        let tv = editor.textView
        let host: UIView = editor.view
        if box.superview !== host { host.addSubview(box) }
        host.bringSubviewToFront(box)
        guard let pos = tv.position(from: tv.beginningOfDocument, offset: start) else { box.isHidden = true; return }
        let caret = tv.convert(tv.caretRect(for: pos), to: host)
        let visible = tv.convert(tv.bounds, to: host)
        let bottom = min(visible.maxY, host.keyboardLayoutGuide.layoutFrame.minY)
        guard caret.maxY > visible.minY, caret.minY < bottom else { box.isHidden = true; return }
        let height = CGFloat(rows.isEmpty ? 1 : min(rows.count, Self.visibleRows)) * Self.rowHeight + 8
        let width = min(Self.width, host.bounds.width - 16)
        let x = min(max(8, caret.minX - 8), host.bounds.width - width - 8)
        var y = caret.maxY + 4
        if y + height > bottom, caret.minY - height - 4 >= visible.minY { y = caret.minY - height - 4 }
        box.frame = CGRect(x: x, y: y, width: width, height: height)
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
            // The rows shown are for older text: the move is dropped.
            guard !ranking, !rows.isEmpty else { return }
            let next = key == .down ? min(rows.count - 1, selectedRow + 1) : max(0, selectedRow - 1)
            table.selectRow(at: IndexPath(row: next, section: 0), animated: false, scrollPosition: .none)
            table.scrollToRow(at: IndexPath(row: next, section: 0), at: .none, animated: false)
        case .accept:
            // The list for what was just typed isn't in yet: answer when it is.
            if ranking, let tv = editor?.textView { pendingAccept = (request, tv.selectedRange); return }
            guard !rows.isEmpty else { hide(); return }
            accept(selectedRow)
        case .dismiss:
            hide()
        }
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
        hide()
        editor.wikiInsert(s.insert, start: at)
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
