import AppKit
import CedricCore
import UniformTypeIdentifiers

/// A zip's contents (read-only): the files and folders in it as an outline
/// with sizes and dates, **Extract All…** and **Extract Selected…** into a
/// folder the user picks. Rows drag out to Finder (ZipDrag.swift), and a
/// double-click opens a file here (ZipOpen.swift). Never writes to the zip. The reading, and what
/// makes extracting an untrusted zip safe, is in CedricCore
/// (ZipContents.swift, ZipExtractor.swift).
@MainActor
final class ZipTabController: NSWindowController, NSWindowDelegate, NSMenuItemValidation, ViewerTab, NSOutlineViewDataSource, NSOutlineViewDelegate {
    let id: UUID
    var fileURL: URL
    private(set) var isLoaded = false
    private(set) var contents: ZipContents?
    /// Why the zip can't be listed.
    private(set) var problem: String?
    let outline = NSOutlineView()
    let extractAllButton = NSButton(title: String(localized: "Extract All…"), target: nil, action: nil)
    let extractSelectedButton = NSButton(title: String(localized: "Extract Selected…"), target: nil, action: nil)
    let hexButton = NSButton(title: String(localized: "Show as Hex"), target: nil, action: nil)
    let cancelButton = NSButton(title: String(localized: "Stop"), target: nil, action: nil)
    let progress = NSProgressIndicator()
    let statusBar = StatusBar()
    private let message = NSTextField(wrappingLabelWithString: "")
    private let scroll = NSScrollView()
    var extraction: ZipExtraction?
    /// Files being dragged out, until each is written.
    var drags = ZipDrags()
    /// Text from the zip being read for its tab (ZipOpen.swift).
    var reading: LoadProgress?
    /// The tabs opened from this list: a second double-click goes to them.
    var opened: [ObjectIdentifier: OpenedItem] = [:]
    var isBusy: Bool { extraction != nil || reading != nil || !drags.isEmpty }
    private var fileModified: Date?
    private var loads = 0
    private var observers: [NSObjectProtocol] = []
    private var icons: [String: NSImage] = [:]
    private static let dates: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()

    var onClose: ((ZipTabController) -> Void)?
    /// The checks answer for the folder panel, the alerts and Finder.
    static var folderOverride: (() -> URL?)?
    static var alertOverride: ((String, String) -> Void)?
    static var revealOverride: (([URL]) -> Void)?

    init(fileURL: URL, id: UUID = UUID()) {
        self.id = id
        self.fileURL = fileURL
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 640),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
        window.tabbingMode = .preferred
        window.tabbingIdentifier = "CedricEditor"
        window.minSize = NSSize(width: 420, height: 240)
        window.isRestorable = false
        super.init(window: window)
        window.delegate = self
        for b in [statusBar.languageButton, statusBar.encodingButton, statusBar.lineEndingButton] { b.isHidden = true }
        for (b, action) in [(extractAllButton, #selector(extractAll(_:))), (extractSelectedButton, #selector(extractSelected(_:))),
                            (hexButton, #selector(showAsHex(_:))), (cancelButton, #selector(stopExtracting(_:)))] {
            b.bezelStyle = .rounded
            b.controlSize = .small
            b.target = self
            b.action = action
        }
        extractAllButton.keyEquivalent = "\r"
        hexButton.isHidden = true
        cancelButton.isHidden = true
        progress.isHidden = true
        progress.isIndeterminate = false
        progress.controlSize = .small
        progress.setAccessibilityLabel(String(localized: "Extracting"))
        progress.widthAnchor.constraint(equalToConstant: 160).isActive = true
        let bar = NSStackView(views: [extractAllButton, extractSelectedButton, hexButton, progress, cancelButton])
        bar.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
        bar.alignment = .centerY

        for (id, title, width) in [("name", String(localized: "Name"), 460.0), ("size", String(localized: "Size"), 90), ("date", String(localized: "Date Modified"), 180)] {
            let c = NSTableColumn(identifier: .init(id))
            c.title = title
            c.width = width
            c.minWidth = 60
            if id == "size" { c.headerCell.alignment = .right }
            outline.addTableColumn(c)
        }
        outline.outlineTableColumn = outline.tableColumns[0]
        outline.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        outline.allowsMultipleSelection = true
        outline.usesAlternatingRowBackgroundColors = true
        outline.rowHeight = 20
        outline.dataSource = self
        outline.delegate = self
        outline.setAccessibilityLabel(String(localized: "Contents of the zip"))
        outline.target = self
        outline.doubleAction = #selector(openClickedRow(_:))
        outline.setDraggingSourceOperationMask(.copy, forLocal: false)
        outline.setDraggingSourceOperationMask([], forLocal: true)
        let menu = NSMenu()
        menu.addItem(withTitle: String(localized: "Open"), action: #selector(openClickedRow(_:)), keyEquivalent: "").target = self
        menu.addItem(withTitle: String(localized: "Extract Selected…"), action: #selector(extractSelected(_:)), keyEquivalent: "").target = self
        outline.menu = menu
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        message.isHidden = true
        message.alignment = .center
        let stack = NSStackView(views: [bar, message, scroll, statusBar])
        stack.orientation = .vertical
        stack.spacing = 0
        stack.alignment = .width
        stack.detachesHiddenViews = true
        scroll.setContentHuggingPriority(.init(1), for: .vertical)
        window.contentView = stack
        window.initialFirstResponder = outline
        window.title = fileURL.lastPathComponent
        window.representedURL = fileURL
        window.tab.toolTip = fileURL.path
        statusBar.position.stringValue = String(localized: "Zip")
        applyAppearance()
        updateButtons()
        observers.append(NotificationCenter.default.addObserver(forName: .cedricAppearanceChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyAppearance() }
        })
        // Quitting mid-extraction: its half-made folder goes first.
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.extraction?.cancelAndWait() }
        })
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func applyAppearance() {
        window?.appearance = Settings.shared.windowAppearance
        statusBar.background = NSColor(hex: Settings.shared.palette(for: window?.effectiveAppearance).statusBar)
    }

