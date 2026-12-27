import AppKit
import CedricCore
import UniformTypeIdentifiers

/// Check seam (CEDRIC_CHECK=explorerundo): when `capture` is set, the alerts
/// about copies left alone or left unfinished are recorded (title, text)
/// instead of shown. Nil in the app.
@MainActor
enum FolderAlertSink {
    static var capture: ((String, String) -> Void)?
}

/// In-flight sidebar copies. Several drops overlap; closing the sidebar
/// (or opening another folder, which closes this one) cancels them. The
/// box is an associated object so this file can own the tasks: `close()`
/// lives on `FolderSidebar` and already calls `FolderQuickLook.closeIfShowing`.
private final class SidebarCopyTasks: NSObject, @unchecked Sendable {
    nonisolated(unsafe) static var key: UInt8 = 0
    private let lock = NSLock()
    private var tasks: [UUID: Task<Void, Never>] = [:]

    func add(_ id: UUID, _ task: Task<Void, Never>) {
        lock.lock()
        tasks[id] = task
        lock.unlock()
    }

    /// A finished copy drops its handle (astra r31 #8).
    func remove(_ id: UUID) {
        lock.lock()
        tasks[id] = nil
        lock.unlock()
    }

    func cancelAll() {
        lock.lock()
        let all = Array(tasks.values)
        tasks.removeAll()
        lock.unlock()
        for task in all { task.cancel() }
    }

    deinit { cancelAll() }
}

/// The folder sidebar's 0.6.4 explorer features: the filter field, drag
/// and drop, undoable file operations, Quick Look and Open With. The
/// model parts (filter index, move plans, tab bookkeeping) are in
/// CedricCore (FolderFilter.swift, FolderMove.swift) for the iPad port.
extension FolderSidebar {
    // MARK: Filter

    /// ⌘F with the sidebar focused: the box shows and takes the focus.
    func focusFilter() {
        filterVisibility.show()
        updateFilterVisibility()
        window?.makeFirstResponder(filterField)
    }

    /// The header's magnifier button.
    @objc func toggleFilter(_ sender: Any?) {
        let shown = filterVisibility.toggle(hasText: !filterField.stringValue.isEmpty)
        updateFilterVisibility()
        if shown { window?.makeFirstResponder(filterField) } else if window?.firstResponder === filterField.currentEditor() || window?.firstResponder === filterField {
            window?.makeFirstResponder(outline)
        }
    }

    /// Shows or hides the box to match the state (and the text in it).
    func updateFilterVisibility() {
        let visible = filterVisibility.isVisible(hasText: !filterField.stringValue.isEmpty)
        if filterField.isHidden == visible {
            filterField.isHidden = !visible
            needsLayout = true
        }
        filterToggle.state = visible ? .on : .off
        filterToggle.setAccessibilityLabel(visible ? String(localized: "Hide Filter") : String(localized: "Show Filter"))
    }

    /// Esc in the box: the text goes, the box hides, the tree has the focus.
    func escapeFilter() {
        filterVisibility.escape()
        clearFilter()
        window?.makeFirstResponder(outline)
    }

    /// The row's item (a chain's head) of the selected row.
    var selectedRowItem: FolderNode? {
        let row = outline.selectedRow
        return row >= 0 ? outline.item(atRow: row) as? FolderNode : nil
    }

    /// The row context menu's items as they stand for the selected row.
    func contextMenuItems() -> [NSMenuItem] {
        guard let m = outline.menu else { return [] }
        menuNeedsUpdate(m)
        return m.items
    }

    @objc func unfoldRow(_ sender: Any?) {
        guard let head = ((sender as? NSMenuItem)?.representedObject as? FolderNode) ?? selectedRowItem, head.compactAction == .unfold else { return }
        let wasExpanded = outline.isItemExpanded(head)
        let chain = head.unfoldChain()
        refreshRows(below: head)
        if wasExpanded { bulkExpand { for n in chain { outline.expandItem(n) } } }
        onChange?()
    }

    @objc func foldRow(_ sender: Any?) {
        guard let node = ((sender as? NSMenuItem)?.representedObject as? FolderNode) ?? selectedRowItem, node.compactAction == .fold else { return }
        let wasExpanded = outline.isItemExpanded(node)
        _ = node.refoldChain()
        refreshRows(below: node)
        if wasExpanded { outline.expandItem(node) }
        onChange?()
    }

    /// The rows from `node`'s parent row down, listed again from the model.
    private func refreshRows(below node: FolderNode) {
        let parent = node.parent
        let item: Any? = (parent == nil || parent === shownRoot) ? nil : parent?.compactHead
        if item == nil { outline.reloadData() } else { outline.reloadItem(item, reloadChildren: true) }
        let row = outline.row(forItem: node)
        if row >= 0 { outline.selectRowIndexes([row], byExtendingSelection: false) }
    }

