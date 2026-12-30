import AppKit
import CedricCore

/// Check seam (CEDRIC_CHECK=aliasreveal): when set, the Finder reveal of an
/// alias's target and the dead-alias alert are recorded instead of shown.
/// Nil in the app.
@MainActor
enum FolderAliasSink {
    static var finderReveal: ((URL) -> Void)?
    static var deadAlert: ((String) -> Void)?
    static func revealInFinder(_ url: URL) {
        if let capture = finderReveal { capture(url); return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
    static func alert(_ message: String) {
        if let capture = deadAlert { capture(message); return }
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = message
        alert.runModal()
    }
}

/// The folder sidebar (0.2.0): File › Open Folder… (⇧⌘O) and View › Show
/// Folder Sidebar (⌃⌘1). One app-wide sidebar, docked at the left of the
/// selected tab's split and re-docked when another tab becomes key, like
/// Find in Files (plan-0.2.0.md §6). Nothing exists until a folder is
/// opened: no view, no listing, no FSEvents stream; a folder saved in the
/// session with the sidebar hidden is only remembered (`pendingFolder`).
extension AppDelegate {
    @objc func openFolderMenu(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Open Folder")
        if let dir = FolderSidebar.shared?.rootURL ?? currentTab?.doc.fileURL?.deletingLastPathComponent() { panel.directoryURL = dir }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        openFolder(url)
    }

    @objc func toggleFolderSidebarMenu(_ sender: Any?) {
        if let s = FolderSidebar.shared {
            if s.isShown { s.hide() }
            else { dockFolder(s) }
            scheduleSessionSave()
        } else if let p = FolderSidebar.pendingFolder {
            // Saved in the session while hidden: built now, on first use.
            openFolder(URL(fileURLWithPath: p.path, isDirectory: true), state: p)
        }
    }

    /// Whether some tab can hold the folder sidebar: a text tab, or a PDF,
    /// picture or Office tab.
    var canDockFolder: Bool { (currentTab ?? tabs.last) != nil || viewerTabs.contains { $0.canHoldSidebar } }

    /// Shows the sidebar in the tab in front, a viewer tab included, else in
    /// the last text tab, else in the last viewer tab.
    func dockFolder(_ s: FolderSidebar) {
        if let viewer = currentViewerTab, viewer.canHoldSidebar { s.show(in: viewer) }
        else if let tab = currentTab ?? tabs.last { s.show(in: tab) }
        else if let viewer = viewerTabs.last(where: { $0.canHoldSidebar }) { s.show(in: viewer) }
    }

    /// The file in the selected tab (a text tab or a viewer tab); nil when
    /// untitled.
    var currentFileURL: URL? { currentTab?.doc.fileURL ?? currentViewerTab?.fileURL }

    /// File › Open Enclosing Folder (⌥⇧⌘O): the folder holding the tab's
    /// file opens in the sidebar, with the file selected.
    @objc func openEnclosingFolderMenu(_ sender: Any?) {
        guard let file = currentFileURL, let dir = FolderTree.enclosingFolder(of: file) else { NSSound.beep(); return }
        openFolder(dir, reveal: file)
    }

    /// File › Reveal in Finder: the tab's file selected in a Finder window.
    @objc func revealFileInFinderMenu(_ sender: Any?) {
        guard let file = currentFileURL else { NSSound.beep(); return }
        PreviewLinkLog.reveal(file)
    }

    func validateFolderItem(_ item: NSMenuItem) -> Bool? {
        switch item.action {
        case #selector(openFolderMenu(_:)): return true
        case #selector(openEnclosingFolderMenu(_:)):
            return FolderTree.enclosingFolder(of: currentFileURL) != nil && canDockFolder
        case #selector(revealFileInFinderMenu(_:)): return currentFileURL != nil
        case #selector(openInTerminalMenu(_:)): return TerminalHere.folder(forDocument: currentFileURL) != nil
        case #selector(toggleFolderSidebarMenu(_:)):
            setShowHide(item, shown: FolderSidebar.shared?.isShown == true,
                        show: String(localized: "Show Folder Sidebar"), hide: String(localized: "Hide Folder Sidebar"))
            return (FolderSidebar.shared != nil || FolderSidebar.pendingFolder != nil) && (currentViewerTab != nil || (currentTab ?? tabs.last) != nil)
        default: return nil
        }
    }

    /// A folder (not a package): opened in the sidebar rather than as a file.
    static func isFolder(_ url: URL) -> Bool {
        guard let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]) else { return false }
        return v.isDirectory == true && v.isPackage != true
    }

    /// Opens `url` in the folder sidebar (replacing the folder open before)
    /// and shows it in the selected tab. `state`: restoring a session.
    /// `reveal`: a file to select once the folder is listed; if nil, the front tab's file is selected when it is inside the folder.
    /// `dock`: shows the sidebar in a given tab instead (text or viewer);
    /// false if that tab has gone, and the selected tab is used.
    func openFolder(_ url: URL, state: SessionFolder? = nil, reveal: URL? = nil, dock: ((FolderSidebar) -> Bool)? = nil) {
        // At launch (a folder dropped on the Dock icon, CEDRIC_OPEN): after
        // the first frame, once the window's tab exists.
        guard AfterFirstFrame.passed, dock != nil || canDockFolder else {
            AfterFirstFrame.run { [weak self] in
                guard let self, AfterFirstFrame.passed, dock != nil || self.canDockFolder else { return }
                self.openFolder(url, state: state, reveal: reveal, dock: dock)
            }
            return
        }
        FolderSidebar.shared?.close()
        FolderSidebar.pendingFolder = nil
        let s = FolderSidebar(root: url.standardizedFileURL, state: state)
        FolderSidebar.shared = s
        if let reveal, let path = FolderTree.relativePath(of: reveal, in: s.rootURL) {
            s.folderOpenPath = { path }
        } else {
            s.folderOpenPath = { [weak self, weak s] in
                guard let s, let file = reveal ?? self?.currentFileURL else { return nil }
                return s.pathForFolderOpen(file)
            }
        }
        s.onOpen = { [weak self] node in self?.openFromFolder(node) }
        s.onCreateFile = { [weak self] node in self?.openFromFolder(node, asText: true) }
        s.onChange = { [weak self] in self?.scheduleSessionSave() }
        s.onClose = { [weak self] in self?.closeFolder() }
        s.onOpenEnclosing = { [weak self] file in
            guard let dir = FolderTree.enclosingFolder(of: file) else { return }
            self?.openFolder(dir, reveal: file)
        }
        s.onRename = { [weak self] old, new, directory in self?.folderItemRenamed(old, to: new, directory: directory) }
        s.onTrash = { [weak self] url, directory in self?.folderItemTrashed(url, directory: directory) }
        // A drag in the tree (and its undo): open tabs follow, unsaved edits kept.
        s.onMove = { [weak self] steps in
            for st in steps { self?.folderItemRenamed(st.source, to: st.destination, directory: st.isDirectory) }
        }
        s.onPrepareFileOperation = { [weak self] in self?.finishRestore() }
        s.onFindInFolder = { [weak self] dir in
            guard let self else { return }
            self.findInFilesMenu(nil)
            self.findInFiles?.showFolder(dir.path)
        }
        if state?.visible ?? true, dock?(s) != true { dockFolder(s) }
        // Backlinks and Tags panes follow the new folder (the notification);
        // an open `[[` list goes (wikiFolderChanged).
        NotificationCenter.default.post(name: WikiNotes.didChange, object: nil)
        tabs.forEach { $0.wikiFolderChanged() }
        scheduleSessionSave()
    }

    // MARK: Opening a file from outside the app (0.6.1)