    // MARK: Loading

    func ensureLoaded() {
        guard !isLoaded else { return }
        isLoaded = true
        load()
    }

    private func load() {
        fileModified = (try? fileURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        loads += 1
        let load = loads, url = fileURL
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try ZipContents(url: url) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, load == self.loads else { return }
                    self.show(result)
                }
            }
        }
    }

    private func show(_ result: Result<ZipContents, any Error>) {
        switch result {
        case .success(let c):
            contents = c
            opened = [:]
            problem = c.roots.isEmpty ? String(localized: "This zip is empty.") : nil
            statusBar.counts.stringValue = ZipText.summary(files: c.fileCount, size: c.size)
        case .failure(let error):
            contents = nil
            problem = ZipText.cantOpen(error, name: fileURL.lastPathComponent)
            statusBar.counts.stringValue = ""
        }
        hexButton.isHidden = contents != nil
        message.stringValue = problem ?? ""
        message.isHidden = problem == nil
        outline.reloadData()
        if let c = contents, c.roots.count == 1, c.roots[0].isDirectory { outline.expandItem(c.roots[0]) }
        updateButtons()
    }

    func reloadIfChangedOnDisk() {
        guard isLoaded, !isBusy, let known = fileModified,
              let mod = (try? fileURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate, mod != known else { return }
        load()
    }

    var sessionTab: SessionTab { SessionTab(id: id, path: fileURL.path, untitledName: nil, archive: OfficeTabState()) }

    // MARK: Extracting

    /// The selected rows, without those inside a selected folder.
    var selectedNodes: [ZipNode] {
        outline.selectedRowIndexes.compactMap { row in
            guard let node = outline.item(atRow: row) as? ZipNode else { return nil }
            var parent = outline.parent(forItem: node)
            while let p = parent {
                if outline.isRowSelected(outline.row(forItem: p)) { return nil }
                parent = outline.parent(forItem: p)
            }
            return node
        }
    }

    func updateButtons() {
        let idle = !isBusy, some = contents?.roots.isEmpty == false
        extractAllButton.isEnabled = idle && some
        extractSelectedButton.isEnabled = idle && some && !outline.selectedRowIndexes.isEmpty
        cancelButton.isHidden = idle
        progress.isHidden = idle
    }

    @objc func extractAll(_ sender: Any?) { chooseFolder { [weak self] in self?.extract(nil, into: $0) } }

    @objc func extractSelected(_ sender: Any?) {
        let nodes = selectedNodes
        guard !nodes.isEmpty else { NSSound.beep(); return }
        chooseFolder { [weak self] in self?.extract(nodes, into: $0) }
    }

    @objc func stopExtracting(_ sender: Any?) {
        extraction?.cancel()
        reading?.cancel()
        drags.cancel()
    }

    private func chooseFolder(_ then: @escaping (URL) -> Void) {
        guard !isBusy, contents != nil, let window else { return }
        if let folder = Self.folderOverride { if let url = folder() { then(url) }; return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = String(localized: "Extract")
        panel.message = String(localized: "Choose where to extract. Files already there are never replaced.")
        // A zip opened from another zip's list has no folder of the user's.
        if (NSApp.delegate as? AppDelegate)?.zipCopies.isCopy(fileURL) != true { panel.directoryURL = fileURL.deletingLastPathComponent() }
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            then(url)
        }
    }

    private func extract(_ nodes: [ZipNode]?, into folder: URL) {
        guard !isBusy, let contents else { return }
        showProgress(of: nodes?.reduce(0) { $0 &+ $1.size } ?? contents.size, String(localized: "Extracting…"))
        extraction = ZipExtraction.start(ZipExtractor(contents, zip: fileURL), nodes: nodes,
                                         named: (fileURL.lastPathComponent as NSString).deletingPathExtension, into: folder,
                                         progress: { [weak self] in self?.progress.doubleValue = Double($0) },
                                         done: { [weak self] in self?.extracted($0, in: folder) })
        updateButtons()
    }

    func showProgress(of bytes: Int, _ text: String) {
        progress.doubleValue = 0
        progress.maxValue = Double(max(1, bytes))
        statusBar.counts.stringValue = text
    }

    static func extractedText(_ files: Int, to place: String) -> String {
        files == 1 ? String(localized: "Extracted 1 file to “\(place)”") : String(localized: "Extracted \(files) files to “\(place)”")
    }

    private func extracted(_ result: Result<ZipExtractor.Result, any Error>, in folder: URL) {
        extraction = nil
        updateButtons()
        switch result {
        case .success(let r):
            statusBar.counts.stringValue = Self.extractedText(r.files, to: folder.lastPathComponent)
            if let reveal = Self.revealOverride { reveal(r.created) } else { NSWorkspace.shared.activateFileViewerSelecting(r.created) }
            if let (title, detail) = ZipText.leftOut(r.skipped) { alert(title, detail) }
        case .failure(let error):
            statusBar.counts.stringValue = String(localized: "Nothing was extracted")
            if let (title, detail) = ZipText.failure(error) { alert(title, detail) }
        }
    }

    func alert(_ title: String, _ detail: String) {
        if let o = Self.alertOverride { o(title, detail); return }
        let a = NSAlert()
        a.messageText = title
        a.informativeText = detail
        a.alertStyle = .warning
        if let window, window.isVisible { a.beginSheetModal(for: window) } else { a.runModal() }
    }

    /// A zip that can't be listed: its bytes, as for any unknown binary file.
    @objc func showAsHex(_ sender: Any?) {
        guard let app = NSApp.delegate as? AppDelegate else { return }
        let url = fileURL
        app.zipTabs.removeAll { $0 === self }
        app.open(url, asText: true)
        window?.close()
    }

    // MARK: Outline

    /// Each dragged row is a promise: its file is written where it is dropped.
    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        (item as? ZipNode).flatMap(dragItem)
    }

    private func children(_ item: Any?) -> [ZipNode] { item == nil ? contents?.roots ?? [] : (item as? ZipNode)?.children ?? [] }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { children(item).count }
    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { children(item)[index] }
    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { (item as? ZipNode)?.isDirectory == true }
    func outlineViewSelectionDidChange(_ notification: Notification) { updateButtons() }

    func outlineView(_ outlineView: NSOutlineView, viewFor column: NSTableColumn?, item: Any) -> NSView? {
        guard let column, let node = item as? ZipNode else { return nil }
        let isName = column.identifier.rawValue == "name"
        let cell = outlineView.makeView(withIdentifier: column.identifier, owner: nil) as? NSTableCellView ?? makeCell(column.identifier, icon: isName)
        guard let field = cell.textField else { return cell }
        field.textColor = node.problem == nil && isName ? .labelColor : .secondaryLabelColor
        switch column.identifier.rawValue {
        case "name":
            field.stringValue = node.problem.map { "\(node.name) (\(ZipText.note($0)))" } ?? node.name
            field.toolTip = node.entry?.name ?? node.name
            cell.imageView?.image = icon(node)
        case "size": field.stringValue = ImageInfoText.fileSize(Int64(node.size))
        default: field.stringValue = node.entry?.modified.map(Self.dates.string(from:)) ?? ""
        }
        return cell
    }

    private func makeCell(_ id: NSUserInterfaceItemIdentifier, icon: Bool) -> NSTableCellView {
        let cell = NSTableCellView()
        cell.identifier = id
        let field = NSTextField(labelWithString: "")
        field.lineBreakMode = .byTruncatingMiddle
        field.font = .systemFont(ofSize: NSFont.smallSystemFontSize + 1)
        if id.rawValue == "size" { field.alignment = .right }
        field.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(field)
        cell.textField = field
        var leading = field.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2)
        if icon {
            let image = NSImageView()
            image.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(image)
            cell.imageView = image
            NSLayoutConstraint.activate([
                image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2), image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                image.widthAnchor.constraint(equalToConstant: 16), image.heightAnchor.constraint(equalToConstant: 16),
            ])
            leading = field.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 5)
        }
        NSLayoutConstraint.activate([leading, field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
                                     field.centerYAnchor.constraint(equalTo: cell.centerYAnchor)])
        return cell
    }

    private func icon(_ node: ZipNode) -> NSImage {
        let ext = node.isDirectory ? "/" : (node.name as NSString).pathExtension.lowercased()
        if let i = icons[ext] { return i }
        let type = node.isDirectory ? UTType.folder : UTType(filenameExtension: ext) ?? .data
        let i = NSWorkspace.shared.icon(for: type)
        icons[ext] = i
        return i
    }

    // MARK: Window

    @objc func openInDefaultApp(_ sender: Any?) { AppDelegate.openInDefaultApp(fileURL) }

    @objc func closeWindow(_ sender: Any?) {
        guard let w = window else { return }
        (NSApp.delegate as? AppDelegate)?.closeDocumentWindows(in: w)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        (NSApp.delegate as? AppDelegate)?.shouldCloseDocumentWindow(sender) ?? true
    }

    func windowWillClose(_ notification: Notification) {
        // A drag already dropped finishes; anything else stops.
        extraction?.cancel()
        reading?.cancel()
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
        onClose?(self)
        window?.delegate = nil
        window?.contentView = NSView()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        loadIfShown()
        (NSApp.delegate as? AppDelegate)?.viewerTabShown(self)
        (NSApp.delegate as? AppDelegate)?.folderSidebarFollow(self)
    }
    func windowDidBecomeMain(_ notification: Notification) { loadIfShown() }
    func windowDidChangeOcclusionState(_ notification: Notification) { loadIfShown() }

    private func loadIfShown() {
        guard !isLoaded else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isLoaded, let w = self.window, w.isVisible,
                  w.tabGroup.map({ $0.selectedWindow === w }) ?? true else { return }
            self.ensureLoaded()
        }
    }

    // MARK: Menus

    @objc func pickLanguageMenu(_ sender: Any?) {}
    @objc func pickEncodingMenu(_ sender: Any?) {}
    @objc func pickLineEndingMenu(_ sender: Any?) {}
    @objc func togglePreview(_ sender: Any?) {}
    @objc func showReplace(_ sender: Any?) {}
    @objc func saveDocument(_ sender: Any?) {}
    @objc func saveDocumentAs(_ sender: Any?) {}
    @objc func findInFilesMenu(_ sender: Any?) {}
    @objc func zoomIn(_ sender: Any?) {}
    @objc func zoomOut(_ sender: Any?) {}
    @objc func zoomReset(_ sender: Any?) {}

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let action = item.action else { return false }
        if PDFTabController.disabledHere.contains(action) { item.state = .off; return false }
        switch action {
        case #selector(openInDefaultApp(_:)):
            item.title = AppDelegate.openInTitle(fileURL)
            return AppDelegate.defaultApp(for: fileURL) != nil
        case #selector(openClickedRow(_:)): return !isBusy && clickedNode?.isDirectory == false
        case #selector(extractSelected(_:)): return extractSelectedButton.isEnabled
        case #selector(zoomIn(_:)), #selector(zoomOut(_:)), #selector(zoomReset(_:)): return false
        default: return true
        }
    }
}