    /// Each keystroke in the filter field. The first one reads every name
    /// below the root off the main thread (FolderIndex); later ones filter
    /// that in memory, also off the main thread, and only the newest
    /// result is shown.
    @objc func filterChanged(_ sender: Any?) {
        let q = filterField.stringValue.trimmingCharacters(in: .whitespaces)
        filterStarted = ProcessInfo.processInfo.systemUptime
        filterGeneration += 1
        updateFilterVisibility()
        if q.isEmpty { endFilter(); return }
        if let idx = filterIndex, !indexRefresh.isStale { runFilter(q, idx) } else { buildIndex() }
    }

    /// The text in the field, or nil when it is empty.
    var filterQuery: String? {
        let q = filterField.stringValue.trimmingCharacters(in: .whitespaces)
        return q.isEmpty ? nil : q
    }

    private func buildIndex() {
        // A read under way: its end reads again if a change came in meanwhile.
        guard let token = indexRefresh.start() else { return }
        if filterResult == nil { setFilterStatus(String(localized: "Reading the folder…")) }
        let url = rootURL, hidden = showHidden
        let ref = WeakRef(self)
        DispatchQueue.global(qos: .userInitiated).async {
            let idx = FolderIndex.build(root: url, showHidden: hidden, cancelled: { ref.value == nil })
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let s = ref.value else { return }
                    let again = s.indexRefresh.finish(token)
                    s.filterIndex = idx
                    // Show what was read (better than nothing), then read
                    // again at once if something changed during the read.
                    if let q = s.filterQuery { s.runFilter(q, idx) } else { s.setFilterStatus(nil) }
                    if again, s.filterQuery != nil { s.buildIndex() }
                }
            }
        }
    }

    private func runFilter(_ q: String, _ idx: FolderIndex) {
        let gen = filterGeneration, url = rootURL
        let ref = WeakRef(self)
        let queued = ProcessInfo.processInfo.systemUptime
        filterQueue.async {
            let t0 = ProcessInfo.processInfo.systemUptime
            let result = MainBox(value: FolderFilterResult.make(idx, query: q, rootURL: url))
            let work = (ProcessInfo.processInfo.systemUptime - t0) * 1000, wait = (t0 - queued) * 1000
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let s = ref.value, gen == s.filterGeneration else { return }
                    s.lastFilterWorkMs = work
                    s.lastFilterWaitMs = wait
                    s.showFilter(result.value, truncatedIndex: idx.isTruncated)
                }
            }
        }
    }

    private func showFilter(_ result: FolderFilterResult, truncatedIndex: Bool) {
        let mainStart = ProcessInfo.processInfo.systemUptime
        defer { lastFilterMainMs = (ProcessInfo.processInfo.systemUptime - mainStart) * 1000 }
        if filterResult == nil { expandedBeforeFilter = expandedPaths() }
        let keep = selectedNodes.first?.url
        filterResult = result
        let tA = ProcessInfo.processInfo.systemUptime
        outline.reloadData()
        let tB = ProcessInfo.processInfo.systemUptime
        // Each row once (a folded chain is one row), parents first.
        var opened = Set<ObjectIdentifier>()
        bulkExpand {
            for n in result.expandNodes {
                let head = n.compactHead
                if opened.insert(ObjectIdentifier(head)).inserted { outline.expandItem(head) }
            }
        }
        let tC = ProcessInfo.processInfo.systemUptime
        if let keep { reveal(keep) }
        // Check builds: CEDRIC_FILTER_TRACE=1 prints the main-thread phases.
        if DevEnvironment.values["CEDRIC_FILTER_TRACE"] != nil {
            print(String(format: "filtertrace: reload=%.1f expand=%.1f (%d) rows=%d", (tB - tA) * 1000, (tC - tB) * 1000, opened.count, outline.numberOfRows))
        }
        if result.total == 0 {
            setFilterStatus(String(localized: "No matches"))
        } else if result.shown < result.total {
            setFilterStatus(String(localized: "Showing the first \(result.shown) of \(result.total) matches"))
        } else if truncatedIndex {
            setFilterStatus(String(localized: "Only the first 200,000 items were searched"))
        } else {
            setFilterStatus(nil)
        }
        lastFilterMs = (ProcessInfo.processInfo.systemUptime - filterStarted) * 1000
        onFiltered?()
    }

    /// Expands many rows at once: no animation, and the per-row "changed"
    /// callback (a session save each) only once at the end.
    func bulkExpand(_ body: () -> Void) {
        bulkExpanding = true
        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0
        NSAnimationContext.current.allowsImplicitAnimation = false
        // One update for all the rows (each expansion alone lays out rows).
        outline.beginUpdates()
        body()
        outline.endUpdates()
        NSAnimationContext.endGrouping()
        bulkExpanding = false
    }

    /// The field emptied: the folder's tree again, as it was.
    func endFilter() {
        setFilterStatus(nil)
        guard filterResult != nil else { return }
        let keep = selectedNodes.first?.url
        filterResult = nil
        outline.reloadData()
        let saved = expandedBeforeFilter ?? []
        expandedBeforeFilter = nil
        bulkExpand {
            for rel in saved.sorted(by: { $0.utf8.count < $1.utf8.count }) {
                if let n = root.descendant(rel), n.isLoaded { outline.expandItem(n.compactHead) }
            }
        }
        if let keep { reveal(keep) }
        lastFilterMs = (ProcessInfo.processInfo.systemUptime - filterStarted) * 1000
        onFiltered?()
        onChange?()
    }

    /// Clears the field and shows the folder's tree.
    func clearFilter() {
        filterField.stringValue = ""
        filterGeneration += 1
        endFilter()
        updateFilterVisibility()
    }

    private func setFilterStatus(_ text: String?) {
        let hide = text == nil
        filterStatus.stringValue = text ?? ""
        if filterStatus.isHidden != hide {
            filterStatus.isHidden = hide
            needsLayout = true
        }
    }

    /// FSEvents (or a file operation here): the names read for the filter
    /// are stale. While filtering they are read again, once a burst is
    /// over, and the filter runs again; otherwise on the next keystroke.
    func filterIndexChanged() {
        guard filterIndex != nil || indexRefresh.isBuilding else { return }
        indexRefresh.changed()
        guard filterResult != nil, !indexRefresh.isBuilding else { return }
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(rebuildFilterIndex), object: nil)
        perform(#selector(rebuildFilterIndex), with: nil, afterDelay: 0.4)
    }

    @objc private func rebuildFilterIndex() {
        guard filterQuery != nil, indexRefresh.isStale else { return }
        buildIndex()
    }

    // Filter field keys: ↓ goes to the tree, Return opens the first file.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard control === filterField else { return false }
        switch selector {
        case #selector(NSResponder.cancelOperation(_:)):
            escapeFilter()
            return true
        case #selector(NSResponder.moveDown(_:)):
            window?.makeFirstResponder(outline)
            if outline.selectedRow < 0, outline.numberOfRows > 0 { outline.selectRowIndexes([firstFileRow() ?? 0], byExtendingSelection: false) }
            return true
        case #selector(NSResponder.insertNewline(_:)):
            guard let r = firstFileRow(), let n = outline.item(atRow: r) as? FolderNode else { NSSound.beep(); return true }
            outline.selectRowIndexes([r], byExtendingSelection: false)
            onOpen?(n)
            return true
        default:
            return false
        }
    }

    private func firstFileRow() -> Int? {
        (0..<outline.numberOfRows).first { (outline.item(atRow: $0) as? FolderNode)?.isDirectory == false }
    }

    // MARK: Drag and drop

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        guard renamingNode == nil, let n = (item as? FolderNode)?.compactTail, n !== shownRoot else { return nil }
        return n.url as NSURL
    }

    /// The row a drop on `item` lands in: a folder row itself; a file row
    /// (or the gap beside it) the folder it is in. Nil is the root.
    private func dropHead(_ item: Any?) -> FolderNode? {
        var head = item as? FolderNode
        if let h = head, !h.compactTail.isDirectory { head = h.parent?.compactHead }
        if head === shownRoot { head = nil }
        return head
    }

    private func draggedURLs(_ info: NSDraggingInfo) -> [URL] {
        let opts: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        return (info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: opts) as? [URL]) ?? []
    }

    /// Move inside the tree (⌥ copies); from another app, copy (⌘ moves),
    /// as far as the source allows.
    private func dropOperation(_ info: NSDraggingInfo) -> NSDragOperation {
        let mask = info.draggingSourceOperationMask
        let mods = NSEvent.modifierFlags
        let local = (info.draggingSource as? NSOutlineView) === outline
        let wantMove = local ? !mods.contains(.option) : mods.contains(.command)
        if wantMove, mask.contains(.move) { return .move }
        if mask.contains(.copy) { return .copy }
        if mask.contains(.move) { return .move }
        if mask.contains(.generic) { return local ? .move : .copy }
        return []
    }

    private static func isFolder(_ url: URL) -> Bool {
        guard let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey]) else { return false }
        return v.isDirectory == true && v.isPackage != true && v.isSymbolicLink != true
    }

    private func dropPlan(_ info: NSDraggingInfo, into dest: URL) -> (FolderMove.Plan, NSDragOperation) {
        let op = dropOperation(info)
        guard op != [] else { return (FolderMove.Plan(steps: [], unchanged: [], refused: []), []) }
        let sources = draggedURLs(info).map { (url: $0, isDirectory: Self.isFolder($0)) }
        return (FolderMove.plan(sources, into: dest, copy: op == .copy), op)
    }

    func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem item: Any?,
                     proposedChildIndex index: Int) -> NSDragOperation {
        let head = dropHead(item)
        let dest = head?.compactTail ?? shownRoot
        guard dest.isDirectory, dest.loadError == nil else { return [] }
        outlineView.setDropItem(head, dropChildIndex: NSOutlineViewDropOnItemIndex)
        let (plan, op) = dropPlan(info, into: dest.url)
        return plan.steps.isEmpty ? [] : op
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        let head = dropHead(item)
        let dest = head?.compactTail ?? shownRoot
        let (plan, op) = dropPlan(info, into: dest.url)
        if op == .copy { performCopies(plan.steps) } else { performMoves(plan.steps, name: String(localized: "Move")) }
        if !plan.refused.isEmpty { showRefusals(plan.refused) }
        return !plan.steps.isEmpty
    }

    private func showRefusals(_ refused: [FolderMove.Refusal]) {
        let lines = refused.map { r -> String in
            switch r {
            case .intoItself(let n): return String(localized: "“\(n)” can’t be moved into itself.")
            case .nameInUse(let n): return String(localized: "An item named “\(n)” is already there.")
            case .duplicateName(let n): return String(localized: "More than one item is named “\(n)”.")
            }
        }
        let alert = NSAlert()
        alert.messageText = refused.count == 1 ? String(localized: "An item wasn’t moved.") : String(localized: "Some items weren’t moved.")
        alert.informativeText = lines.joined(separator: "\n")
        if let w = window { alert.beginSheetModal(for: w) } else { alert.runModal() }
    }

    // MARK: Moves, copies and their undo

    /// Moves each step's item (never replacing anything). Open tabs follow
    /// the items they show (`onMove`), with their unsaved edits; ⌘Z in the
    /// tree moves them back. An item on another volume is copied instead,
    /// and the original is left where it was.
    @discardableResult
    func performMoves(_ steps: [FolderMove.Step], name: String, reveal: Bool = true) -> [FolderMove.Step] {
        guard !steps.isEmpty else { return [] }
        onPrepareFileOperation?()
        var moved: [FolderMove.Step] = [], crossVolume: [FolderMove.Step] = [], errors: [Error] = []
        for st in steps {
            // A link to a folder moves as a link, but the tabs opened through it are inside it (astra-194).
            var folder: ObjCBool = false
            let holdsTabs = st.isDirectory || (FileManager.default.fileExists(atPath: st.source.path, isDirectory: &folder) && folder.boolValue)
            do {
                try FolderMove.move(st.source, to: st.destination)
                moved.append(FolderMove.Step(source: st.source, destination: st.destination, isDirectory: holdsTabs))
            } catch let e as NSError where e.domain == NSPOSIXErrorDomain && e.code == Int(EXDEV) {
                crossVolume.append(st)
            } catch { errors.append(error) }
        }
        if !moved.isEmpty {
            onMove?(moved)
            fileUndo.registerUndo(withTarget: self) { s in
                MainActor.assumeIsolated { _ = s.performMoves(FolderMove.reversed(moved), name: name, reveal: false) }
            }
            fileUndo.setActionName(name)
        }
        afterChange(moved, reveal: reveal)
        if let e = errors.first { showError(e) }
        if !crossVolume.isEmpty { performCopies(crossVolume) }
        return moved
    }

    /// Undo for a move done elsewhere (an inline rename): moves it back.
    func registerUndoMove(_ steps: [FolderMove.Step], name: String) {
        fileUndo.registerUndo(withTarget: self) { s in
            MainActor.assumeIsolated { _ = s.performMoves(FolderMove.reversed(steps), name: name, reveal: false) }
        }
        fileUndo.setActionName(name)
    }

    /// Copies each step's item (a folder with all it holds); ⌘Z moves the
    /// copies to the Trash. Returns immediately: the copy runs off the main
    /// actor, then undo, reload and the first error are applied here.
    /// A new drop does not cancel one already running.
    ///
    /// Undo covers only what `copyRecorded` created, each item with its file
    /// identity from the moment it was made. Closing or switching the folder
    /// mid-copy cancels the copy: the partial copy is reported to the user in
    /// an alert (the old sidebar's undo is discarded with it, so an undo entry
    /// could not be relied on), and undo is still registered when this
    /// sidebar is alive.
    func performCopies(_ steps: [FolderMove.Step]) {
        guard !steps.isEmpty else { return }
        onPrepareFileOperation?()
        let id = UUID()
        let task = Task { @MainActor [weak self] in
            let record = await FolderMove.copyRecorded(steps)
            let partials = FolderMove.partials(of: record)
            guard let self else {
                Self.reportPartialCopies(partials, window: nil)
                return
            }
            if let box = objc_getAssociatedObject(self, &SidebarCopyTasks.key) as? SidebarCopyTasks { box.remove(id) }
            let changed = record.created.map(\.step)
            if !record.created.isEmpty { self.registerUndoCopy(record.created) }
            self.afterChange(changed, reveal: true)
            if let e = record.outcome.firstError { self.showError(e) }
            Self.reportPartialCopies(partials, window: self.window)
        }
        if let box = objc_getAssociatedObject(self, &SidebarCopyTasks.key) as? SidebarCopyTasks {
            box.add(id, task)
        } else {
            let box = SidebarCopyTasks()
            box.add(id, task)
            objc_setAssociatedObject(self, &SidebarCopyTasks.key, box, .OBJC_ASSOCIATION_RETAIN)
        }
    }

    /// Tells the user which items a cancelled or failed copy left half done.
    private static func reportPartialCopies(_ partials: [FolderMove.Step], window: NSWindow?) {
        guard !partials.isEmpty else { return }
        let alert = NSAlert()
        alert.messageText = partials.count == 1 ? String(localized: "A copy was left unfinished.") : String(localized: "Some copies were left unfinished.")
        let lines = partials.map { "“\($0.destination.lastPathComponent)” in “\($0.destination.deletingLastPathComponent().path)”" }
        alert.informativeText = String(localized: "The part already copied was kept:") + "\n" + lines.joined(separator: "\n")
        if let capture = FolderAlertSink.capture { capture(alert.messageText, alert.informativeText); return }
        if let window { alert.beginSheetModal(for: window) } else { alert.runModal() }
    }

    /// Tells the user which items Undo Copy did not move to the Trash and why.
    private func reportLeftAlone(_ left: [FolderMove.LeftAlone]) {
        guard !left.isEmpty else { return }
        let alert = NSAlert()
        alert.messageText = left.count == 1 ? String(localized: "An item was left alone.") : String(localized: "Some items were left alone.")
        let lines = left.map { l -> String in
            let name = l.step.destination.lastPathComponent
            switch l.reason {
            case .missing: return String(localized: "“\(name)” is no longer where it was copied to.")
            case .replaced: return String(localized: "“\(name)” is not the item that was copied.")
            }
        }
        alert.informativeText = String(localized: "Undo Copy only moves the items it copied to the Trash.") + "\n" + lines.joined(separator: "\n")
        if let capture = FolderAlertSink.capture { capture(alert.messageText, alert.informativeText); return }
        if let w = window { alert.beginSheetModal(for: w) } else { alert.runModal() }
    }

    private func registerUndoCopy(_ copies: [FolderMove.CreatedCopy]) {
        fileUndo.registerUndo(withTarget: self) { s in
            MainActor.assumeIsolated { s.undoCopy(copies) }
        }
        fileUndo.setActionName(String(localized: "Copy"))
    }

    /// Undo Copy: trashes each copy that is still the item the copy made;
    /// anything else (renamed away, replaced, deleted) is left alone and
    /// reported. The path alone is never enough.
    private func undoCopy(_ copies: [FolderMove.CreatedCopy]) {
        let check = FolderMove.verifyForUndo(copies)
        reportLeftAlone(check.leftAlone)
        var expected: [URL: FileIdentity] = [:]
        for c in check.safe { expected[c.step.destination] = c.identity }
        trash(check.safe.map { (url: $0.step.destination, directory: $0.step.isDirectory) }, expected: expected)
    }

    /// Lists the folders the steps touched and selects the first item moved.
    private func afterChange(_ steps: [FolderMove.Step], reveal: Bool) {
        guard !steps.isEmpty else { return }
        quickOpen?.markStale()
        for st in steps {
            reloadParent(of: st.source)
            reloadParent(of: st.destination)
        }
        if reveal, let first = steps.first?.destination, filterResult == nil,
           let rel = FolderTree.relativePath(of: first.deletingLastPathComponent(), in: rootURL),
           let parent = root.descendant(rel) {
            folderOpenPath = nil
            cancelFolderReveal()
            pendingReveal = first
            if parent !== root { outline.expandItem(parent.compactHead) }
        }
    }

    /// Moves `items` to the Trash (never a permanent delete); ⌘Z puts them back.
    /// With `expected`, an item is trashed only if it is still the file of
    /// that identity (Undo Copy); the rest are left alone and reported.
    func trash(_ requested: [(url: URL, directory: Bool)], expected: [URL: FileIdentity] = [:]) {
        var left: [FolderMove.LeftAlone] = []
        let items = requested.filter { i in
            guard let id = expected[i.url] else { return true }
            guard let why = FolderMove.identityMismatch(i.url, expected: id) else { return true }
            left.append(FolderMove.LeftAlone(step: FolderMove.Step(source: i.url, destination: i.url, isDirectory: i.directory), reason: why))
            return false
        }
        reportLeftAlone(left)
        guard !items.isEmpty else { return }
        onPrepareFileOperation?()
        NSWorkspace.shared.recycle(items.map(\.url)) { [weak self] moved, error in
            MainActor.assumeIsolated {
                guard let self else { return }
                var put: [FolderMove.Step] = []
                for i in items {
                    guard let trashed = moved[i.url] else { continue }
                    self.onTrash?(i.url, i.directory)
                    put.append(FolderMove.Step(source: i.url, destination: trashed, isDirectory: i.directory))
                    self.reloadParent(of: i.url)
                }
                self.quickOpen?.markStale()
                if !put.isEmpty {
                    self.fileUndo.registerUndo(withTarget: self) { s in MainActor.assumeIsolated { s.putBack(put, expected: expected) } }
                    self.fileUndo.setActionName(String(localized: "Move to Trash"))
                }
                if put.count < items.count {
                    self.showError(error ?? NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError,
                                                    userInfo: [NSLocalizedDescriptionKey: String(localized: "The item could not be moved to Trash.")]))
                }
            }
        }
    }

    /// Undo of Move to Trash: each item back where it was (if nothing has
    /// taken its name meanwhile); its tabs lose the "deleted" bar.
    /// `expected` (from Undo Copy) names the files that were copied: a trashed
    /// item that is no longer that file is not put back, and the item put back
    /// is trashed again by a redo only if it is still that file.
    func putBack(_ put: [FolderMove.Step], expected: [URL: FileIdentity] = [:]) {
        var back: [FolderMove.Step] = [], errors: [Error] = []
        var left: [FolderMove.LeftAlone] = []
        for st in put {
            if let id = expected[st.source], let why = FolderMove.identityMismatch(st.destination, expected: id) {
                left.append(FolderMove.LeftAlone(step: st, reason: why))
                continue
            }
            do { try FolderMove.move(st.destination, to: st.source); back.append(st) } catch { errors.append(error) }
        }
        reportLeftAlone(left)
        for st in back {
            onRename?(st.source, st.source, st.isDirectory)
            reloadParent(of: st.source)
        }
        if !back.isEmpty {
            fileUndo.registerUndo(withTarget: self) { s in
                MainActor.assumeIsolated { s.trash(back.map { (url: $0.source, directory: $0.isDirectory) }, expected: expected) }
            }
            fileUndo.setActionName(String(localized: "Move to Trash"))
            quickOpen?.markStale()
        }
        if let e = errors.first { showError(e) }
    }

    // MARK: Quick Look and Open With

    func toggleQuickLook() {
        FolderQuickLook.toggle(self)
    }

    @objc func quickLookItem(_ sender: Any?) { toggleQuickLook() }

    /// Open With: the apps that open the file, the default one first.
    func openWithMenu(for url: URL) -> NSMenu {
        let menu = NSMenu()
        let ws = NSWorkspace.shared
        let def = ws.urlForApplication(toOpen: url)
        var seen = Set<String>()
        var apps: [URL] = []
        for a in ([def].compactMap { $0 } + ws.urlsForApplications(toOpen: url)) where seen.insert(a.standardizedFileURL.path).inserted {
            apps.append(a)
        }
        let rest = apps.dropFirst(def == nil ? 0 : 1).sorted { Self.appName($0).localizedStandardCompare(Self.appName($1)) == .orderedAscending }
        let ordered = (def == nil ? [] : [apps[0]]) + rest
        for (i, app) in ordered.prefix(30).enumerated() {
            let title = i == 0 && def != nil ? String(localized: "\(Self.appName(app)) (default)") : Self.appName(app)
            let item = NSMenuItem(title: title, action: #selector(openWith(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = [url, app]
            let icon = ws.icon(forFile: app.path)
            icon.size = NSSize(width: 16, height: 16)
            item.image = icon
            menu.addItem(item)
            if i == 0 && def != nil && ordered.count > 1 { menu.addItem(.separator()) }
        }
        if ordered.isEmpty {
            let none = NSMenuItem(title: String(localized: "No Apps"), action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        }
        return menu
    }

    private static func appName(_ app: URL) -> String {
        let n = FileManager.default.displayName(atPath: app.path)
        return n.hasSuffix(".app") ? String(n.dropLast(4)) : n
    }

    @objc func openWith(_ sender: NSMenuItem) {
        guard let pair = sender.representedObject as? [URL], pair.count == 2 else { return }
        NSWorkspace.shared.open([pair[0]], withApplicationAt: pair[1], configuration: NSWorkspace.OpenConfiguration()) { _, error in
            guard let error else { return }
            DispatchQueue.main.async { NSAlert(error: error).runModal() }
        }
    }
}

// MARK: - Undo in the tree

extension FolderOutlineView: NSMenuItemValidation {
    /// Edit › Undo / Redo while the tree has focus: its file operations.
    @objc func undo(_ sender: Any?) { if fileUndo?.canUndo == true { fileUndo?.undo() } else { NSSound.beep() } }
    @objc func redo(_ sender: Any?) { if fileUndo?.canRedo == true { fileUndo?.redo() } else { NSSound.beep() } }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(undo(_:)):
            item.title = fileUndo?.undoMenuItemTitle ?? String(localized: "Undo")
            return fileUndo?.canUndo == true
        case #selector(redo(_:)):
            item.title = fileUndo?.redoMenuItemTitle ?? String(localized: "Redo")
            return fileUndo?.canRedo == true
        default:
            return true
        }
    }
}