    /// Opens files the user opened from outside the app: File › Open,
    /// Open Recent, Finder / Open With / a file dropped on the Dock icon
    /// (`application(_:open:)`, and the files a launch was given there,
    /// with CEDRIC_OPEN in check builds: the same loop), a file dropped on
    /// a window or its text (`FileDrop.open`) and the cedric script
    /// (`cedric://open?path=`). Opens from inside the app (a sidebar
    /// click, Quick Open, wiki and preview links, Find in Files, the owl,
    /// Replace in Files, session restore) call `open` and never switch.
    ///
    /// The decision (0.6.1 bug 1, `FolderTree.folderToSwitchTo`): the
    /// folder sidebar switches to the file's folder, the file selected
    /// once it is listed, only when a folder is loaded AND its sidebar is
    /// shown (hidden, only remembered from the session, or none: nothing
    /// is loaded, the 0.2.0 rule) AND the file is a regular file outside
    /// the loaded folder (links resolved on both sides: a path through a
    /// link into the folder is inside). Then the sidebar docks in the
    /// file's own tab (a text tab, a PDF, image, Office or certificate
    /// tab, or a big file's tab once its background read is done). A
    /// refused or failed open switches nothing; other tabs and unsaved
    /// text are untouched. A file already open, opened again from
    /// outside, switches too (its tab comes to the front).
    ///
    /// Several files at once: each immediate open (its tab up at once,
    /// text or viewer) hands its switch to the batch, which runs only the
    /// last one's once every file is submitted. A file read in the
    /// background switches again when its tab comes to the front; if that
    /// read fails, the sidebar stays on the last immediate file's folder.
    func openFromOutside(_ urls: [URL]) {
        var lastImmediate: (() -> Void)?
        for url in urls {
            openFromOutside(url, immediate: { lastImmediate = $0 })
        }
        lastImmediate?()
    }

    /// `immediate`: given the folder switch for a tab that is up at once
    /// (to run it later); without it, the switch runs now.
    @discardableResult
    func openFromOutside(_ url: URL, immediate: ((@escaping () -> Void) -> Void)? = nil,
                         then: ((EditorWindowController) -> Void)? = nil,
                         failed: (() -> Void)? = nil) -> EditorWindowController? {
        let std = url.standardizedFileURL
        // `then` runs inside `open` for a tab made (or brought forward) at once.
        var inOpen = true
        let tab = open(url, background: true, then: { [weak self] tab in
            let doSwitch: () -> Void = { [weak self, weak tab] in
                guard let self, let tab else { return }
                self.switchFolder(forOutsideOpenOf: tab.doc.fileURL ?? std) { [weak tab] s in
                    guard let tab, self.tabs.contains(where: { $0 === tab }) else { return false }
                    s.show(in: tab)
                    return true
                }
            }
            if inOpen, let immediate { immediate(doSwitch) } else { doSwitch() }
            then?(tab)
        }, failed: failed)
        inOpen = false
        // A viewer tab (made now, or brought to the front): no `then`.
        if tab == nil, backgroundOpens[std] == nil, let viewer = viewerTab(for: std) {
            let doSwitch: () -> Void = { [weak self] in
                self?.switchFolder(forOutsideOpenOf: viewer.fileURL) { [weak self] s in
                    guard let self, let v = self.viewerTab(for: std), v === viewer, v.canHoldSidebar else { return false }
                    s.show(in: v)
                    return true
                }
            }
            if let immediate { immediate(doSwitch) } else { doSwitch() }
        }
        return tab
    }

    /// `file`'s tab is there: switches the sidebar to its folder if
    /// `FolderTree.folderToSwitchTo` says so. At launch, after the first
    /// frame, once a sidebar saved in the session is rebuilt (its
    /// `restoreFolder` block is queued before the launch's files open).
    private func switchFolder(forOutsideOpenOf file: URL, dock: @escaping (FolderSidebar) -> Bool) {
        guard AfterFirstFrame.passed else {
            AfterFirstFrame.run { [weak self] in self?.switchFolder(forOutsideOpenOf: file, dock: dock) }
            return
        }
        guard let s = FolderSidebar.shared,
              let dir = FolderTree.folderToSwitchTo(opening: file, loadedRoot: s.rootURL, sidebarShown: s.isShown) else { return }
        openFolder(dir, reveal: file, dock: dock)
    }

    func closeFolder() {
        FolderSidebar.shared?.close()
        FolderSidebar.shared = nil
        FolderSidebar.pendingFolder = nil
        NotificationCenter.default.post(name: WikiNotes.didChange, object: nil)
        tabs.forEach { $0.wikiFolderChanged() }
        if let t = currentTab { t.window?.makeFirstResponder(t.textView) }
        scheduleSessionSave()
    }

    func openFromFolder(_ node: FolderNode, asText: Bool = false) {
        guard let s = FolderSidebar.shared else { return }
        guard node.entry.isAlias else {
            openFileFromFolder(node.url, asText: asText, sidebar: s)
            return
        }
        followAlias(node.url, sidebar: s) { [weak self] target in self?.openFileFromFolder(target, asText: asText, sidebar: s) }
    }

    /// Opens what a Finder alias points to: `open` gets a file or package; a folder is selected in `sidebar`'s tree,
    /// or shown in Finder when it isn't there (or there is no sidebar).
    func followAlias(_ alias: URL, sidebar: FolderSidebar?, open: @escaping @MainActor (URL) -> Void) {
        FolderAliasOpen.resolve(alias) { outcome in
            MainActor.assumeIsolated {
                guard FolderSidebar.shared === sidebar else { return }
                switch outcome {
                case .open(let target):
                    open(target)
                case .revealFolder(let target):
                    if let s = sidebar, s.isShown, let request = FolderAliasOpen.revealRequest(
                        target: target, root: s.rootURL, filterActive: s.filterResult != nil
                    ) {
                        s.revealFolder(request, fallbackTarget: target)
                    } else {
                        FolderAliasSink.revealInFinder(target)
                    }
                case .dead(let alias):
                    FolderAliasSink.alert(String(localized: "The original item for the alias “\(alias.lastPathComponent)” can’t be found."))
                case .noAnswer(let alias):
                    FolderAliasSink.alert(String(localized: "The disk with the original item for the alias “\(alias.lastPathComponent)” isn’t answering. Try again in a moment."))
                }
            }
        }
    }

    private func openFileFromFolder(_ url: URL, asText: Bool, sidebar s: FolderSidebar) {
        // Keep the tree beside the file it opened (the tab may not become
        // key when the app isn't active). A big file is read in the
        // background: the same when its tab comes.
        let beside: (EditorWindowController) -> Void = { tab in
            guard FolderSidebar.shared === s, s.isShown else { return }
            OpenSignpost.interval("beside") {
                OpenSignpost.interval("beside show") { s.show(in: tab) }
                OpenSignpost.interval("beside reveal") { s.reveal(tab.doc.fileURL) }
                OpenSignpost.interval("beside makeFirstResponder") { _ = tab.window?.makeFirstResponder(s.outline) }
            }
        }
        let tab = OpenSignpost.interval("openFromFolder open") { open(url, asText: asText, background: true, then: beside) }
        if tab != nil || backgroundOpens[url.standardizedFileURL] != nil {
            return
        } else if s.isShown, let viewer = viewerTab(for: url) {
            s.show(in: viewer)
            s.reveal(viewer.fileURL)
            viewer.window?.makeFirstResponder(s.outline)
        }
    }

    /// AppDelegate.tabBecameKey: the sidebar follows the selected tab.
    func folderSidebarFollow(_ tab: EditorWindowController) {
        guard let s = FolderSidebar.shared, s.isShown else { return }
        s.show(in: tab)
        s.reveal(tab.doc.fileURL)
    }

    func folderSidebarFollow(_ viewer: any ViewerTab) {
        guard let s = FolderSidebar.shared, s.isShown else { return }
        s.show(in: viewer)
        s.reveal(viewer.fileURL)
    }

    func folderItemRenamed(_ old: URL, to new: URL, directory: Bool) {
        finishRestore()
        for tab in tabs {
            guard let url = tab.doc.fileURL,
                  let moved = FolderActions.movedURL(url, from: old, to: new, directory: directory) else { continue }
            tab.doc.fileURL = moved
            // Undo of Move to Trash lands here (source == destination). The
            // look says whether it is the same file that is back.
            if tab.doc.missingOnDisk { tab.reloadIfChangedOnDisk() }
            tab.updateTitle()
            tab.updateStatus()
            tab.gitSaved()
        }
        for viewer in viewerTabs {
            if let moved = FolderActions.movedURL(viewer.fileURL, from: old, to: new, directory: directory) {
                viewer.followRename(moved)
            }
        }
        ClosedTabs.follow(&closedTabs, from: old, to: new, directory: directory)
        scheduleSessionSave()
    }

