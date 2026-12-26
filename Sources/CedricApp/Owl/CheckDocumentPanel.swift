import AppKit
import CedricCore

/// Cedric › Check Document… (astra-794, astra-657): every offline finding
/// OwlChecks has for this document, sorted by line, with Show Me, Fix it
/// and Fix All Safe. No AI, and nothing is sent anywhere. Works with
/// Cedric's AI off. Cedric › Check for Private Info… is the same panel
/// with what `PrivateInfo` finds, and Hide for Fix it.
@MainActor
final class CheckDocumentController: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    enum Kind { case problems, privateInfo }
    let kind: Kind
    /// The private info check under way; nil when the list is up to date.
    private(set) var checking: Task<Void, Never>?
    private var privateReport: PrivateInfo.Report?
    private weak var tab: EditorWindowController?
    let panel: CheckDocumentPanel
    private let summary = NSTextField(labelWithString: "")
    private let table = NSTableView()
    private(set) var findings: [OwlChecks.Finding] = []
    private var report: OwlChecks.Report?
    private(set) var showButton: NSButton!
    private(set) var fixButton: NSButton!
    private(set) var fixAllButton: NSButton!
    private(set) var againButton: NSButton!
    private(set) var doneButton: NSButton!
    var onClose: (() -> Void)?

    init(tab: EditorWindowController, kind: Kind = .problems) {
        self.tab = tab
        self.kind = kind
        panel = CheckDocumentPanel(contentRect: NSRect(x: 0, y: 0, width: 560, height: 360),
                                   styleMask: [.titled, .closable, .resizable, .utilityWindow], backing: .buffered, defer: false)
        super.init()
        buildPanel()
    }

    private func buildPanel() {
        panel.title = kind == .problems ? String(localized: "Check Document") : String(localized: "Check for Private Info")
        panel.isFloatingPanel = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.minSize = NSSize(width: 460, height: 260)
        panel.onKey = { [weak self] e in self?.handleKey(e) ?? false }
        panel.onClose = { [weak self] in
            self?.checking?.cancel()
            let c = self?.onClose
            self?.onClose = nil
            c?()
        }

        summary.font = .systemFont(ofSize: 12)
        summary.textColor = .secondaryLabelColor
        summary.lineBreakMode = .byTruncatingTail

        let lineCol = NSTableColumn(identifier: .init("line"))
        lineCol.title = String(localized: "Line")
        lineCol.width = 48
        let msgCol = NSTableColumn(identifier: .init("message"))
        msgCol.title = String(localized: "Finding")
        msgCol.width = 440
        table.addTableColumn(lineCol)
        table.addTableColumn(msgCol)
        table.dataSource = self
        table.delegate = self
        table.rowHeight = 22
        table.allowsEmptySelection = false
        table.allowsMultipleSelection = false
        table.style = .inset
        table.usesAlternatingRowBackgroundColors = true
        table.target = self
        table.doubleAction = #selector(showMe(_:))
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false

        func button(_ title: String, _ action: Selector) -> NSButton {
            let b = NSButton(title: title, target: self, action: action)
            b.bezelStyle = .rounded
            return b
        }
        showButton = button(String(localized: "Show Me"), #selector(showMe(_:)))
        fixButton = button(kind == .problems ? String(localized: "Fix it") : String(localized: "Hide"), #selector(fixIt(_:)))
        fixAllButton = button(kind == .problems ? String(localized: "Fix All Safe") : String(localized: "Hide All"), #selector(fixAllSafe(_:)))
        againButton = button(String(localized: "Check Again"), #selector(checkAgain(_:)))
        doneButton = button(String(localized: "Done"), #selector(done(_:)))
        doneButton.keyEquivalent = "\u{1b}"
        let buttons = NSStackView(views: [showButton, fixButton, fixAllButton, againButton, NSView(), doneButton])
        buttons.orientation = .horizontal
        buttons.spacing = 8
        buttons.translatesAutoresizingMaskIntoConstraints = false

        let hint = NSTextField(labelWithString: kind == .problems
            ? String(localized: "Return: Show Me    Command-Return: Fix it    Esc: Done")
            : String(localized: "Return: Show Me    Command-Return: Hide    Esc: Done"))
        hint.font = .systemFont(ofSize: 10)
        hint.textColor = .tertiaryLabelColor

        let stack = NSStackView(views: [summary, scroll, buttons, hint])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 10, right: 12)
        stack.translatesAutoresizingMaskIntoConstraints = false
        panel.contentView = stack
        for v in [summary, scroll, buttons] as [NSView] {
            v.leadingAnchor.constraint(equalTo: stack.leadingAnchor, constant: 12).isActive = true
            v.trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: -12).isActive = true
        }
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 140).isActive = true
        panel.initialFirstResponder = table
        panel.center()
    }

    private func handleKey(_ e: NSEvent) -> Bool {
        let mods = e.modifierFlags.intersection([.command, .shift, .option, .control])
        if e.keyCode == 36 || e.keyCode == 76 {
            if mods.isEmpty { showMe(nil); return true }
            if mods == .command { fixIt(nil); return true }
        }
        if e.keyCode == 53, mods.isEmpty { done(nil); return true }
        return false
    }

    func start() {
        refresh()
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(table)
    }

    @objc func checkAgain(_ sender: Any?) { refresh() }

    func refresh() {
        guard let tab else { return }
        if kind == .privateInfo { refreshPrivateInfo(tab); return }
        let tv = tab.textView
        let snap = OwlDocumentSnapshot(text: tv.string, generation: tab.doc.changeCount, selection: tv.selectedRange(),
                                       visible: tv.visibleCharacterRange, fileName: tab.doc.fileURL?.lastPathComponent,
                                       language: tab.doc.language.rawValue,
                                       facts: tab.owlFacts(wholeDocument: true), grammar: tab.grammar.issues)
        let r = OwlChecks.run(snap)
        report = r
        show(r.findings)
    }

    /// Off the main thread: the whole document is looked at, which takes a moment in a long one.
    private func refreshPrivateInfo(_ tab: EditorWindowController) {
        checking?.cancel()
        let text = tab.textView.string, language = tab.doc.language
        checking = Task { [weak self] in
            let work = Task.detached(priority: .userInitiated) {
                PrivateInfo.check(text, language: language, cancelled: { Task.isCancelled })
            }
            let r = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard let self, let r, !Task.isCancelled else { return }
            self.checking = nil
            self.privateReport = r
            self.show(r.findings)
        }
        updateSummary()
        updateButtons()
    }

    private func show(_ list: [OwlChecks.Finding]) {
        findings = list
        table.reloadData()
        if !findings.isEmpty {
            let row = min(max(table.selectedRow, 0), findings.count - 1)
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
        updateSummary()
        updateButtons()
    }

    private func updateSummary() {
        if kind == .privateInfo {
            summary.stringValue = checking != nil ? String(localized: "Checking…") : privateReport?.summary ?? ""
            summary.toolTip = summary.stringValue
            return
        }
        guard let report else { return }
        let n = findings.count
        var text: String
        if n == 0 {
            text = report.whole
                ? String(localized: "No problems found.")
                : String(localized: "No problems found in lines \(report.firstLine)–\(report.lastLine).")
        } else if n == 1 {
            text = String(localized: "1 finding")
        } else {
            text = String(localized: "\(n) findings")
        }
        if n > 0, !report.whole {
            text += String(localized: " in lines \(report.firstLine)–\(report.lastLine) (the file is too long to check whole)")
        }
        summary.stringValue = text
    }

    private var selected: OwlChecks.Finding? {
        let row = table.selectedRow
        guard row >= 0, row < findings.count else { return nil }
        return findings[row]
    }

    private func updateButtons() {
        let editable = tab?.textView.isEditable == true && checking == nil
        showButton.isEnabled = selected?.range != nil
        fixButton.isEnabled = editable && (selected?.canFix == true)
        let safe = findings.filter(\.safeForAll).count
        fixAllButton.isEnabled = editable && safe > 0
        fixAllButton.title = kind == .privateInfo ? (safe > 0 ? String(localized: "Hide All (\(safe))") : String(localized: "Hide All")) : safe > 0 ? String(localized: "Fix All Safe (\(safe))") : String(localized: "Fix All Safe")
    }

    func tableViewSelectionDidChange(_ notification: Notification) { updateButtons() }

    func numberOfRows(in tableView: NSTableView) -> Int { findings.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row < findings.count, let tableColumn else { return nil }
        let f = findings[row]
        let id = tableColumn.identifier
        let cell = NSTextField(labelWithString: "")
        cell.lineBreakMode = .byTruncatingTail
        if id.rawValue == "line" {
            cell.stringValue = String(f.line)
            cell.alignment = .right
            cell.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            cell.textColor = .secondaryLabelColor
        } else {
            cell.stringValue = f.message
            cell.font = .systemFont(ofSize: 12)
            cell.toolTip = f.message
        }
        return cell
    }

    @objc func showMe(_ sender: Any?) {
        guard let f = selected, let range = f.range, let tab else { NSSound.beep(); return }
        let tv = tab.textView
        let ns = tv.string as NSString
        guard NSMaxRange(range) <= ns.length, kind == .problems || OwlChecks.stillMatches(f, in: ns) else { NSSound.beep(); refresh(); return }
        tv.setSelectedRange(range)
        tv.scrollRangeToVisible(range)
        tv.window?.makeKeyAndOrderFront(nil)
        tv.window?.makeFirstResponder(tv)
    }

    @objc func fixIt(_ sender: Any?) {
        guard let f = selected, let tab, tab.textView.isEditable, checking == nil else { NSSound.beep(); return }
        if f.removesBOM {
            guard tab.doc.encoding == .utf8BOM else { refresh(); return }
            tab.convertEncoding(to: .utf8)
            refresh()
            return
        }
        guard f.canFix, let range = f.range, let replacement = f.replacement else { NSSound.beep(); return }
        let ns = tab.textView.string as NSString
        guard OwlChecks.stillMatches(f, in: ns) else { NSSound.beep(); refresh(); return }
        let edit = OwlEdit.minimal(in: ns, range: range, replacement: replacement)
        guard tab.applyFixes([(edit.range, edit.replacement)], actionName: kind == .problems ? String(localized: "Fix it") : String(localized: "Hide Private Info")) else { return }
        tab.textView.breakUndoCoalescing()
        refresh()
        panel.makeKeyAndOrderFront(nil)
    }

    @objc func fixAllSafe(_ sender: Any?) {
        guard let tab, tab.textView.isEditable, checking == nil else { NSSound.beep(); return }
        let ns = tab.textView.string as NSString
        let fixes = OwlChecks.planSafeFixes(findings, in: ns)
        let removeBOM = findings.contains(where: { $0.removesBOM }) && tab.doc.encoding == .utf8BOM
        guard !fixes.isEmpty || removeBOM else { NSSound.beep(); return }
        if !fixes.isEmpty {
            guard tab.applyFixes(fixes.map { ($0.range, $0.replacement) }, actionName: kind == .problems ? String(localized: "Fix All Safe") : String(localized: "Hide Private Info")) else { return }
            tab.textView.breakUndoCoalescing()
        }
        if removeBOM { tab.convertEncoding(to: .utf8) }
        refresh()
        panel.makeKeyAndOrderFront(nil)
    }

    @objc func done(_ sender: Any?) { panel.close() }
}

final class CheckDocumentPanel: NSPanel {
    var onKey: ((NSEvent) -> Bool)?
    var onClose: (() -> Void)?

    override var canBecomeKey: Bool { true }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, let onKey, onKey(event) { return }
        super.sendEvent(event)
    }

    override func cancelOperation(_ sender: Any?) { close() }

    override func close() {
        super.close()
        let c = onClose
        onClose = nil
        c?()
    }
}

extension EditorWindowController {
    /// Cedric › Check Document…: the offline findings, or the panel already open.
    func showCheckDocument() {
        if let existing = checkDocumentPanel, existing.panel.isVisible {
            existing.refresh()
            existing.panel.makeKeyAndOrderFront(nil)
            return
        }
        let c = CheckDocumentController(tab: self)
        checkDocumentPanel = c
        c.onClose = { [weak self, weak c] in
            if let self, self.checkDocumentPanel === c { self.checkDocumentPanel = nil }
        }
        c.start()
    }

    /// Cedric › Check for Private Info…: the same way.
    func showPrivateInfo() {
        if let existing = privateInfoPanel, existing.panel.isVisible {
            existing.refresh()
            existing.panel.makeKeyAndOrderFront(nil)
            return
        }
        let c = CheckDocumentController(tab: self, kind: .privateInfo)
        privateInfoPanel = c
        c.onClose = { [weak self, weak c] in
            if let self, self.privateInfoPanel === c { self.privateInfoPanel = nil }
        }
        c.start()
    }
}
