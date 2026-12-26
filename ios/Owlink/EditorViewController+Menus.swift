import UIKit
import CedricCore

extension EditorViewController {
    func moreMenuItems() -> [UIMenuElement] {
        let save = UIAction(title: String(localized: "Save"), image: UIImage(systemName: "square.and.arrow.down")) { [weak self] _ in
            self?.saveDocument()
        }
        let revert = revertAction()
        let replace = UIAction(title: String(localized: "Find and Replace"), image: UIImage(systemName: "arrow.left.arrow.right")) { [weak self] _ in
            self?.textView.findInteraction?.presentFindNavigator(showingReplace: true)
        }
        let goTo = UIAction(title: String(localized: "Go to Line…"), image: UIImage(systemName: "arrow.down.to.line")) { [weak self] _ in
            self?.goToLine()
        }
        let quickly = UIAction(title: String(localized: "Open Quickly…"), image: UIImage(systemName: "magnifyingglass")) { [weak self] _ in
            self?.openQuickly()
        }
        let todos = UIAction(title: String(localized: "Find TODOs"), image: UIImage(systemName: "checklist")) { [weak self] _ in
            self?.findTodos()
        }
        todos.accessibilityIdentifier = "tools.menu.todos"
        if !canFindTodos { todos.attributes = .disabled }
        let statistics = UIAction(title: String(localized: "Statistics…"), image: UIImage(systemName: "chart.bar")) { [weak self] _ in
            self?.showStatistics()
        }
        statistics.accessibilityIdentifier = "stats.menu"
        quickly.accessibilityIdentifier = "editor.menu.quickOpen"
        let noteLinks = UIAction(title: String(localized: "Backlinks and Tags…"), image: UIImage(systemName: "link.badge.plus")) { [weak self] _ in
            self?.showNoteLinks()
        }
        noteLinks.accessibilityIdentifier = "editor.menu.noteLinks"
        if !noteLinksApply { noteLinks.attributes = .disabled }
        let wrap = UIAction(title: String(localized: "Wrap Lines"), image: UIImage(systemName: "text.word.spacing")) { [weak self] _ in
            self?.toggleWrap()
        }
        wrap.state = AppSettings.wrap ? .on : .off
        wrap.accessibilityIdentifier = "editor.menu.wrapLines"
        let invisiblesTitle = AppSettings.showInvisibles ? String(localized: "Hide Invisibles") : String(localized: "Show Invisibles")
        let invisibles = UIAction(title: invisiblesTitle, state: AppSettings.showInvisibles ? .on : .off) { [weak self] _ in
            self?.toggleInvisibles()
        }
        invisibles.accessibilityIdentifier = "editor.menu.showInvisibles"
        invisibles.accessibilityLabel = invisiblesTitle
        let readable = UIAction(title: String(localized: "Readable Width"), image: UIImage(systemName: "text.aligncenter")) { [weak self] _ in
            self?.toggleReadableWidth()
        }
        readable.state = readableWidthOn ? .on : .off
        readable.attributes = AppSettings.wrap ? [] : .disabled
        readable.accessibilityIdentifier = "editor.menu.readableWidth"
        let check = UIAction(title: String(localized: "Check with Cedric"), image: UIImage(systemName: "sparkles")) { [weak self] _ in
            self?.checkWithCedric()
        }
        let ask = UIAction(title: String(localized: "Ask Cedric"), image: UIImage(systemName: "bubble.left.and.text.bubble.right")) { [weak self] _ in
            self?.askCedric()
        }
        let settings = UIAction(title: String(localized: "Settings"), image: UIImage(systemName: "gear")) { [weak self] _ in
            self?.showSettings()
        }
        let print = UIAction(title: String(localized: "Print…"), image: UIImage(systemName: "printer")) { [weak self] _ in
            self?.printDocument()
        }
        print.accessibilityIdentifier = "editor.menu.print"
        let exportHTML = UIAction(title: String(localized: "Export as HTML…"), image: UIImage(systemName: "doc.text")) { [weak self] _ in
            self?.exportHTMLDocument()
        }
        exportHTML.accessibilityIdentifier = "editor.menu.exportHTML"
        let exportPDF = UIAction(title: String(localized: "Export as PDF…"), image: UIImage(systemName: "doc.richtext")) { [weak self] _ in
            self?.exportPDFDocument()
        }
        exportPDF.accessibilityIdentifier = "editor.menu.exportPDF"
        if document.language.language != .markdown {
            exportHTML.attributes = .disabled
            exportPDF.attributes = .disabled
        }
        // Seven rows, in three groups, the way document apps lead (Pages,
        // Notes, Runestone: file actions first, Settings last): Save, Share
        // & Export › | Find ›, Preview › (View › without a preview), Ask
        // Cedric | More ›, Settings. The bar's buttons that collapse into
        // the menu add nothing to it but one row before Save: Undo, Redo
        // and Edit / Done (read mode, on an iPhone) side by side. Eight
        // rows at most, whatever the bar's width.
        let share = UIAction(title: String(localized: "Share…"), image: UIImage(systemName: "square.and.arrow.up")) { [weak self] _ in
            self?.shareFromMenu()
        }
        share.accessibilityIdentifier = "editor.menu.share"
        let findNow = UIAction(title: String(localized: "Find"), image: UIImage(systemName: "magnifyingglass")) { [weak self] _ in
            self?.textView.findInteraction?.presentFindNavigator(showingReplace: false)
        }
        findNow.accessibilityIdentifier = "editor.menu.find"
        let findMenu = UIMenu(title: String(localized: "Find"), image: UIImage(systemName: "magnifyingglass"), children: [
            UIMenu(options: .displayInline, children: [findNow, replace, todos]),
            UIMenu(options: .displayInline, children: markActions()),
        ])
        let viewMenu = UIMenu(title: String(localized: "View"), image: UIImage(systemName: "eyeglasses"), children: [wrap, invisibles, readable])
        let shareMenu = UIMenu(title: String(localized: "Share & Export"), image: UIImage(systemName: "square.and.arrow.up"), children: [
            UIMenu(options: .displayInline, children: [share, print]),
            UIMenu(options: .displayInline, children: [exportHTML, exportPDF]),
        ])
        let preview = previewSubmenu()
        let privateInfo = UIAction(title: String(localized: "Check for Private Info…"), image: UIImage(systemName: "hand.raised")) { [weak self] _ in
            self?.checkPrivateInfo()
        }
        privateInfo.accessibilityIdentifier = "editor.menu.privateInfo"
        if textView.textStorage.length == 0 { privateInfo.attributes = .disabled }
        var tools: [UIMenuElement] = [fixTyposAction(), check, privateInfo]
        if let checkScript = checkScriptAction() { tools.append(checkScript) }
        var fileGroup: [UIMenuElement] = [revert, previousVersionsMenu()]
        if WindowSupport.multipleScenes { fileGroup.append(Self.newWindowAction()) }
        let more = UIMenu(title: String(localized: "More"), image: UIImage(systemName: "ellipsis.circle"), children: [
            UIMenu(options: .displayInline, children: preview == nil ? [] : [viewMenu]),
            UIMenu(options: .displayInline, children: [goTo, quickly, statistics, noteLinks]),
            UIMenu(options: .displayInline, children: tools),
            UIMenu(options: .displayInline, children: [writingModeMenu(), languageMenu(), indentationMenu(), bookmarksMenu(), foldingMenu(), textToolsMenu(), formatMenu()]),
            UIMenu(options: .displayInline, children: fileGroup),
            // Help ›, last: an iPhone has no menu bar (nor an iPad
            // without a keyboard), and More › keeps the top rows as they are.
            UIMenu(options: .displayInline, children: [helpMenu()]),
        ].filter { !$0.children.isEmpty })
        return [UIMenu(options: .displayInline, children: [save, shareMenu]),
                UIMenu(options: .displayInline, children: [findMenu, preview ?? viewMenu, ask]),
                UIMenu(options: .displayInline, children: [more, settings])]
    }