    func folderItemTrashed(_ url: URL, directory: Bool) {
        finishRestore()
        for tab in tabs {
            guard let file = tab.doc.fileURL,
                  FolderActions.movedURL(file, from: url, to: url, directory: directory) != nil else { continue }
            tab.showFileMissing()
        }
        for viewer in viewerTabs where FolderActions.movedURL(viewer.fileURL, from: url, to: url, directory: directory) != nil {
            viewer.sidebarHost?.showMissing(viewer.fileURL)
        }
        scheduleSessionSave()
    }

    /// For the session: the open folder (built or only remembered).
    var folderSessionState: SessionFolder? {
        FolderSidebar.shared?.sessionState ?? FolderSidebar.pendingFolder
    }

    /// From the session: a visible sidebar is rebuilt after the first
    /// frame (it shows a frame later rather than slowing launch); a hidden
    /// one is only remembered until View › Show Folder Sidebar.
    func restoreFolder(_ f: SessionFolder?) {
        guard let f else { return }
        FolderSidebar.pendingFolder = f
        guard f.visible else { return }
        AfterFirstFrame.run { [weak self] in
            guard let self, FolderSidebar.shared == nil, let p = FolderSidebar.pendingFolder, p == f else { return }
            guard Self.isFolder(URL(fileURLWithPath: f.path)) else { FolderSidebar.pendingFolder = nil; return }
            self.openFolder(URL(fileURLWithPath: f.path, isDirectory: true), state: f)
        }
    }
}

/// The outline view: Return opens the selected file (or toggles a folder);
/// a right click selects the row under it before the context menu.
/// 0.6.4: ⌘⌫ moves the selection to the Trash, Space shows it in Quick
/// Look, ⌘F goes to the filter field, and ⌘Z undoes the tree's own file
/// operations (its own undo manager, apart from the text's).
@MainActor
final class FolderOutlineView: NSOutlineView {
    var onReturn: (() -> Void)?
    var onTrash: (() -> Void)?
    var onQuickLook: (() -> Void)?
    var onFind: (() -> Void)?
    /// The sidebar's file operations (trash, rename, move), apart from the text's undo.
    var fileUndo: UndoManager?

    override var undoManager: UndoManager? { fileUndo ?? super.undoManager }

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if event.keyCode == 36 || event.keyCode == 76 { onReturn?(); return }
        if event.keyCode == 51 && mods == .command { onTrash?(); return }
        if event.keyCode == 49 && mods.isEmpty, let onQuickLook { onQuickLook(); return }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if mods == .command, event.charactersIgnoringModifiers == "f", window?.firstResponder === self, let onFind {
            onFind()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    // Quick Look (QuickLookUI is loaded on first use: FolderQuickLook).
    @objc func acceptsPreviewPanelControl(_ panel: AnyObject?) -> Bool { FolderQuickLook.source != nil }
    @objc func beginPreviewPanelControl(_ panel: AnyObject?) { FolderQuickLook.begin(panel) }
    @objc func endPreviewPanelControl(_ panel: AnyObject?) { FolderQuickLook.end(panel) }

    override func menu(for event: NSEvent) -> NSMenu? {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        if row >= 0, !selectedRowIndexes.contains(row) { selectRowIndexes([row], byExtendingSelection: false) }
        if row < 0 { deselectAll(nil) }
        return super.menu(for: event)
    }
}

/// The sidebar view: a header with the folder's name and a close button,
/// and a view-based outline of the folder. Only expanded folders are
/// listed, off the main thread; FSEvents re-list the loaded folders that
/// changed and the rows are inserted/removed in place (expansion and
/// selection kept).
@MainActor
final class FolderSidebar: NSView, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate, NSTextFieldDelegate, NSSearchFieldDelegate {
    /// The one sidebar (nil until a folder is opened).
    static var shared: FolderSidebar?
    /// A folder from the session whose sidebar was hidden: nothing built.
    static var pendingFolder: SessionFolder?
    static let defaultWidth: CGFloat = 240

    let rootURL: URL
    let root: FolderNode
    /// The root's real path (symbolic links resolved): FSEvents report those.
    let realRoot: String
    /// The root, pinned by descriptor when the folder is opened: a note
    /// made from a wiki link is created beneath it (nil: it couldn't be
    /// opened, and no note is created).
    let folderRoot: FolderRoot?
    let outline = FolderOutlineView()
    let scroll = NSScrollView()
    let title = NSTextField(labelWithString: "")
    private let headerMenu = NSMenu()
    private(set) var isShown = false
    private(set) var width: CGFloat
    private(set) var showHidden: Bool
    private(set) var watcher: FolderWatcher?
    /// File › Open Quickly's index of this folder, once used (QuickOpenFiles.swift).
    var quickOpen: QuickOpenFiles?
    /// The `[[` note names and Backlinks of this folder, once used (WikiLinksApp.swift).
    var wikiNotes: WikiNotes?
    /// Dims git-ignored entries: reads a .gitignore only when a listing
    /// reaches its folder (FolderIgnore), never walks the tree.
    let ignore: FolderIgnore
    /// Folders that changed while their listing was under way: listed again after it.
    private var relistAfterLoad = Set<ObjectIdentifier>()
    /// Folders to expand once listed (restoring a session): relative paths.
    private var pendingExpand: [String]
    /// Width changes come from the user (divider drags) only once docked.
    private var tracksWidth = false
    private var enforcingWidth = false
    private var splitObserver: NSObjectProtocol?
    /// Listings applied, and the last one's folder (the check waits on them).
    private(set) var listings = 0
    var onListed: ((FolderNode) -> Void)?
    var onOpen: ((FolderNode) -> Void)?
    var onCreateFile: ((FolderNode) -> Void)?
    var onChange: (() -> Void)?
    var onClose: (() -> Void)?
    var onFindInFolder: ((URL) -> Void)?
    var onOpenEnclosing: ((URL) -> Void)?
    var onRename: ((URL, URL, Bool) -> Void)?
    var onTrash: ((URL, Bool) -> Void)?
    var onPrepareFileOperation: (() -> Void)?
    var renamingNode: FolderNode?
    /// Undo for the tree's file operations (trash, rename, move, copy).
    let fileUndo = UndoManager()
    var onMove: (([FolderMove.Step]) -> Void)?
    /// The filter field (0.6.4) and what it shows.
    let filterField = NSSearchField()
    /// Hidden until ⌘F (sidebar focused) or the header's magnifier button.
    var filterVisibility = FolderFilterVisibility()
    let filterToggle = NSButton()
    let filterStatus = NSTextField(labelWithString: "")
    /// The filter's tree while the field has text; nil shows the folder.
    var filterResult: FolderFilterResult?
    /// Every name below the root, read on the first keystroke (FolderIndex).
    var filterIndex: FolderIndex?
    /// Whether the filter's index is current (FolderIndexRefresh).
    var indexRefresh = FolderIndexRefresh()
    var filterGeneration = 0
    var expandedBeforeFilter: [String]?
    let filterQueue = DispatchQueue(label: "cedric.folder-filter", qos: .userInitiated)
    /// Keystroke to rows shown, last filter (the explorer check reads it).
    var lastFilterMs: Double = 0
    /// Its parts: on the filter queue (waiting, working) and on the main thread.
    var lastFilterWaitMs: Double = 0
    var lastFilterWorkMs: Double = 0
    var lastFilterMainMs: Double = 0
    var filterStarted: Double = 0
    var onFiltered: (() -> Void)?
    /// Many rows expanding at once (the filter): no per-row callbacks.
    var bulkExpanding = false
    /// Selected when the root is first listed (Open Enclosing Folder).
    var folderOpenPath: (() -> String?)?
    var pendingReveal: URL?
    /// The alias reveal under way: it ends selected or in the Finder, never silently.
    private var folderReveal: FolderRevealWalk?
    /// Hidden items shown after being created or renamed here.
    private var revealedHiddenURLs = Set<URL>()

    init(root url: URL, state: SessionFolder? = nil) {
        rootURL = url
        root = FolderNode(root: url)
        realRoot = Self.realPath(url.path)
        folderRoot = try? FolderRoot(url)
        ignore = FolderIgnore(root: url)
        width = state?.width.map { CGFloat($0) } ?? Self.defaultWidth
        showHidden = state?.showHidden ?? false
        pendingExpand = state?.expanded ?? []
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 600))
        clipsToBounds = true
        build()
        load(root)
        NotificationCenter.default.addObserver(self, selector: #selector(appBecameActive(_:)),
                                               name: NSApplication.didBecomeActiveNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    static func realPath(_ p: String) -> String {
        guard let r = realpath(p, nil) else { return p }
        defer { free(r) }
        return String(cString: r)
    }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        // Views don't clip to their bounds since macOS 14: fill only our part.
        dirtyRect.intersection(bounds).fill()
    }