// MARK: - Finder icons

/// Finder's icons for the tree's rows (0.6.4), replacing the SF Symbols:
/// `NSWorkspace.icon(for:)` by type (one image per file extension, one
/// for folders), and by path for packages and links (an app's own icon).
/// Drawn at 16 pt (2x) off the main thread: a listing draws the icons its
/// rows need before it lands (`warm`), so rows don't flash in empty.
final class FolderIcons: @unchecked Sendable {
    static let shared = FolderIcons()
    private let lock = NSLock()
    private var cache: [String: NSImage] = [:]
    private var waiting: [String: [@MainActor (NSImage) -> Void]] = [:]
    private let queue = DispatchQueue(label: "cedric.folder-icons", qos: .userInitiated)
    /// Per-path icons kept (packages, links); past it they are drawn again.
    private let pathLimit = 500
    private var pathCount = 0

    /// Whether an extension names a package type: a Launch Services
    /// lookup, so once per extension.
    private static let packageLock = NSLock()
    nonisolated(unsafe) private static var packageExt: [String: Bool] = [:]

    static func isPackageExtension(_ ext: String) -> Bool {
        packageLock.lock()
        if let known = packageExt[ext] { packageLock.unlock(); return known }
        packageLock.unlock()
        let pkg = UTType(filenameExtension: ext)?.conforms(to: .package) ?? false
        packageLock.lock(); packageExt[ext] = pkg; packageLock.unlock()
        return pkg
    }