    /// More › Help ›: the menu bar's Help for touch (HelpMenu).
    func helpMenu() -> UIMenu {
        HelpMenu.touchMenu { [weak self] in self?.presentKeyboardShortcuts() }
    }

    /// Help › Keyboard Shortcuts from the ••• menu or the menu bar: on
    /// top of whatever this editor shows (its `present`); already up,
    /// nothing; nor over an alert (it takes the keys and is answered
    /// first).
    func presentKeyboardShortcuts() {
        guard EditorCommandRouting.modal(over: navigationController ?? self) != .alert,
              !HelpMenu.isShortcutsSheet(sheetPresenter()) else { return }
        present(HelpMenu.shortcutsSheet(), animated: true)
    }

    /// The menu bar's Help › Keyboard Shortcuts, in this editor's window
    /// (HelpCommands): the chain of the window the command came from
    /// reaches this editor, not another window's.
    @objc func showKeyboardShortcuts(_ sender: Any?) {
        presentKeyboardShortcuts()
    }

    /// What a bar button shows when the bar runs out of room and it
    /// collapses into the ••• menu: nothing (an empty inline group), for
    /// the buttons whose commands the ••• menu lists itself.
    static var notInOverflowMenu: UIMenuElement { UIMenu(options: .displayInline, children: []) }