    private func build() {
        title.stringValue = rootURL.lastPathComponent
        title.font = .boldSystemFont(ofSize: NSFont.smallSystemFontSize)
        title.lineBreakMode = .byTruncatingMiddle
        title.toolTip = rootURL.path
        let close = NSButton(title: "", image: NSImage(systemSymbolName: "xmark", accessibilityDescription: String(localized: "Close Folder"))!,
                             target: self, action: #selector(closeFolder(_:)))
        close.setAccessibilityLabel(String(localized: "Close Folder"))
        close.isBordered = false
        close.identifier = .init("folder-close")
        let actions = NSPopUpButton(frame: .zero, pullsDown: true)
        let actionsLabel = String(localized: "Folder Actions")
        actions.setAccessibilityLabel(actionsLabel)
        actions.toolTip = actionsLabel
        actions.isBordered = false
        actions.controlSize = .small
        (actions.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
        headerMenu.autoenablesItems = false
        headerMenu.delegate = self
        let menuTitle = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        menuTitle.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: actionsLabel)
        headerMenu.addItem(menuTitle)
        actions.menu = headerMenu
        actions.identifier = .init("folder-actions")
        let col = NSTableColumn(identifier: .init("name"))
        col.resizingMask = .autoresizingMask
        outline.addTableColumn(col)
        outline.outlineTableColumn = col
        outline.headerView = nil
        outline.style = .sourceList
        // Finder's list: 16 pt icons on 22 pt rows, a 13 pt name.
        outline.rowHeight = 22
        outline.indentationPerLevel = 14
        outline.autoresizesOutlineColumn = false
        outline.backgroundColor = .clear
        outline.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.action = #selector(clicked(_:))
        outline.doubleAction = #selector(doubleClicked(_:))
        outline.onReturn = { [weak self] in self?.activateSelection() }
        outline.onTrash = { [weak self] in self?.trashItem(nil) }
        outline.onQuickLook = { [weak self] in self?.toggleQuickLook() }
        outline.onFind = { [weak self] in self?.focusFilter() }
        outline.fileUndo = fileUndo
        outline.allowsMultipleSelection = true
        outline.registerForDraggedTypes([.fileURL])
        outline.setDraggingSourceOperationMask([.move, .copy], forLocal: true)
        outline.setDraggingSourceOperationMask([.copy, .generic, .link], forLocal: false)
        outline.draggingDestinationFeedbackStyle = .sourceList
        outline.setAccessibilityLabel(String(localized: "Folder"))
        let menu = NSMenu()
        menu.delegate = self
        outline.menu = menu
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        filterField.placeholderString = String(localized: "Filter")
        filterField.setAccessibilityLabel(String(localized: "Filter Files"))
        filterField.controlSize = .small
        filterField.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        filterField.sendsSearchStringImmediately = true
        filterField.sendsWholeSearchString = false
        filterField.target = self
        filterField.action = #selector(filterChanged(_:))
        filterField.delegate = self
        filterField.identifier = .init("folder-filter")
        filterField.isHidden = true
        let filterLabel = String(localized: "Filter Files")
        filterToggle.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: filterLabel)
        filterToggle.imagePosition = .imageOnly
        filterToggle.setButtonType(.pushOnPushOff)
        filterToggle.isBordered = false
        filterToggle.target = self
        filterToggle.action = #selector(toggleFilter(_:))
        filterToggle.identifier = .init("folder-filter-toggle")
        filterToggle.toolTip = String(localized: "Show or hide the filter (⌘F)")
        filterToggle.setAccessibilityLabel(String(localized: "Show Filter"))
        filterStatus.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        filterStatus.textColor = .secondaryLabelColor
        filterStatus.lineBreakMode = .byTruncatingTail
        filterStatus.isHidden = true
        addSubview(title)
        addSubview(actions)
        addSubview(close)
        addSubview(filterToggle)
        addSubview(scroll)
        addSubview(filterStatus)
        addSubview(filterField)
    }

    override func layout() {
        super.layout()
        let close = subviews.first { $0.identifier?.rawValue == "folder-close" }
        close?.frame = NSRect(x: bounds.width - 26, y: 5, width: 20, height: 20)
        let actions = subviews.first { $0.identifier?.rawValue == "folder-actions" }
        actions?.frame = NSRect(x: bounds.width - 50, y: 5, width: 20, height: 20)
        filterToggle.frame = NSRect(x: bounds.width - 74, y: 5, width: 20, height: 20)
        title.frame = NSRect(x: 10, y: 7, width: max(0, bounds.width - 88), height: 16)
        // The filter field at the bottom, as in Xcode's navigators; a status
        // line above it only while filtering.
        let fieldH: CGFloat = filterField.isHidden ? 0 : 22, bottom: CGFloat = filterField.isHidden ? 6 : fieldH + 12
        let statusH: CGFloat = filterStatus.isHidden ? 0 : 18
        filterField.frame = NSRect(x: 8, y: bounds.height - fieldH - 6, width: max(0, bounds.width - 16), height: fieldH)
        filterStatus.frame = NSRect(x: 10, y: bounds.height - bottom - statusH, width: max(0, bounds.width - 20), height: statusH)
        scroll.frame = NSRect(x: 0, y: 28, width: bounds.width, height: max(0, bounds.height - 28 - bottom - statusH))
        outline.tableColumns.first?.width = scroll.contentSize.width
    }

    /// The split it is docked in resized its panes. The user dragging a
    /// divider of that split (not a live window resize): the new width is
    /// kept and saved. Anything else (the window resized, a panel docked
    /// or closed, even by a click like the × of Find in Files: NSSplitView
    /// shares the space out by proportion, whatever the holding
    /// priorities): our width back, the editor takes the difference.
    private func splitResized() {
        guard let split = superview as? NSSplitView, let w = window, !enforcingWidth, tracksWidth else { return }
        guard abs(frame.width - width) >= 1 else { return }
        let dragging = (split as? PaneSplitView)?.isDraggingDivider == true
        if dragging && !w.inLiveResize {
            if frame.width >= 120 { width = frame.width; onChange?() }
            return
        }
        restoreWidth()
    }

    /// A pane right of the sidebar docked in or left `split`: if the
    /// sidebar is docked there, the panes are laid out again and it gets
    /// its width back (NSSplitView would share the change by proportion).
    static func keepWidth(in split: NSSplitView?) {
        guard let split, let s = shared, s.superview === split else { return }
        split.adjustSubviews()
        s.restoreWidth()
    }

    /// Back to the width the user chose (a right-side panel docked or
    /// closed, the window resized): the editor takes the difference.
    func restoreWidth() {
        guard let split = superview as? NSSplitView, !enforcingWidth, abs(frame.width - width) >= 1 else { return }
        guard split.bounds.width > width + 200 else { return }
        enforcingWidth = true
        split.setPosition(width, ofDividerAt: 0)
        enforcingWidth = false
    }

    // MARK: Showing

    /// Docks the sidebar at the left of `tab` (nothing if it is there), and
    /// starts watching the folder.
    func show(in tab: EditorWindowController) {
        show(in: tab.split)
    }

    func show(in viewer: any ViewerTab) {
        guard let split = viewer.sidebarHost?.split else { return }
        show(in: split)
    }