// MARK: - App: opening zip tabs

extension AppDelegate {
    /// Opens a zip's contents in a tab, or focuses the tab that has it.
    @discardableResult
    func openZip(_ url: URL) -> ZipTabController {
        let std = url.standardizedFileURL
        if let existing = zipTabs.first(where: { $0.fileURL.standardizedFileURL == std }) {
            existing.window?.makeKeyAndOrderFront(nil)
            return existing
        }
        let blank = replaceableBlankTab
        let tab = makeZipTab(ZipTabController(fileURL: std))
        tab.ensureLoaded()
        blank?.window?.close()
        noteRecent(std)
        return tab
    }

    @discardableResult
    func makeZipTab(_ tab: ZipTabController, in group: NSWindow? = nil, newWindow: Bool = false, show: Bool = true,
                    tabIndex: Int? = nil) -> ZipTabController {
        tab.onClose = { [weak self] t in
            self?.releaseWaiters(for: t.id)
            guard let self, !self.terminating else { return }
            let last = self.isClosingLastDocument(t.window)
            self.zipTabs.removeAll { $0 === t }
            self.rememberClosedViewer(t)
            if last { self.quitAfterLastClose() }
        }
        zipTabs.append(tab)
        if let window = tab.window { placeViewerWindow(window, in: group, newWindow: newWindow, show: show, tabIndex: tabIndex) }
        return tab
    }
}