    static func key(_ e: FolderEntry, _ url: URL) -> String {
        if e.isSymlink { return "path:" + url.path }
        if e.isDirectory { return "folder" }
        let ext = (e.name as NSString).pathExtension.lowercased()
        guard !ext.isEmpty else { return "ext:" }
        if isPackageExtension(ext) { return "path:" + url.path }
        return "ext:" + ext
    }

    private static func render(_ key: String) -> NSImage {
        let ws = NSWorkspace.shared
        let base: NSImage
        if key == "folder" {
            base = ws.icon(for: .folder)
        } else if key.hasPrefix("path:") {
            base = ws.icon(forFile: String(key.dropFirst(5)))
        } else {
            let ext = String(key.dropFirst(4))
            base = ws.icon(for: ext.isEmpty ? .data : UTType(filenameExtension: ext) ?? .data)
        }
        let px = 32
        let out = NSImage(size: NSSize(width: 16, height: 16))
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let ctx = NSGraphicsContext(bitmapImageRep: rep) else {
            base.size = NSSize(width: 16, height: 16)
            return base
        }
        // The context made from the rep draws in pixels: fill all 32 x 32,
        // then mark the rep as 16 pt (2x).
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        ctx.imageInterpolation = .high
        base.draw(in: NSRect(x: 0, y: 0, width: px, height: px), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        rep.size = NSSize(width: 16, height: 16)
        out.addRepresentation(rep)
        return out
    }

    private func store(_ key: String, _ image: NSImage) {
        if key.hasPrefix("path:") {
            if pathCount >= pathLimit { return }
            pathCount += 1
        }
        cache[key] = image
    }

    /// Draws the icons `entries` (a listing of `dir`) need that aren't
    /// cached. Call off the main thread.
    func warm(_ entries: [FolderEntry], in dir: URL) {
        var keys: [String] = []
        var seen = Set<String>()
        lock.lock()
        for e in entries {
            let k = Self.key(e, dir.appendingPathComponent(e.name))
            if cache[k] == nil, seen.insert(k).inserted { keys.append(k) }
        }
        lock.unlock()
        for k in keys.prefix(200) {
            let img = Self.render(k)
            lock.lock(); store(k, img); lock.unlock()
        }
    }

    /// The icon for a row, or nil if it isn't drawn yet: then `ready` gets
    /// it on the main thread once it is.
    @MainActor
    func icon(for e: FolderEntry, at url: URL, ready: @escaping @MainActor (NSImage) -> Void) -> NSImage? {
        let k = Self.key(e, url)
        lock.lock()
        if let img = cache[k] { lock.unlock(); return img }
        let first = waiting[k] == nil
        waiting[k, default: []].append(ready)
        lock.unlock()
        if first {
            queue.async { [self] in
                let img = Self.render(k)
                lock.lock()
                store(k, img)
                let calls = waiting.removeValue(forKey: k) ?? []
                lock.unlock()
                let box = MainBox(value: (img, calls))
                DispatchQueue.main.async { MainActor.assumeIsolated { for c in box.value.1 { c(box.value.0) } } }
            }
        }
        return nil
    }
}

// MARK: - Quick Look

/// Space in the tree: Quick Look on the selected rows (QLPreviewPanel).
/// QuickLookUI is loaded on first use (dlopen), so the app doesn't link
/// it and launch doesn't pay for it; the panel finds the tree through the
/// responder chain (FolderOutlineView's acceptsPreviewPanelControl).
@MainActor
enum FolderQuickLook {
    weak static var source: FolderSidebar?
    private static var loaded = false
    private static let dataSource = FolderQuickLookSource()