    private func show(in split: NSSplitView) {
        let wasShown = isShown
        isShown = true
        if superview !== split {
            tracksWidth = false
            undock()
            // QA 2026-12-01 (B2): a viewer tab's split (inside a stack view,
            // Auto Layout) turns our autoresizing-mask constraints off; in a
            // text tab's split (frames) that left the sidebar at 0 × 0, a
            // blank column. Frames again before docking anywhere.
            translatesAutoresizingMaskIntoConstraints = true
            let before = (split as? PaneSplitView)?.widthsWithSidebar()
            split.insertArrangedSubview(self, at: 0)
            split.adjustSubviews()
            split.setHoldingPriority(.init(260), forSubviewAt: 0)
            if split.bounds.width > 0 { split.setPosition(min(width, split.bounds.width * 0.5), ofDividerAt: 0) }
            if let before { (split as? PaneSplitView)?.restorePanes(before) }
            split.layoutSubtreeIfNeeded()
            splitObserver = NotificationCenter.default.addObserver(forName: NSSplitView.didResizeSubviewsNotification, object: split, queue: nil) {
                [weak self] _ in MainActor.assumeIsolated { self?.splitResized() }
            }
            // Once the split has its final size, the width the user chose.
            DispatchQueue.main.async { [weak self, weak split] in
                guard let self, let split, self.superview === split else { return }
                if abs(self.frame.width - self.width) >= 1, split.bounds.width > self.width + 200 {
                    split.setPosition(self.width, ofDividerAt: 0)
                }
                self.tracksWidth = true
            }
        }
        if !wasShown {
            // Hidden meant no stream: what changed meanwhile, listed once.
            if root.isLoaded { for n in root.loadedFolders { load(n) } }
            startWatching()
        }
    }

    /// View › Show Folder Sidebar off: out of the window, no stream.
    func hide() {
        isShown = false
        watcher?.stop()
        watcher = nil
        quickOpen?.markStale()
        wikiNotes?.markAllDirty()
        // No stream while hidden: the names read for the filter may go stale.
        if filterIndex != nil || indexRefresh.isBuilding { indexRefresh.changed() }
        let w = window
        undock()
        if let w, let tab = (NSApp.delegate as? AppDelegate)?.tabs.first(where: { $0.window === w }) { w.makeFirstResponder(tab.hexPane?.hex ?? tab.textView) }
    }

    /// Close Folder: hidden and forgotten.
    func close() {
        cancelFolderReveal()
        hide()
        onListed = nil
        filterGeneration += 1
        filterIndex = nil
        FolderQuickLook.closeIfShowing(self)
    }

    private func undock() {
        let split = superview as? NSSplitView
        if let split, let i = split.arrangedSubviews.firstIndex(of: self) {
            // Its holding priority shouldn't stay with whatever lands at its index.
            split.setHoldingPriority(.defaultLow, forSubviewAt: i)
        }
        tracksWidth = false
        if let o = splitObserver { NotificationCenter.default.removeObserver(o) }
        splitObserver = nil
        guard let split else { removeFromSuperview(); return }
        // Redistribute now, and lay out remaining panes (the editor's
        // gutter and scroll view, or a viewer) so they fill at once.
        func leave() {
            removeFromSuperview()
            split.adjustSubviews()
            if split.arrangedSubviews.count == 1 {
                split.arrangedSubviews[0].frame = split.bounds
            }
            split.layoutSubtreeIfNeeded()
        }
        if let panes = split as? PaneSplitView { panes.sidebarLeaves(leave) } else { leave() }
    }

    private func startWatching() {
        guard watcher == nil else { return }
        let ref = WeakRef(self)
        let w = FolderWatcher(root: realRoot) { changes in
            MainActor.assumeIsolated { ref.value?.handle(changes) }
        }
        watcher = w
        w.start()
        // Files may have changed between the last hidden build and this stream's start.
        quickOpen?.markStale()
    }

    var isWatching: Bool { watcher?.isRunning == true }

    // MARK: Listing