    /// Whether the bar's visibility priorities (iOS 27) order what a narrow
    /// bar collapses: Undo first, then Redo, Edit / Done last. Only then
    /// can Undo's collapsed row carry Redo and Edit (historyMenuRow); before
    /// iOS 27 UIKit collapses the bar's buttons in an order of its own, so
    /// each keeps its own entry. The one place this is decided; tests set
    /// `barPrioritiesOverrideForTests` to run either path on any runtime.
    static var barPrioritiesInForce: Bool {
        if let forced = barPrioritiesOverrideForTests { return forced }
        if #available(iOS 27.0, *) { return true }
        return false
    }

    /// An iPad's bar pins Undo, Redo and Edit / Done (pinnedTrailingGroup:
    /// UIKit never moves it to the ••• menu), so the menu has no history
    /// row there; an iPhone's bar is too narrow to pin three buttons.
    static var pinsHistory: Bool {
        #if targetEnvironment(macCatalyst)
        return false
        #else
        return !WindowSupport.isPhone
        #endif
    }

    /// An iPhone's bar pins Edit / Done alone where nothing else keeps it
    /// there (barPrioritiesInForce: before iOS 27).
    static var pinsEdit: Bool { WindowSupport.isPhone && !pinsHistory && !barPrioritiesInForce }

    /// Undo, Redo and Edit / Done as the iPad's pinned group; if even that
    /// doesn't fit (a narrow slide-over), one button with the three in its
    /// menu, enabled as the buttons are.
    func historyGroup(_ edit: UIBarButtonItem?) -> UIBarButtonItemGroup {
        let representative = UIBarButtonItem(title: String(localized: "Undo"), image: UIImage(systemName: "arrow.uturn.backward"),
                                             menu: UIMenu(children: [historyMenuRow()]))
        representative.accessibilityIdentifier = "editor.history"
        return UIBarButtonItemGroup(barButtonItems: [undoItem, redoItem] + (edit.map { [$0] } ?? []), representativeItem: representative)
    }

    func languageMenu() -> UIMenu {
        let current = document.language.language
        let items = Language.allCases.sorted { $0.displayName < $1.displayName }.map { l in
            UIAction(title: l.displayName, state: l == current ? .on : .off) { [weak self] _ in self?.setLanguage(l) }
        }
        return UIMenu(title: String(localized: "Language"), image: UIImage(systemName: "chevron.left.forwardslash.chevron.right"), children: items)
    }

    func formatMenu() -> UIMenu {
        let enc = TextEncoding.allCases.map { e in
            UIAction(title: e.displayName, state: e == document.encoding ? .on : .off) { [weak self] _ in self?.setEncoding(e) }
        }
        let ends = LineEnding.allCases.map { le in
            UIAction(title: le.displayName, state: le == document.lineEnding ? .on : .off) { [weak self] _ in
                self?.setLineEnding(le)
            }
        }
        // They rewrite the whole file: not while it can't be edited.
        if !editGate.isEditable {
            for a in enc + ends where a.state != .on { a.attributes = .disabled }
        }
        return UIMenu(title: String(localized: "Encoding and Line Endings"), image: UIImage(systemName: "doc.text"), children: [
            reopenWithEncodingAction(),
            UIMenu(title: String(localized: "Save As Encoding"), options: .displayInline, children: enc),
            UIMenu(title: String(localized: "Line Endings"), options: .displayInline, children: ends),
        ])
    }

    @objc func newWindow() {
        UIApplication.shared.requestSceneSessionActivation(nil, userActivity: nil, options: nil)
    }

    /// New Window as the system's scene activation action: the system
    /// hides or refuses it where a new window can't open (an iPhone Duo's
    /// outer display) instead of the request failing silently.
    static func newWindowAction() -> UIAction {
        UIWindowScene.ActivationAction(title: String(localized: "New Window"), image: UIImage(systemName: "macwindow.badge.plus"),
                                      identifier: nil, alternate: nil) { _ in
            UIWindowScene.ActivationConfiguration(userActivity: NSUserActivity(activityType: "app.owlink.ios.newWindow"))
        }
    }
}