    private static func panelClass() -> AnyObject? {
        if !loaded {
            loaded = true
            _ = dlopen("/System/Library/Frameworks/QuickLookUI.framework/QuickLookUI", RTLD_LAZY)
            if let p = objc_getProtocol("QLPreviewPanelDataSource") { class_addProtocol(FolderQuickLookSource.self, p) }
        }
        return NSClassFromString("QLPreviewPanel")
    }

    private static func panel(create: Bool) -> NSPanel? {
        guard let c = panelClass() else { return nil }
        // sharedPreviewPanelExists returns a BOOL: NO comes back as nil.
        if !create, c.perform(NSSelectorFromString("sharedPreviewPanelExists")) == nil { return nil }
        return c.perform(NSSelectorFromString("sharedPreviewPanel"))?.takeUnretainedValue() as? NSPanel
    }

    static func toggle(_ sidebar: FolderSidebar) {
        guard !sidebar.selectedNodes.isEmpty || panel(create: false)?.isVisible == true else { NSSound.beep(); return }
        source = sidebar
        guard let p = panel(create: true) else { NSSound.beep(); return }
        if p.isVisible { p.orderOut(nil) } else {
            sidebar.window?.makeFirstResponder(sidebar.outline)
            p.makeKeyAndOrderFront(nil)
        }
    }