    /// Lists `node` off the main thread (again, if it was loaded: the rows
    /// that changed are inserted and removed in place).
    func load(_ node: FolderNode) {
        guard node.isDirectory else { return }
        if node.isLoading { relistAfterLoad.insert(ObjectIdentifier(node)); return }
        node.isLoading = true
        // A link back up the tree: shown, never expanded into. Looked up off the main thread: a link to a disk that
        // doesn't answer would hold it.
        let above = node.entry.isSymlink ? node.ancestors.map(\.url) : []
        let url = node.url, hidden = showHidden, ignore = ignore
        let revealed = Set(revealedHiddenURLs
            .filter { $0.deletingLastPathComponent().standardizedFileURL == url.standardizedFileURL }
            .map(\.lastPathComponent))
        let ref = WeakRef(self), box = MainBox(value: node)
        DispatchQueue.global(qos: .userInitiated).async {
            var entries: [FolderEntry] = []
            var failure: String?
            if !above.isEmpty, FolderTree.wouldLoop(url, ancestors: above) {
                failure = String(localized: "Links to a folder above it")
            } else {
                do { entries = try FolderTree.list(url, showHidden: hidden, ignore: ignore, revealed: revealed) } catch { failure = error.localizedDescription }
            }
            // The rows' Finder icons, drawn here so they are ready when the rows are.
            FolderIcons.shared.warm(entries, in: url)
            let result = MainBox(value: (entries, failure))
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    box.value.isLoading = false
                    box.value.loadError = result.value.1
                    ref.value?.apply(result.value.0, to: box.value)
                }
            }
        }
    }

    /// The root of the tree `node` is in (the folder's, or the filter's),
    /// or nil if it was dropped from its tree.
    private func treeRoot(_ node: FolderNode) -> FolderNode? {
        var n = node
        while let p = n.parent {
            guard p.children?.contains(where: { $0 === n }) == true else { return nil }
            n = p
        }
        return n === root || n === filterResult?.root ? n : nil
    }

    /// The tree the outline shows: the filter's while filtering, else the folder's.
    var shownRoot: FolderNode { filterResult?.root ?? root }

    private func apply(_ entries: [FolderEntry], to node: FolderNode) {
        guard let top = treeRoot(node) else { return }
        let shown = top === shownRoot
        let wasLoaded = node.isLoaded
        // The row the node is shown in, and whether its children are that
        // row's (auto-folded chains, FolderCompact.swift).
        let headBefore = node.compactHead
        let wasTail = headBefore.compactTail === node
        let foldedBefore = node.foldsChild
        let diff = node.apply(entries)
        if shown {
            let item: Any? = headBefore === top ? nil : headBefore
            let structural = !wasLoaded || !wasTail || foldedBefore || node.foldsChild || node.compactHead !== headBefore
            if structural {
                if item == nil { outline.reloadData() } else { outline.reloadItem(item, reloadChildren: true) }
            } else if !diff.isEmpty {
                outline.beginUpdates()
                if !diff.removed.isEmpty { outline.removeItems(at: IndexSet(diff.removed), inParent: item, withAnimation: []) }
                if !diff.inserted.isEmpty { outline.insertItems(at: IndexSet(diff.inserted), inParent: item, withAnimation: []) }
                outline.endUpdates()
            }
            // Kept rows whose flags changed (a .gitignore edited): redrawn in place.
            if wasLoaded, !structural, let children = node.children {
                for i in diff.changed where i < children.count { outline.reloadItem(children[i], reloadChildren: false) }
            }
        }
        listings += 1
        // Restoring: the folders that were expanded, top-down, as their parents land.
        if !pendingExpand.isEmpty, let children = node.children {
            let base = relativePath(node)
            for c in children where c.isDirectory {
                let rel = base.isEmpty ? c.name : base + "/" + c.name
                if let i = pendingExpand.firstIndex(of: rel) {
                    pendingExpand.remove(at: i)
                    if top === shownRoot { outline.expandItem(c.compactHead) } else if !c.isLoaded { load(c) }
                }
            }
        }
        // A chain that grew under an open row: list its new last folder.
        if top === shownRoot {
            let head = node.compactHead, tail = head.compactTail
            if tail !== node, !tail.isLoaded, !tail.isLoading, head === top || outline.isItemExpanded(head) { load(tail) }
        }
        if folderOpenPath != nil { revealFolderOpenTarget() }
        folderReveal?.listingArrived()
        if let u = pendingReveal, u.deletingLastPathComponent().standardizedFileURL == node.url.standardizedFileURL,
           let rel = FolderTree.relativePath(of: u, in: rootURL), let found = root.descendant(rel),
           outline.row(forItem: found) >= 0 {
            pendingReveal = nil
            reveal(u)
        }
        onListed?(node)
        if relistAfterLoad.remove(ObjectIdentifier(node)) != nil { load(node) }
    }

    func relativePath(_ node: FolderNode) -> String {
        FolderTree.relativePath(of: node.url, in: rootURL) ?? ""
    }

    /// FSEvents (FolderWatcher): re-list the loaded folders that changed;
    /// events under folders never expanded cost a path walk.
    func handle(_ changes: [FolderWatcher.Change]) {
        wikiNotes?.handle(changes)
        quickOpen?.handle(changes)
        filterIndexChanged()
        guard isShown, root.isLoaded else { return }
        // A .gitignore (or info/exclude) may have changed: read them again,
        // as each folder is listed again.
        ignore.invalidate()
        var toList: [FolderNode] = []
        // The event's folder as the tree lists it: by the bytes, else by
        // identity from the root down (a case or normalization variant of
        // a listed name, or of the root, is that folder); one gone under
        // another spelling lists its nearest listed ancestor again. A miss
        // alone never leaves a loaded folder stale.
        let root = root, rootURL = rootURL
        func node(for path: String) -> FolderNode? {
            guard let e = FolderTree.eventRelativePath(path, roots: [URL(fileURLWithPath: realRoot), rootURL]) else { return nil }
            if let n = root.listedDescendant(e.rel) { return n }
            let found = FolderTree.listedFolder(e.rel, base: e.base, root: rootURL) { key in
                root.listedDescendant(key)?.children?.filter(\.isDirectory).map(\.name)
            }
            switch found {
            case .listed(let k), .ancestor(let k): return root.listedDescendant(k)
            case .unlisted: return nil
            }
        }
        for c in changes {
            switch c {
            case .rootChanged:
                if !AppDelegate.isFolder(rootURL) { onClose?(); return }
                toList += root.loadedFolders
            case .folder(let p):
                guard let n = node(for: p), n.isLoaded else { break }
                // A folder with a .gitignore: what it ignores can change below it too.
                if FileManager.default.fileExists(atPath: (p as NSString).appendingPathComponent(".gitignore")) {
                    toList += n.loadedFolders
                } else {
                    toList.append(n)
                }
            case .subtree(let p):
                if let n = node(for: p) { toList += n.loadedFolders }
            }
        }
        var seen = Set<ObjectIdentifier>()
        for n in toList where seen.insert(ObjectIdentifier(n)).inserted { load(n) }
    }

    // MARK: Session

    var sessionState: SessionFolder {
        // Not a link that loops (it lists nothing).
        let expanded = expandedBeforeFilter ?? expandedPaths()
        return SessionFolder(path: rootURL.path, visible: isShown, width: Double(width),
                             expanded: expanded.isEmpty ? nil : Array(expanded.prefix(SessionFolder.expandedLimit)),
                             showHidden: showHidden ? true : nil)
    }

    /// The folders shown open: each loaded folder whose row is expanded
    /// (a folder folded into a row is open with it).
    func expandedPaths() -> [String] {
        guard filterResult == nil else { return expandedBeforeFilter ?? [] }
        return root.loadedFolders.dropFirst().filter { $0.loadError == nil && outline.isItemExpanded($0.compactHead) }.map(relativePath)
    }

    // MARK: Selection

    fileprivate func pathForFolderOpen(_ file: URL) -> String? {
        let real = file.standardizedFileURL.resolvingSymlinksInPath()
        guard let resolved = FolderTree.eventRelativePath(real.path, roots: [rootURL.resolvingSymlinksInPath()]) else { return nil }
        return FolderTree.relativePath(of: file, in: rootURL) ?? resolved.rel
    }

    /// Each expansion starts its own listing. Read the target again when
    /// that listing arrives, since the front tab may have changed.
    private func revealFolderOpenTarget() {
        guard let path = folderOpenPath?() else { folderOpenPath = nil; return }
        var node = root
        for part in FolderTree.components(path) {
            guard let child = node.child(named: part) else { folderOpenPath = nil; return }
            node = child
            if child.isDirectory {
                outline.expandItem(child.compactHead)
                if !child.isLoaded {
                    if !child.isLoading { load(child) }
                    return
                }
            }
        }
        folderOpenPath = nil
        reveal(node.url)
    }

    /// Reveals an alias's target folder in the tree; if the row cannot be
    /// selected for any reason, the Finder shows it instead (FolderRevealWalk).
    func revealFolder(_ request: FolderAliasOpen.RevealRequest, fallbackTarget: URL) {
        if request.clearsFilter { clearFilter() }
        cancelFolderReveal()
        folderOpenPath = nil
        let walk = FolderRevealWalk(root: root, path: request.path, hooks: .init(
            expand: { [weak self] node in self?.outline.expandItem(node) },
            load: { [weak self] node in self?.load(node) },
            select: { [weak self] node in self?.reveal(node.url) ?? false },
            fallback: { FolderAliasSink.revealInFinder(fallbackTarget) }))
        folderReveal = walk
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak walk] in walk?.timeout() }
        walk.start()
        if walk.isFinished, folderReveal === walk { folderReveal = nil }
    }

    func cancelFolderReveal() {
        folderReveal?.cancel()
        folderReveal = nil
    }

    /// Selects the row of `url` if its folder is listed and expanded (no
    /// folder is expanded for it).
    @discardableResult
    func reveal(_ url: URL?) -> Bool {
        guard let url, let rel = FolderTree.relativePath(of: url.standardizedFileURL, in: rootURL), !rel.isEmpty,
              let n = shownRoot.descendant(rel) else { return false }
        let row = outline.row(forItem: n.compactHead)
        guard row >= 0 else { return false }
        guard outline.selectedRow != row else { return true }
        outline.selectRowIndexes([row], byExtendingSelection: false)
        outline.scrollRowToVisible(row)
        return outline.selectedRow == row
    }

    /// The selected row's item (for a folded chain, its last folder: the
    /// one whose contents the row shows, where New File goes).
    var selectedNode: FolderNode? {
        let row = outline.selectedRow
        return row >= 0 ? (outline.item(atRow: row) as? FolderNode)?.compactTail : nil
    }

    /// Every selected row's item (chains: their last folder).
    var selectedNodes: [FolderNode] {
        outline.selectedRowIndexes.compactMap { (outline.item(atRow: $0) as? FolderNode)?.compactTail }
    }

    /// Single click: a file opens in a tab (or its tab is selected). A
    /// ⌘- or ⇧-click only selects, as in Finder.
    @objc func clicked(_ sender: Any?) {
        if let e = NSApp.currentEvent, !e.modifierFlags.intersection([.command, .shift]).isEmpty { return }
        let row = outline.clickedRow
        guard row >= 0, let n = outline.item(atRow: row) as? FolderNode, !n.isDirectory else { return }
        SidebarOpenTrace.clicked(n.url)
        onOpen?(n)
    }

    /// Double click: a folder expands or collapses; a file opens, as one click.
    @objc func doubleClicked(_ sender: Any?) {
        let row = outline.clickedRow
        guard row >= 0, let n = outline.item(atRow: row) as? FolderNode else { return }
        if !n.isDirectory { SidebarOpenTrace.clicked(n.url, double: true) }
        toggleOrOpen(n)
    }

    func activateSelection() {
        guard outline.selectedRow >= 0, let n = outline.item(atRow: outline.selectedRow) as? FolderNode else { return }
        toggleOrOpen(n)
    }

    /// `n`: a row's item (a chain's head).
    private func toggleOrOpen(_ n: FolderNode) {
        if n.isDirectory {
            if outline.isItemExpanded(n) { outline.collapseItem(n) } else { outline.expandItem(n) }
        } else {
            onOpen?(n)
        }
    }

    @objc func closeFolder(_ sender: Any?) { onClose?() }

    // MARK: Context menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === headerMenu {
            updateHeaderMenu()
            return
        }
        menu.removeAllItems()
        let n = selectedNode
        func add(_ title: String, _ action: Selector) {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
            i.target = self
            i.representedObject = n
            menu.addItem(i)
        }
        add(String(localized: "New File…"), #selector(newFile(_:)))
        add(String(localized: "New Folder…"), #selector(newFolder(_:)))
        if let head = selectedRowItem, let action = head.compactAction {
            switch action {
            case .unfold: add(String(localized: "Unfold"), #selector(unfoldRow(_:)))
            case .fold: add(String(localized: "Fold"), #selector(foldRow(_:)))
            }
            menu.items.last?.representedObject = head
            menu.addItem(.separator())
        }
        if let n {
            add(String(localized: "Rename"), #selector(renameItem(_:)))
            add(FolderTrashPrompt.menuTitle(confirms: Settings.shared.confirmMoveToTrash), #selector(trashItem(_:)))
            menu.items.last?.representedObject = nil
            menu.addItem(.separator())
            if !n.isDirectory {
                let openWith = NSMenuItem(title: String(localized: "Open With"), action: nil, keyEquivalent: "")
                openWith.submenu = openWithMenu(for: n.url)
                menu.addItem(openWith)
            }
            add(String(localized: "Quick Look"), #selector(quickLookItem(_:)))
            add(String(localized: "Reveal in Finder"), #selector(revealInFinder(_:)))
            add(String(localized: "Open in Terminal Here"), #selector(openInTerminal(_:)))
            // A file below the root: its own folder as the sidebar's root.
            if !n.isDirectory, n.url.deletingLastPathComponent().standardizedFileURL.path != rootURL.standardizedFileURL.path {
                add(String(localized: "Open Enclosing Folder"), #selector(openEnclosing(_:)))
            }
            add(String(localized: "Copy Path"), #selector(copyPath(_:)))
            add(String(localized: "Find in Folder…"), #selector(findInFolder(_:)))
            menu.addItem(.separator())
        }
        add(String(localized: "Show Hidden Files"), #selector(toggleHidden(_:)))
        menu.items.last?.state = showHidden ? .on : .off
        add(String(localized: "Close Folder"), #selector(closeFolder(_:)))
    }

    func updateHeaderMenu() {
        let menuTitle = headerMenu.items.first ?? NSMenuItem(title: "", action: nil, keyEquivalent: "")
        headerMenu.removeAllItems()
        headerMenu.addItem(menuTitle)
        let selection: FolderSidebarMenu.Selection
        if let node = selectedNode {
            if node.isDirectory {
                selection = .folder
            } else {
                selection = .file(parentIsRoot: node.url.deletingLastPathComponent().standardizedFileURL.path == rootURL.standardizedFileURL.path)
            }
        } else {
            selection = .none
        }
        let anyExpanded = (0..<outline.numberOfRows).contains { row in
            guard let node = outline.item(atRow: row) as? FolderNode else { return false }
            return outline.isItemExpanded(node)
        }
        let state = FolderSidebarMenu.State(selection: selection, anyExpanded: anyExpanded, showHidden: showHidden)
        for item in FolderSidebarMenu.items(for: state) {
            switch item {
            case .separator:
                headerMenu.addItem(.separator())
            case let .command(command, isEnabled, isChecked):
                let menuItem = NSMenuItem(title: Self.title(for: command), action: Self.action(for: command), keyEquivalent: "")
                menuItem.isEnabled = isEnabled
                menuItem.state = isChecked.map { $0 ? .on : .off } ?? .off
                if command == .openFolder {
                    menuItem.target = NSApp.delegate
                } else {
                    menuItem.target = self
                    // Trash takes the whole selection.
                    menuItem.representedObject = command == .moveToTrash ? nil : selectedNode ?? root
                }
                headerMenu.addItem(menuItem)
            }
        }
    }

    private static func title(for command: FolderSidebarMenu.Command) -> String {
        switch command {
        case .newFile: String(localized: "New File…")
        case .newFolder: String(localized: "New Folder…")
        case .rename: String(localized: "Rename")
        case .moveToTrash: FolderTrashPrompt.menuTitle(confirms: Settings.shared.confirmMoveToTrash)
        case .revealInFinder: String(localized: "Reveal in Finder")
        case .openInTerminal: String(localized: "Open in Terminal Here")
        case .openEnclosingFolder: String(localized: "Open Enclosing Folder")
        case .copyPath: String(localized: "Copy Path")
        case .findInFolder: String(localized: "Find in Folder…")
        case .refresh: String(localized: "Refresh")
        case .collapseAll: String(localized: "Collapse All")
        case .showHiddenFiles: String(localized: "Show Hidden Files")
        case .openFolder: String(localized: "Open Folder…")
        case .closeFolder: String(localized: "Close Folder")
        }
    }

    private static func action(for command: FolderSidebarMenu.Command) -> Selector {
        switch command {
        case .newFile: #selector(newFile(_:))
        case .newFolder: #selector(newFolder(_:))
        case .rename: #selector(renameItem(_:))
        case .moveToTrash: #selector(trashItem(_:))
        case .revealInFinder: #selector(revealInFinder(_:))
        case .openInTerminal: #selector(openInTerminal(_:))
        case .openEnclosingFolder: #selector(openEnclosing(_:))
        case .copyPath: #selector(copyPath(_:))
        case .findInFolder: #selector(findInFolder(_:))
        case .refresh: #selector(refresh(_:))
        case .collapseAll: #selector(collapseAll(_:))
        case .showHiddenFiles: #selector(toggleHidden(_:))
        case .openFolder: #selector(AppDelegate.openFolderMenu(_:))
        case .closeFolder: #selector(closeFolder(_:))
        }
    }

    private func target(_ sender: Any?) -> FolderNode {
        ((sender as? NSMenuItem)?.representedObject as? FolderNode) ?? selectedNode ?? root
    }

    func showError(_ error: Error) {
        NSAlert(error: error).runModal()
    }

    private func checkVisibleName(_ name: String) throws {
        if FolderTree.alwaysHidden.contains(name) {
            throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteInvalidFileNameError,
                          userInfo: [NSLocalizedDescriptionKey: String(localized: "“\(name)” is always hidden in the folder sidebar.")])
        }
    }

    private func createItem(_ sender: Any?, directory: Bool) {
        let target = target(sender)
        let parent = target.isDirectory ? target : target.parent ?? root
        let alert = NSAlert()
        alert.messageText = directory ? String(localized: "New Folder") : String(localized: "New File")
        alert.informativeText = String(localized: "Enter a name.")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.setAccessibilityLabel(String(localized: "Name"))
        alert.accessoryView = field
        alert.addButton(withTitle: String(localized: "Create"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            try createItem(named: field.stringValue, in: parent, directory: directory)
        } catch { showError(error) }
    }

    func createItem(named name: String, in parent: FolderNode, directory: Bool) throws {
        try checkVisibleName(name)
        let url = try FolderActions.create(in: parent.url, name: name, directory: directory)
        revealAfterChange(url, in: parent)
        if !directory {
            let node = FolderNode(url: url, entry: FolderEntry(name: url.lastPathComponent, isDirectory: false), parent: parent)
            onCreateFile?(node)
        }
    }

    @objc func newFile(_ sender: Any?) { createItem(sender, directory: false) }
    @objc func newFolder(_ sender: Any?) { createItem(sender, directory: true) }

    private func revealAfterChange(_ url: URL, in parent: FolderNode) {
        if url.lastPathComponent.hasPrefix("."), !showHidden,
           !FolderTree.alwaysHidden.contains(url.lastPathComponent) {
            revealedHiddenURLs.insert(url.standardizedFileURL)
        }
        folderOpenPath = nil
        cancelFolderReveal()
        quickOpen?.markStale()
        // While filtering, the filter runs again on the new names.
        if filterResult != nil {
            reloadParent(of: url)
            return
        }
        pendingReveal = url
        if parent !== root { outline.expandItem(parent.compactHead) }
        load(parent)
    }

    @objc func renameItem(_ sender: Any?) {
        let node = target(sender)
        let row = outline.row(forItem: node.compactHead)
        guard node !== root, node !== filterResult?.root, row >= 0,
              let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? NSTableCellView,
              let field = cell.textField else { NSSound.beep(); return }
        renamingNode = node
        // A folded row (a/b/c) renames its last folder: only that name is edited.
        field.stringValue = node.name
        field.isEditable = true
        field.isSelectable = true
        field.selectText(nil)
        if field.currentEditor() == nil { field.window?.makeFirstResponder(field) }
        field.currentEditor()?.selectedRange = FolderActions.renameSelection(name: node.name, isDirectory: node.isDirectory)
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard let field = notification.object as? NSTextField, field !== filterField, let node = renamingNode else { return }
        renamingNode = nil
        field.isEditable = false
        field.isSelectable = false
        let label = node.compactHead.compactName
        defer { field.stringValue = label }
        if (notification.userInfo?["NSTextMovement"] as? Int) == NSCancelTextMovement { return }
        guard let parent = node.parent else { return }
        do {
            try checkVisibleName(field.stringValue)
            onPrepareFileOperation?()
            let old = node.url
            let new = try FolderActions.rename(old, name: field.stringValue)
            guard new.path != old.path else { return }
            revealedHiddenURLs.remove(old.standardizedFileURL)
            onRename?(old, new, node.isDirectory)
            registerUndoMove([FolderMove.Step(source: old, destination: new, isDirectory: node.isDirectory)],
                             name: String(localized: "Rename"))
            revealAfterChange(new, in: parent)
        } catch { showError(error) }
    }

    /// Move to Trash (⌘⌫, the menus): the selected rows (or the row a
    /// menu was opened on). Asks first, VS Code style, unless "Don't ask
    /// again" was checked (Settings › General turns it back on); undoable
    /// either way (⌘Z in the tree puts them back). Never a permanent delete.
    @objc func trashItem(_ sender: Any?) {
        var nodes = ((sender as? NSMenuItem)?.representedObject as? FolderNode).map { [$0] } ?? selectedNodes
        nodes = nodes.filter { $0 !== root && $0 !== filterResult?.root }
        // A folder and something inside it: the folder covers it.
        nodes = nodes.filter { n in !nodes.contains { $0 !== n && $0.isDirectory && FolderTree.relativePath(of: n.url, in: $0.url) != nil } }
        guard !nodes.isEmpty else { NSSound.beep(); return }
        guard confirmTrash(nodes.map(\.name)) else { return }
        trash(nodes.map { (url: $0.url, directory: $0.isDirectory) })
    }

    /// The Move to Trash question, when the setting asks for it: true to go
    /// ahead. "Don't ask again" (with Move to Trash) turns the setting off.
    func confirmTrash(_ names: [String]) -> Bool {
        guard Settings.shared.confirmMoveToTrash else { return true }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = FolderTrashPrompt.message(names: names)
        alert.informativeText = String(localized: "You can put it back from the Trash, or press ⌘Z in the folder sidebar.")
        alert.addButton(withTitle: String(localized: "Move to Trash"))
        alert.buttons[0].hasDestructiveAction = true
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = String(localized: "Don’t ask again")
        Self.presentedTrashAlert = alert
        defer { Self.presentedTrashAlert = nil }
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        if alert.suppressionButton?.state == .on { Settings.shared.confirmMoveToTrash = false }
        return true
    }

    /// The Move to Trash question while it is up (the explorer check answers it).
    static var presentedTrashAlert: NSAlert?

    /// Lists again the loaded folder holding `url`, if any.
    func reloadParent(of url: URL) {
        if let rel = FolderTree.relativePath(of: url.deletingLastPathComponent(), in: rootURL),
           let parent = root.descendant(rel), parent.isLoaded { load(parent) }
        if filterResult != nil { filterIndexChanged() }
    }

    @objc func revealInFinder(_ sender: Any?) {
        NSWorkspace.shared.activateFileViewerSelecting([target(sender).url])
    }

    /// Open in Terminal Here: a folder row's folder, a file row's own folder.
    @objc func openInTerminal(_ sender: Any?) {
        let n = target(sender)
        guard let folder = TerminalHere.folder(forItem: n.url, isDirectory: n.isDirectory) else { NSSound.beep(); return }
        TerminalOpener.open(folder)
    }

    @objc func openEnclosing(_ sender: Any?) {
        let n = target(sender)
        onOpenEnclosing?(n.url)
    }

    @objc func copyPath(_ sender: Any?) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(target(sender).url.path, forType: .string)
    }

    @objc func findInFolder(_ sender: Any?) {
        let n = target(sender)
        onFindInFolder?(n.isDirectory ? n.url : n.url.deletingLastPathComponent())
    }

    @objc func toggleHidden(_ sender: Any?) {
        showHidden.toggle()
        if showHidden { revealedHiddenURLs.removeAll() }
        // The filter's names were read with the old setting.
        filterIndexChanged()
        for n in root.loadedFolders { load(n) }
        onChange?()
    }

    @objc func refresh(_ sender: Any?) {
        ignore.invalidate()
        quickOpen?.markStale()
        for n in root.loadedFolders { load(n) }
    }

    @objc func collapseAll(_ sender: Any?) {
        for node in root.children ?? [] where outline.isItemExpanded(node) {
            outline.collapseItem(node, collapseChildren: true)
        }
        onChange?()
    }

    // MARK: Data source

    // Each row's item is a chain's head (FolderCompact.swift); its
    // children are its last folder's.

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        ((item as? FolderNode)?.compactTail ?? shownRoot).children?.count ?? 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        ((item as? FolderNode)?.compactTail ?? shownRoot).children![index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        // A loop link or an unreadable folder: listed once, nothing to open.
        guard let n = (item as? FolderNode)?.compactTail else { return false }
        return n.isDirectory && n.loadError == nil
    }

    func outlineViewItemWillExpand(_ notification: Notification) {
        guard let n = (notification.userInfo?["NSObject"] as? FolderNode)?.compactTail, !n.isLoading else { return }
        if !n.isLoaded { load(n) } else if !bulkExpanding { relistLinkedFolders(in: n) }
    }

    /// Lists the folders reached through a link again. The watcher covers only the opened folder, and a watcher on
    /// every link's target could mean the whole home folder, so this runs when such a row is opened and when the
    /// app comes to the front.
    private func relistLinkedFolders(in node: FolderNode) {
        guard isShown, treeRoot(node) === root else { return }
        let linked = node.entry.isSymlink || node.ancestors.contains { $0.entry.isSymlink }
        for n in linked ? node.loadedFolders : node.loadedLinkedFolders { load(n) }
    }

    @objc private func appBecameActive(_ notification: Notification) {
        guard root.isLoaded else { return }
        relistLinkedFolders(in: root)
    }

    /// Type-select: the row's name as shown.
    func outlineView(_ outlineView: NSOutlineView, typeSelectStringFor tableColumn: NSTableColumn?, item: Any) -> String? {
        (item as? FolderNode)?.compactName
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        FolderQuickLook.selectionChanged(self)
    }

    func outlineViewItemDidExpand(_ notification: Notification) { if !bulkExpanding { onChange?() } }
    func outlineViewItemDidCollapse(_ notification: Notification) { onChange?() }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let n = item as? FolderNode else { return nil }
        let id = NSUserInterfaceItemIdentifier("folder-cell")
        let cell = outlineView.makeView(withIdentifier: id, owner: nil) as? NSTableCellView ?? {
            let c = NSTableCellView()
            c.identifier = id
            let image = NSImageView()
            let text = NSTextField(labelWithString: "")
            text.delegate = self
            text.lineBreakMode = .byTruncatingMiddle
            text.font = .systemFont(ofSize: NSFont.systemFontSize)
            for v in [image, text] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; c.addSubview(v) }
            c.imageView = image
            c.textField = text
            NSLayoutConstraint.activate([
                image.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 2),
                image.centerYAnchor.constraint(equalTo: c.centerYAnchor),
                image.widthAnchor.constraint(equalToConstant: 16),
                image.heightAnchor.constraint(equalToConstant: 16),
                text.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 4),
                text.trailingAnchor.constraint(lessThanOrEqualTo: c.trailingAnchor, constant: -2),
                text.centerYAnchor.constraint(equalTo: c.centerYAnchor),
            ])
            return c
        }()
        // Finder's icon for the item (FolderIcons: by type, drawn off the
        // main thread; a row whose icon isn't ready yet gets it when it is).
        let tail = n.compactTail
        cell.imageView?.image = FolderIcons.shared.icon(for: tail.entry, at: tail.url) { [weak outlineView, weak n] image in
            guard let outlineView, let n else { return }
            let r = outlineView.row(forItem: n)
            if r >= 0, let c = outlineView.view(atColumn: 0, row: r, makeIfNecessary: false) as? NSTableCellView { c.imageView?.image = image }
        }
        cell.textField?.stringValue = n.compactName
        // Git-ignored: dimmed further than a hidden file.
        cell.textField?.textColor = tail.entry.isIgnored ? .tertiaryLabelColor
            : tail.entry.isHidden || tail.loadError != nil ? .secondaryLabelColor : .labelColor
        cell.imageView?.alphaValue = tail.entry.isIgnored ? 0.45 : tail.entry.isHidden ? 0.7 : 1
        cell.toolTip = tail.loadError.map { "\(tail.url.path)\n\($0)" } ?? tail.url.path
        cell.setAccessibilityLabel(n.compactName)
        return cell
    }
}