    static func begin(_ panel: AnyObject?) {
        (panel as? NSObject)?.setValue(dataSource, forKey: "dataSource")
    }

    static func end(_ panel: AnyObject?) {
        (panel as? NSObject)?.setValue(nil, forKey: "dataSource")
    }

    static func selectionChanged(_ sidebar: FolderSidebar) {
        guard source === sidebar, let p = panel(create: false), p.isVisible else { return }
        _ = p.perform(NSSelectorFromString("reloadData"))
    }

    static func closeIfShowing(_ sidebar: FolderSidebar) {
        // `FolderSidebar.close()` always comes here: Close Folder, and
        // `openFolder` before it replaces the root. Cancel copies then.
        // Releasing the sidebar without `close()` cancels from the box's deinit.
        (objc_getAssociatedObject(sidebar, &SidebarCopyTasks.key) as? SidebarCopyTasks)?.cancelAll()
        guard source === sidebar else { return }
        if let p = panel(create: false), p.isVisible { p.orderOut(nil) }
        source = nil
    }

    static var items: [URL] { source?.selectedNodes.map(\.url) ?? [] }
}

/// QLPreviewPanelDataSource, by its selectors (the protocol is added at
/// run time once QuickLookUI is loaded).
final class FolderQuickLookSource: NSObject {
    @objc(numberOfPreviewItemsInPreviewPanel:)
    func numberOfPreviewItems(_ panel: AnyObject?) -> Int {
        MainActor.assumeIsolated { FolderQuickLook.items.count }
    }

    @objc(previewPanel:previewItemAtIndex:)
    func previewItem(_ panel: AnyObject?, at index: Int) -> NSURL? {
        let url: URL? = MainActor.assumeIsolated {
            let items = FolderQuickLook.items
            return index >= 0 && index < items.count ? items[index] : nil
        }
        return url.map { $0 as NSURL }
    }
}
