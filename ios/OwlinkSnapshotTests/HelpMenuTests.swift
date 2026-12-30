import XCTest
import UIKit
import CedricCore

/// Help, as the Mac's (iOS parity #117): in the iPad menu bar (the
/// system's Help menu, or one of Owlink's own after Window), and for touch
/// at the end of the ••• menu's More ›, with the shared core's URLs
/// (AboutInfo); Keyboard Shortcuts lists the menu bar's own key commands,
/// written as the Mac writes them.
@MainActor
final class HelpMenuTests: XCTestCase {
    private var windows: [UIWindow] = []
    private var savedOpen: (@MainActor (URL) -> Void)?

    override func setUp() async throws {
        savedOpen = HelpMenu.openURL
    }

    override func tearDown() async throws {
        if let savedOpen { HelpMenu.openURL = savedOpen }
        WindowSupport.overrideForTests = nil
        for window in windows { window.isHidden = true; window.rootViewController = nil }
        windows = []
        // No menu bar a test built is left for the next one's sheet.
        MenuBar.resetRebuildForTesting()
    }

    private static let helpTitles = ["Owlink Help", "Keyboard Shortcuts", "Owlink on GitHub", "Report an Issue…", "Privacy Policy"]

    private func editor(iPhone: Bool) -> EditorViewController {
        WindowSupport.overrideForTests = (multipleScenes: !iPhone, isPhone: iPhone)
        let doc = TextDocument(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md"))
        doc.language.choose(.markdown)
        doc.text = "# Owls\n\nHoot.\n"
        let editor = EditorViewController(document: doc, readModeOnOpen: iPhone)
        // The app's own navigation controller: commands that reach it (a
        // sheet's, the browser's, the scene's) go to the editor it shows.
        let nav = EditorNavigationController(rootViewController: editor)
        nav.traitOverrides.horizontalSizeClass = iPhone ? .compact : .regular
        nav.traitOverrides.userInterfaceIdiom = iPhone ? .phone : .pad
        let size = iPhone ? CGSize(width: 390, height: 844) : CGSize(width: 1024, height: 768)
        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        window.rootViewController = nav
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        windows.append(window)
        return editor
    }

    private func commands(_ element: UIMenuElement) -> [UICommand] {
        if let menu = element as? UIMenu { return menu.children.flatMap(commands) }
        return (element as? UICommand).map { [$0] } ?? []
    }

    private func actions(_ element: UIMenuElement) -> [UIAction] {
        if let menu = element as? UIMenu { return menu.children.flatMap(actions) }
        return (element as? UIAction).map { [$0] } ?? []
    }

    // MARK: Shortcut names

    /// Modifiers in the Mac's order, ⌃⌥⇧⌘, then the key in capitals; an
    /// upper-case input counts as ⇧ (MenuShortcuts.name).
    func testShortcutNameModifierOrder() {
        XCTAssertEqual(KeyboardShortcuts.name(input: "s", modifiers: .command), "⌘S")
        XCTAssertEqual(KeyboardShortcuts.name(input: "m", modifiers: [.command, .shift, .control]), "⌃⇧⌘M")
        XCTAssertEqual(KeyboardShortcuts.name(input: "e", modifiers: [.shift, .command, .alternate]), "⌥⇧⌘E")
        XCTAssertEqual(KeyboardShortcuts.name(input: "x", modifiers: [.command, .shift, .alternate, .control]), "⌃⌥⇧⌘X")
        XCTAssertEqual(KeyboardShortcuts.name(input: "T", modifiers: .command), "⇧⌘T")
        XCTAssertEqual(KeyboardShortcuts.name(input: "`", modifiers: .control), "⌃`")
        XCTAssertEqual(KeyboardShortcuts.name(input: "?", modifiers: .command), "⌘?")
        XCTAssertEqual(KeyboardShortcuts.name(input: ",", modifiers: .command), "⌘,")
    }

    /// Arrows, F-keys, Return and the like by their symbols.
    func testShortcutNameSpecialKeys() {
        XCTAssertEqual(KeyboardShortcuts.name(input: UIKeyCommand.inputUpArrow, modifiers: [.control, .command]), "⌃⌘↑")
        XCTAssertEqual(KeyboardShortcuts.name(input: UIKeyCommand.inputDownArrow, modifiers: [.control, .command]), "⌃⌘↓")
        XCTAssertEqual(KeyboardShortcuts.name(input: UIKeyCommand.inputLeftArrow, modifiers: [.command, .alternate]), "⌥⌘←")
        XCTAssertEqual(KeyboardShortcuts.name(input: UIKeyCommand.inputRightArrow, modifiers: [.command, .alternate, .shift]), "⌥⇧⌘→")
        XCTAssertEqual(KeyboardShortcuts.name(input: MenuBar.functionKeyF2, modifiers: []), "F2")
        XCTAssertEqual(KeyboardShortcuts.name(input: MenuBar.functionKeyF2, modifiers: [.command, .shift]), "⇧⌘F2")
        XCTAssertEqual(KeyboardShortcuts.name(input: "\r", modifiers: .command), "⌘↩")
        XCTAssertEqual(KeyboardShortcuts.name(input: UIKeyCommand.inputEscape, modifiers: []), "⎋")
        XCTAssertEqual(KeyboardShortcuts.name(input: " ", modifiers: .control), "⌃␣")
    }

    /// UIKit's own F-key inputs (`UIKeyCommand.f2`…) are named as the
    /// private-use characters are, and aren't taken for ⇧ whatever their
    /// spelling.
    func testShortcutNameUIKitFunctionKeys() {
        XCTAssertEqual(KeyboardShortcuts.name(input: UIKeyCommand.f2, modifiers: []), "F2")
        XCTAssertEqual(KeyboardShortcuts.name(input: UIKeyCommand.f2, modifiers: .command), "⌘F2")
        XCTAssertEqual(KeyboardShortcuts.name(input: UIKeyCommand.f2, modifiers: [.command, .shift]), "⇧⌘F2")
        XCTAssertEqual(KeyboardShortcuts.name(input: UIKeyCommand.f1, modifiers: []), "F1")
        XCTAssertEqual(KeyboardShortcuts.name(input: UIKeyCommand.f12, modifiers: .alternate), "⌥F12")
        XCTAssertEqual(KeyboardShortcuts.functionKeys.count, 12)
        XCTAssertEqual(Set(KeyboardShortcuts.functionKeys).count, 12)
        // A menu item bound with UIKit's constant is listed by that name.
        let menu = UIMenu(title: "Text", children: [
            UIKeyCommand(title: "Next Bookmark", action: #selector(EditorViewController.nextBookmarkMenu(_:)), input: UIKeyCommand.f2, modifierFlags: []),
        ])
        XCTAssertEqual(KeyboardShortcuts.rows(root: UIMenu(title: "", identifier: .root, children: [menu])),
                       [KeyboardShortcuts.Row(keys: "F2", path: "Text › Next Bookmark")])
    }

    // MARK: The list

    /// Read from MenuBar.insertions: known items with their menu paths,
    /// Settings… where the menu bar has it, no hidden alias (⌘= for
    /// Bigger), and exactly one row for each visible, titled key command
    /// in the menus, so the list can't drift from the menu bar.
    func testShortcutListComesFromTheMenuBar() {
        let all = MenuBar.insertions(hasFind: true, hasSpelling: true, hasAppSettings: true, hasHelp: true)
        let rows = KeyboardShortcuts.rows(all)
        for want in [
            KeyboardShortcuts.Row(keys: "⌘S", path: "File › Save"),
            KeyboardShortcuts.Row(keys: "⌘L", path: "Edit › Go to Line…"),
            KeyboardShortcuts.Row(keys: "⌃⌘M", path: "Edit › Find › Mark All"),
            KeyboardShortcuts.Row(keys: "⌥⌘;", path: "Edit › Spelling and Grammar › Fix Typos…"),
            KeyboardShortcuts.Row(keys: "⇧⌘P", path: "View › Preview"),
            KeyboardShortcuts.Row(keys: "⌃⌘↑", path: "Text › Line › Move Line Up"),
            KeyboardShortcuts.Row(keys: "⌘F2", path: "Text › Bookmarks › Bookmark Line"),
            KeyboardShortcuts.Row(keys: "⌥⇧⌘←", path: "Text › Folding › Fold All"),
            KeyboardShortcuts.Row(keys: "⌘B", path: "Format › Markdown › Bold"),
            KeyboardShortcuts.Row(keys: "⌥⌘/", path: "Cedric › Ask Cedric…"),
            KeyboardShortcuts.Row(keys: "⌘,", path: "Owlink › Settings…"),
            KeyboardShortcuts.Row(keys: "⌘?", path: "Help › Owlink Help"),
        ] {
            XCTAssertTrue(rows.contains(want), "\(want) not listed: \(rows)")
        }
        XCTAssertFalse(rows.contains { $0.keys == "⌘=" }, "the hidden ⌘= alias is listed")
        XCTAssertEqual(rows.filter { $0.path == "View › Bigger" }.map(\.keys), ["⌘+"])
        let visibleKeys = all.flatMap { commands($0.menu) }.compactMap { $0 as? UIKeyCommand }
            .filter { $0.input != nil && !$0.title.isEmpty && !$0.attributes.contains(.hidden) }
        XCTAssertEqual(rows.count, visibleKeys.count)
        XCTAssertEqual(rows.first, KeyboardShortcuts.Row(keys: "⌘S", path: "File › Save"), "not in menu order")

        let elsewhere = KeyboardShortcuts.rows(MenuBar.insertions(hasFind: false, hasSpelling: false, hasAppSettings: false, hasHelp: false))
        XCTAssertTrue(elsewhere.contains(KeyboardShortcuts.Row(keys: "⌘,", path: "Cedric › Settings…")), "\(elsewhere)")
        XCTAssertTrue(elsewhere.contains(KeyboardShortcuts.Row(keys: "⌃⌘M", path: "Edit › Mark All")), "\(elsewhere)")
        XCTAssertTrue(elsewhere.contains(KeyboardShortcuts.Row(keys: "⌥⌘;", path: "Edit › Spelling and Grammar › Fix Typos…")), "\(elsewhere)")
        XCTAssertTrue(elsewhere.contains(KeyboardShortcuts.Row(keys: "⌘?", path: "Help › Owlink Help")), "\(elsewhere)")
    }

    /// The keys in a column (six wide at least, plus two), then the path.
    /// astra-354: the shortcut worked, but no menu or list named it.
    func testOpenQuicklyIsInTheFileMenu() {
        let rows = KeyboardShortcuts.rows(MenuBar.insertions(hasFind: true, hasSpelling: true, hasAppSettings: true, hasHelp: true))
        XCTAssertEqual(rows.filter { $0.path.contains("Open Quickly") }.count, 1, "\(rows)")
    }

    func testShortcutTextLinesUpTheColumns() {
        let text = KeyboardShortcuts.text([
            KeyboardShortcuts.Row(keys: "⌘S", path: "File › Save"),
            KeyboardShortcuts.Row(keys: "⌃⌥⇧⌘←", path: "Text › Fold"),
        ])
        XCTAssertEqual(text, "⌘S      File › Save\n⌃⌥⇧⌘←   Text › Fold")
        XCTAssertEqual(KeyboardShortcuts.text([]), "")
    }

    /// The sheet: titled, monospaced, read-only, scrolling, with Done, and
    /// the whole list in it.
    func testShortcutsSheetIsReadOnlyMonospaced() throws {
        let nav = HelpMenu.shortcutsSheet()
        XCTAssertTrue(HelpMenu.isShortcutsSheet(nav))
        XCTAssertFalse(HelpMenu.isShortcutsSheet(UINavigationController(rootViewController: UIViewController())))
        let sheet = try XCTUnwrap(nav.viewControllers.first as? KeyboardShortcutsViewController)
        sheet.loadViewIfNeeded()
        XCTAssertEqual(sheet.title, "Keyboard Shortcuts")
        XCTAssertEqual(sheet.navigationItem.rightBarButtonItem?.title, "Done")
        XCTAssertFalse(sheet.textView.isEditable)
        XCTAssertTrue(sheet.textView.isScrollEnabled)
        let font = try XCTUnwrap(sheet.textView.font)
        XCTAssertTrue(font.fontDescriptor.symbolicTraits.contains(.traitMonoSpace), "\(font)")
        XCTAssertEqual(sheet.textView.text, KeyboardShortcuts.text(sheet.rows))
        XCTAssertTrue(sheet.textView.text.contains("File › Save"))
        XCTAssertTrue(sheet.textView.text.contains("Help › Owlink Help"))
    }

    // MARK: The menu bar's Help

    /// The Mac's five, in its order, in the system's Help menu; Owlink Help
    /// on ⌘? (ahead of the system); the links by name to AboutInfo's URLs.
    func testMenuBarHelpHasTheMacItemsAndSharedURLs() throws {
        for hasAppSettings in [true, false] {
            let all = MenuBar.insertions(hasFind: true, hasSpelling: true, hasAppSettings: hasAppSettings, hasHelp: true)
            let help = all.filter { $0.place == .startOf(.help) }
            XCTAssertEqual(help.count, 1)
            let items = try commands(XCTUnwrap(help.first).menu)
            XCTAssertEqual(items.map(\.title), Self.helpTitles)
            let manual = try XCTUnwrap(items.first as? UIKeyCommand)
            XCTAssertEqual(manual.input, "?")
            XCTAssertEqual(manual.modifierFlags, .command)
            XCTAssertTrue(manual.wantsPriorityOverSystemBehavior)
            XCTAssertEqual(items.map(\.action), [#selector(HelpCommands.openHelpLink(_:)), #selector(HelpCommands.showKeyboardShortcuts(_:)),
                                                 #selector(HelpCommands.openHelpLink(_:)), #selector(HelpCommands.openHelpLink(_:)),
                                                 #selector(HelpCommands.openHelpLink(_:))])
            XCTAssertEqual(items.map { HelpMenu.link(from: $0)?.url }, [AboutInfo.help, nil, AboutInfo.repository, AboutInfo.newIssue, AboutInfo.privacyPolicy])
            // Nowhere else in the menu bar.
            let elsewhere = all.filter { $0.place != .startOf(.help) }.flatMap { commands($0.menu) }
            XCTAssertEqual(elsewhere.filter { Self.helpTitles.contains($0.title) }.map(\.title), [])
        }
    }

    /// A system without a Help menu: Owlink's own, after Window, the same five.
    func testMenuBarHelpWithoutTheSystemsHelpMenu() throws {
        let all = MenuBar.insertions(hasFind: true, hasSpelling: true, hasAppSettings: true, hasHelp: false)
        XCTAssertFalse(all.contains { $0.place == .startOf(.help) })
        let help = try XCTUnwrap(all.first { $0.place == .after(.window) })
        XCTAssertEqual(help.menu.title, "Help")
        XCTAssertEqual(commands(help.menu).map(\.title), Self.helpTitles)
        XCTAssertEqual(commands(help.menu).map { HelpMenu.link(from: $0)?.url },
                       [AboutInfo.help, nil, AboutInfo.repository, AboutInfo.newIssue, AboutInfo.privacyPolicy])
    }

    /// Only Help's own pages: a command naming anything else opens nothing.
    func testLinkFromSender() {
        XCTAssertEqual(HelpMenu.Link.allCases.map(\.url), [AboutInfo.help, AboutInfo.repository, AboutInfo.newIssue, AboutInfo.privacyPolicy])
        XCTAssertEqual(HelpMenu.link(from: UICommand(title: "x", action: #selector(HelpCommands.openHelpLink(_:)), propertyList: "repository")), .repository)
        XCTAssertNil(HelpMenu.link(from: UICommand(title: "x", action: #selector(HelpCommands.openHelpLink(_:)), propertyList: "https://example.com")))
        XCTAssertNil(HelpMenu.link(from: UICommand(title: "x", action: #selector(HelpCommands.openHelpLink(_:)))))
        XCTAssertNil(HelpMenu.link(from: nil))
    }

    // MARK: The ••• menu's Help (iPhone)

    /// More › ends with Help › (the top rows unchanged), the same five, and
    /// its links open AboutInfo's URLs.
    func testMoreMenuEndsWithHelp() throws {
        for iPhone in [true, false] {
            let editor = editor(iPhone: iPhone)
            let more = try XCTUnwrap(allSubmenus(editor.moreMenuItems()).first { $0.title == "More" })
            let lastGroup = try XCTUnwrap(more.children.last as? UIMenu)
            let help = try XCTUnwrap(lastGroup.children.first as? UIMenu)
            XCTAssertEqual(lastGroup.children.count, 1)
            XCTAssertEqual(help.title, "Help")
            let items = actions(help)
            XCTAssertEqual(items.map(\.title), Self.helpTitles)
            XCTAssertEqual(allSubmenus(editor.moreMenuItems()).filter { $0.title == "Help" }.count, 1, "Help › more than once")

            var opened: [URL] = []
            HelpMenu.openURL = { opened.append($0) }
            for item in items where item.title != "Keyboard Shortcuts" {
                item.performWithSender(nil, target: nil)
            }
            XCTAssertEqual(opened, [AboutInfo.help, AboutInfo.repository, AboutInfo.newIssue, AboutInfo.privacyPolicy], "iPhone \(iPhone)")
        }
    }

    // MARK: The whole menu bar (the system's menus too)

    /// A `UIMenuBuilder` stand-in that really edits a menu tree, as UIKit's
    /// does, so what `MenuBar.apply` leaves can be read back from `.root`.
    @MainActor final class TreeBuilder: MenuBar.Editing {
        var root: UIMenu
        init(root: UIMenu) { self.root = root }

        /// As iPadOS 27.2's builder does: an insertion with a key command
        /// that has the shortcut of one already in the menu (UIKit's own
        /// `UIKeyCommand.isEqual`: input and modifiers, whatever the
        /// action) is refused whole, and so is a replacement that has one
        /// of a command outside the menu it replaces. Nothing is inserted.
        var refusesShortcutConflicts = false
        /// What was refused, in order.
        private(set) var refused: [UIMenu] = []

        private func refuses(_ menu: UIMenu, replacing identifier: UIMenu.Identifier? = nil) -> Bool {
            guard refusesShortcutConflicts else { return false }
            var rest = root
            if let identifier { rest = edit(root, identifier) { _ in [] } }
            let present = MenuBar.keyCommands(in: rest)
            guard MenuBar.keyCommands(in: menu).contains(where: { key in present.contains { $0.isEqual(key) } }) else { return false }
            refused.append(menu)
            return true
        }

        func menu(for identifier: UIMenu.Identifier) -> UIMenu? { Self.find(identifier, in: root) }

        static func find(_ identifier: UIMenu.Identifier, in menu: UIMenu) -> UIMenu? {
            if menu.identifier == identifier { return menu }
            for case let sub as UIMenu in menu.children {
                if let found = find(identifier, in: sub) { return found }
            }
            return nil
        }

        /// `menu` with the submenu `identifier` replaced by what `change` makes of it.
        private func edit(_ menu: UIMenu, _ identifier: UIMenu.Identifier, _ change: (UIMenu) -> [UIMenuElement]) -> UIMenu {
            menu.replacingChildren(menu.children.flatMap { child -> [UIMenuElement] in
                guard let sub = child as? UIMenu else { return [child] }
                return sub.identifier == identifier ? change(sub) : [edit(sub, identifier, change)]
            })
        }

        func remove(menu identifier: UIMenu.Identifier) { root = edit(root, identifier) { _ in [] } }
        func insertChild(_ menu: UIMenu, atStartOfMenu identifier: UIMenu.Identifier) {
            if refuses(menu) { return }
            if identifier == .root { root = root.replacingChildren([menu] + root.children); return }
            root = edit(root, identifier) { [$0.replacingChildren([menu] + $0.children)] }
        }
        func insertChild(_ menu: UIMenu, atEndOfMenu identifier: UIMenu.Identifier) {
            if refuses(menu) { return }
            if identifier == .root { root = root.replacingChildren(root.children + [menu]); return }
            root = edit(root, identifier) { [$0.replacingChildren($0.children + [menu])] }
        }
        func insertSibling(_ menu: UIMenu, afterMenu identifier: UIMenu.Identifier) {
            if refuses(menu) { return }
            root = edit(root, identifier) { [$0, menu] }
        }
        func replace(menu identifier: UIMenu.Identifier, with menu: UIMenu) {
            if refuses(menu, replacing: identifier) { return }
            root = edit(root, identifier) { _ in [menu] }
        }
    }

    private static func systemKey(_ title: String, _ action: String, _ input: String, _ modifiers: UIKeyModifierFlags = .command) -> UIKeyCommand {
        UIKeyCommand(title: title, action: Selector((action)), input: input, modifierFlags: modifiers)
    }

    /// The system's Edit menu, as an iPad's: Undo/Redo, the pasteboard
    /// commands, Find › and Spelling and Grammar ›.
    private static func systemEdit() -> UIMenu {
        UIMenu(title: "Edit", identifier: .edit, children: [
            UIMenu(title: "", identifier: .undoRedo, options: .displayInline, children: [
                systemKey("Undo", "undo:", "z"),
                systemKey("Redo", "redo:", "z", [.command, .shift]),
            ]),
            UIMenu(title: "", identifier: .standardEdit, options: .displayInline, children: [
                systemKey("Cut", "cut:", "x"),
                systemKey("Copy", "copy:", "c"),
                systemKey("Paste", "paste:", "v"),
                systemKey("Paste and Match Style", "pasteAndMatchStyle:", "v", [.command, .alternate, .shift]),
                UICommand(title: "Delete", action: Selector(("delete:"))),
                systemKey("Select All", "selectAll:", "a"),
            ]),
            UIMenu(title: "Find", identifier: .find, children: [
                systemKey("Find…", "find:", "f"),
                systemKey("Find and Replace…", "findAndReplace:", "f", [.command, .alternate]),
                systemKey("Find Next", "findNext:", "g"),
                systemKey("Find Previous", "findPrevious:", "g", [.command, .shift]),
                systemKey("Use Selection for Find", "useSelectionForFind:", "e"),
            ]),
            UIMenu(title: "Spelling and Grammar", identifier: .spelling, children: [
                systemKey("Show Spelling and Grammar", "showGuessPanel:", ":"),
            ]),
        ])
    }

    /// A main menu as the system hands it to `buildMenu`, with or without
    /// its Window and Help menus.
    private static func systemRoot(window: Bool = true, help: Bool = true) -> UIMenu {
        var menus: [UIMenu] = [
            UIMenu(title: "Owlink", identifier: .application, children: [
                UIMenu(title: "", identifier: .preferences, options: .displayInline, children: [
                    systemKey("Settings…", "orderFrontPreferencesPanel:", ","),
                ]),
                systemKey("Hide Owlink", "hide:", "h"),
            ]),
            UIMenu(title: "File", identifier: .file, children: [systemKey("Close Window", "performClose:", "w", [.command, .shift])]),
            systemEdit(),
            UIMenu(title: "Format", identifier: .format, children: [systemKey("Bold", "toggleBoldface:", "b")]),
            UIMenu(title: "View", identifier: .view, children: [systemKey("Show Sidebar", "toggleSidebar:", "s", [.command, .control])]),
        ]
        if window { menus.append(UIMenu(title: "Window", identifier: .window, children: [systemKey("Minimize", "performMiniaturize:", "m")])) }
        if help { menus.append(UIMenu(title: "Help", identifier: .help, children: [])) }
        return UIMenu(title: "", identifier: .root, children: menus)
    }

    /// `MenuBar.apply` on a system menu tree, no retry scheduled for real.
    private func build(_ root: UIMenu, refusingShortcutConflicts: Bool = false) -> TreeBuilder {
        let builder = TreeBuilder(root: root)
        builder.refusesShortcutConflicts = refusingShortcutConflicts
        let saved = MenuBar.requestRebuild
        MenuBar.requestRebuild = { _ in }
        MenuBar.apply(to: builder)
        MenuBar.requestRebuild = saved
        return builder
    }

    /// A main menu as iPadOS 27.2 hands it over: its Help menu has a command
    /// of the system's own on ⌘? (`showHelp:`).
    private static func systemRootWithHelpOnItsOwnKey() -> UIMenu {
        let help = UIMenu(title: "Help", identifier: .help, children: [systemKey("Owlink Help", "showHelp:", "?")])
        return UIMenu(title: "", identifier: .root, children: systemRoot(help: false).children + [help])
    }

    /// iPadOS 27.2 (the menu bar's Help had only the system's Search field
    /// and "More Keyboard Shortcuts"): the system's Help menu has its own
    /// command on ⌘?, and the builder refuses an insertion whole when one
    /// of its key commands has the shortcut of one already in the menu.
    /// Owlink's five are in the Help menu the build leaves all the same,
    /// in the Mac's order, with Owlink Help the only command on ⌘?.
    func testHelpIsInASystemHelpMenuThatHasItsOwnCommandOnTheSameKey() throws {
        // The stand-in refuses what 27.2 refused: Owlink's Help group as
        // it is, put straight into that Help menu, leaves nothing there.
        let group = try XCTUnwrap(MenuBar.insertions(hasFind: true, hasSpelling: true, hasAppSettings: true, hasHelp: true)
            .first { $0.place == .startOf(.help) }).menu
        let refusing = TreeBuilder(root: Self.systemRootWithHelpOnItsOwnKey())
        refusing.refusesShortcutConflicts = true
        refusing.insertChild(group, atStartOfMenu: .help)
        XCTAssertEqual(refusing.refused.count, 1)
        XCTAssertEqual(commands(try XCTUnwrap(refusing.menu(for: .help))).map(\.action), [Selector(("showHelp:"))])

        let builder = build(Self.systemRootWithHelpOnItsOwnKey(), refusingShortcutConflicts: true)
        let help = try XCTUnwrap(builder.menu(for: .help))
        XCTAssertEqual(help.title, "Help")
        XCTAssertEqual(commands(help).map(\.title), Self.helpTitles)
        XCTAssertEqual(commands(help).map(\.action), [#selector(HelpCommands.openHelpLink(_:)), #selector(HelpCommands.showKeyboardShortcuts(_:)),
                                                      #selector(HelpCommands.openHelpLink(_:)), #selector(HelpCommands.openHelpLink(_:)),
                                                      #selector(HelpCommands.openHelpLink(_:))])
        XCTAssertFalse(builder.refused.contains { refused in commands(refused).contains { Self.helpTitles.contains($0.title) } },
                       "Owlink's Help group was refused")
        // Help is still the system's menu, last in the bar, and the list
        // Keyboard Shortcuts shows has ⌘? once, as Owlink Help.
        XCTAssertEqual((builder.root.children.last as? UIMenu)?.identifier, .help)
        XCTAssertTrue(MenuBar.lastRoot === builder.root)
        XCTAssertEqual(KeyboardShortcuts.rows(root: builder.root).filter { $0.keys == "⌘?" }.map(\.path), ["Help › Owlink Help"])
    }

    /// `clearing` takes out only the commands on a taken shortcut, in
    /// submenus too, and says so when there is nothing to take out (the
    /// Help menu of a system without a command on ⌘? is left alone).
    func testClearingTakesOutOnlyTheCommandsOnATakenShortcut() throws {
        let taken = [Self.systemKey("Owlink Help", "openHelpLink:", "?")]
        XCTAssertNil(MenuBar.clearing(taken, from: UIMenu(title: "Help", identifier: .help, children: [])))
        XCTAssertNil(MenuBar.clearing(taken, from: Self.systemEdit()))
        XCTAssertNil(MenuBar.clearing([], from: Self.systemRootWithHelpOnItsOwnKey()))

        let tips = UICommand(title: "Tips", action: Selector(("showTips:")))
        let shifted = Self.systemKey("Other", "other:", "?", [.command, .shift])
        let menu = UIMenu(title: "Help", identifier: .help, children: [
            UIMenu(title: "", options: .displayInline, children: [Self.systemKey("Help", "showHelp:", "?"), tips]),
            shifted,
        ])
        let cleared = try XCTUnwrap(MenuBar.clearing(taken, from: menu))
        XCTAssertEqual(cleared.identifier, .help)
        XCTAssertEqual(cleared.title, "Help")
        XCTAssertEqual(commands(cleared).map(\.title), ["Tips", "Other"])
        XCTAssertEqual(MenuBar.keyCommands(in: cleared).map(\.title), ["Other"])
    }

    private func visibleKeys(_ element: UIMenuElement) -> [UIKeyCommand] {
        commands(element).compactMap { $0 as? UIKeyCommand }
            .filter { $0.input != nil && !$0.title.isEmpty && !$0.attributes.contains(.hidden) }
    }

    /// The list is the menu bar after Owlink's insertions, walked whole, as
    /// the Mac walks its main menu: every system Edit command with a key
    /// equivalent (Undo, Redo, Cut, Copy, Paste, Select All, Find…) is in
    /// it, with Owlink's own, in menu order, one row for each key command.
    func testShortcutListIncludesTheSystemsMenus() throws {
        let builder = build(Self.systemRoot())
        let root = builder.root
        let rows = KeyboardShortcuts.rows(root: root)

        // Every key command of the system's Edit menu, whatever it holds.
        let systemEdit = visibleKeys(Self.systemEdit())
        XCTAssertGreaterThanOrEqual(systemEdit.count, 12)
        for key in systemEdit {
            let keys = KeyboardShortcuts.name(input: try XCTUnwrap(key.input), modifiers: key.modifierFlags)
            XCTAssertTrue(rows.contains { $0.keys == keys && $0.path.hasPrefix("Edit › ") && $0.path.hasSuffix(" › " + key.title) },
                          "the system's Edit command \(key.title) (\(keys)) is not listed: \(rows)")
        }
        for want in [
            KeyboardShortcuts.Row(keys: "⌘Z", path: "Edit › Undo"),
            KeyboardShortcuts.Row(keys: "⇧⌘Z", path: "Edit › Redo"),
            KeyboardShortcuts.Row(keys: "⌘X", path: "Edit › Cut"),
            KeyboardShortcuts.Row(keys: "⌘C", path: "Edit › Copy"),
            KeyboardShortcuts.Row(keys: "⌘V", path: "Edit › Paste"),
            KeyboardShortcuts.Row(keys: "⌥⇧⌘V", path: "Edit › Paste and Match Style"),
            KeyboardShortcuts.Row(keys: "⌘A", path: "Edit › Select All"),
            KeyboardShortcuts.Row(keys: "⌘F", path: "Edit › Find › Find…"),
            KeyboardShortcuts.Row(keys: "⌘G", path: "Edit › Find › Find Next"),
            KeyboardShortcuts.Row(keys: "⌘:", path: "Edit › Spelling and Grammar › Show Spelling and Grammar"),
            // The other system menus Owlink keeps.
            KeyboardShortcuts.Row(keys: "⌘H", path: "Owlink › Hide Owlink"),
            KeyboardShortcuts.Row(keys: "⇧⌘W", path: "File › Close Window"),
            KeyboardShortcuts.Row(keys: "⌃⌘S", path: "View › Show Sidebar"),
            KeyboardShortcuts.Row(keys: "⌘M", path: "Window › Minimize"),
            // Owlink's own, where the menu bar has them.
            KeyboardShortcuts.Row(keys: "⌘S", path: "File › Save"),
            KeyboardShortcuts.Row(keys: "⌘L", path: "Edit › Go to Line…"),
            KeyboardShortcuts.Row(keys: "⌃⌘M", path: "Edit › Find › Mark All"),
            KeyboardShortcuts.Row(keys: "⌥⌘;", path: "Edit › Spelling and Grammar › Fix Typos…"),
            KeyboardShortcuts.Row(keys: "⇧⌘P", path: "View › Preview"),
            KeyboardShortcuts.Row(keys: "⌘F2", path: "Text › Bookmarks › Bookmark Line"),
            KeyboardShortcuts.Row(keys: "⌘B", path: "Format › Markdown › Bold"),
            KeyboardShortcuts.Row(keys: "⌥⌘/", path: "Cedric › Ask Cedric…"),
            KeyboardShortcuts.Row(keys: "⌘,", path: "Owlink › Settings…"),
            KeyboardShortcuts.Row(keys: "⌘?", path: "Help › Owlink Help"),
        ] {
            XCTAssertTrue(rows.contains(want), "\(want) not listed: \(rows)")
        }
        // What Owlink took out of the menu bar isn't listed: the system's
        // Format menu, and its Settings… item (Owlink's is, once).
        XCTAssertFalse(rows.contains { $0.path == "Format › Bold" }, "the removed system Format menu is listed")
        XCTAssertEqual(rows.filter { $0.keys == "⌘," }.map(\.path), ["Owlink › Settings…"])
        XCTAssertFalse(rows.contains { $0.keys == "⌘=" }, "the hidden ⌘= alias is listed")

        // One row for each visible key command in the menu bar, no more:
        // more than Owlink's insertions alone, by the system's commands.
        XCTAssertEqual(rows.count, visibleKeys(root).count)
        let own = KeyboardShortcuts.rows(MenuBar.insertions(hasFind: true, hasSpelling: true, hasAppSettings: true, hasHelp: true))
        XCTAssertEqual(Set(own.map(\.path)).subtracting(rows.map(\.path)).sorted(), [], "an Owlink command is missing from the whole list")
        let kept = visibleKeys(Self.systemRoot()).count - 2    // less Format › Bold and the system's Settings…
        XCTAssertEqual(rows.count, own.count + kept)

        // In menu order: the system's Undo before Owlink's Go to Line…,
        // the app menu first, Help last.
        let paths = rows.map(\.path)
        XCTAssertLessThan(try XCTUnwrap(paths.firstIndex(of: "Edit › Undo")), try XCTUnwrap(paths.firstIndex(of: "Edit › Go to Line…")))
        XCTAssertLessThan(try XCTUnwrap(paths.firstIndex(of: "Edit › Find › Find…")), try XCTUnwrap(paths.firstIndex(of: "Edit › Find › Mark All")))
        XCTAssertEqual(paths.first, "Owlink › Settings…")
        XCTAssertEqual(paths.last, "Help › Owlink Help")
    }

    /// The sheet shows that list: `MenuBar.apply` keeps the menu bar it
    /// built, and Keyboard Shortcuts reads it, the system's commands too.
    func testShortcutsSheetListsTheMenuBarAsBuilt() throws {
        // Before any build there is no menu bar to read: Owlink's own.
        MenuBar.resetRebuildForTesting()
        XCTAssertNil(MenuBar.lastRoot)
        XCTAssertFalse(KeyboardShortcuts.current.contains { $0.path == "Edit › Cut" })
        XCTAssertTrue(KeyboardShortcuts.current.contains(KeyboardShortcuts.Row(keys: "⌘S", path: "File › Save")))

        let builder = build(Self.systemRoot())
        XCTAssertTrue(MenuBar.lastRoot === builder.root)
        XCTAssertEqual(KeyboardShortcuts.current, KeyboardShortcuts.rows(root: builder.root))
        let sheet = try XCTUnwrap(HelpMenu.shortcutsSheet().viewControllers.first as? KeyboardShortcutsViewController)
        sheet.loadViewIfNeeded()
        let lines = sheet.textView.text.components(separatedBy: "\n")
        for want in ["⌘Z      Edit › Undo", "⇧⌘Z     Edit › Redo", "⌘X      Edit › Cut", "⌘C      Edit › Copy", "⌘V      Edit › Paste",
                     "⌘A      Edit › Select All", "⌘F      Edit › Find › Find…", "⌘S      File › Save", "⌘?      Help › Owlink Help"] {
            XCTAssertTrue(lines.contains(want), "\(want) is not a line of the sheet: \(lines)")
        }

        // A later build without the system's Find and Settings…: as it is then.
        var bare = Self.systemRoot().children.compactMap { $0 as? UIMenu }
        bare[0] = bare[0].replacingChildren([])
        bare[2] = bare[2].replacingChildren(bare[2].children.filter { ($0 as? UIMenu)?.identifier != .find })
        let later = build(UIMenu(title: "", identifier: .root, children: bare))
        XCTAssertTrue(MenuBar.lastRoot === later.root)
        XCTAssertTrue(KeyboardShortcuts.current.contains(KeyboardShortcuts.Row(keys: "⌃⌘M", path: "Edit › Mark All")))
        XCTAssertTrue(KeyboardShortcuts.current.contains(KeyboardShortcuts.Row(keys: "⌘,", path: "Cedric › Settings…")))
        XCTAssertTrue(KeyboardShortcuts.current.contains(KeyboardShortcuts.Row(keys: "⌘X", path: "Edit › Cut")))
        XCTAssertFalse(KeyboardShortcuts.current.contains { $0.path == "Edit › Find › Find…" })

        // A builder with no root (none of UIKit's): Owlink's own again.
        MenuBar.resetRebuildForTesting()
        XCTAssertNil(MenuBar.lastRoot)
        XCTAssertFalse(KeyboardShortcuts.current.isEmpty)
    }

    /// An app menu with no title of its own is still "Owlink"; an inline
    /// group adds no step; a hidden or untitled key command isn't listed.
    func testShortcutPathsFromAMenuTree() {
        let hidden = Self.systemKey("Alias", "undo:", "y")
        hidden.attributes = .hidden
        let root = UIMenu(title: "", identifier: .root, children: [
            UIMenu(title: "", identifier: .application, children: [Self.systemKey("Quit", "terminate:", "q")]),
            UIMenu(title: "Edit", identifier: .edit, children: [
                UIMenu(title: "Ignored", options: .displayInline, children: [Self.systemKey("Cut", "cut:", "x"), hidden]),
                UIKeyCommand(input: "j", modifierFlags: .command, action: Selector(("copy:"))),
                UICommand(title: "Delete", action: Selector(("delete:"))),
                UIMenu(title: "Find", children: [UIMenu(title: "", children: [Self.systemKey("Find…", "find:", "f")])]),
            ]),
        ])
        XCTAssertEqual(KeyboardShortcuts.rows(root: root), [
            KeyboardShortcuts.Row(keys: "⌘Q", path: "Owlink › Quit"),
            KeyboardShortcuts.Row(keys: "⌘X", path: "Edit › Cut"),
            KeyboardShortcuts.Row(keys: "⌘F", path: "Edit › Find › Find…"),
        ])
        XCTAssertEqual(KeyboardShortcuts.rows(root: UIMenu(title: "", identifier: .root, children: [])), [])
    }

    // MARK: Help in a menu bar without the system's Help

    private func topLevelTitles(_ root: UIMenu) -> [String] {
        root.children.compactMap { ($0 as? UIMenu)?.title }
    }

    /// Where Help ends up in the menu bar itself (not only the insertion's
    /// descriptor): in the system's Help; without one, a Help menu after
    /// Window; with neither, last in the menu bar. The five commands every
    /// time, once.
    func testHelpIsInTheBuiltMenuBarWhateverTheSystemHas() throws {
        for (window, help) in [(true, true), (true, false), (false, false), (false, true)] {
            let root = build(Self.systemRoot(window: window, help: help)).root
            let where_ = "window \(window), help \(help)"
            let titles = topLevelTitles(root)
            XCTAssertEqual(titles.filter { $0 == "Help" }.count, 1, where_)
            XCTAssertEqual(titles.last, "Help", where_)
            if window { XCTAssertEqual(titles.suffix(2), ["Window", "Help"], where_) }
            let menu = try XCTUnwrap(root.children.last as? UIMenu, where_)
            let items = commands(menu)
            XCTAssertEqual(items.map(\.title), Self.helpTitles, where_)
            XCTAssertEqual(items.map { HelpMenu.link(from: $0)?.url }, [AboutInfo.help, nil, AboutInfo.repository, AboutInfo.newIssue, AboutInfo.privacyPolicy], where_)
            XCTAssertEqual(commands(root).filter { Self.helpTitles.contains($0.title) }.count, 5, where_)
            XCTAssertEqual(menu.identifier == .help, help, where_)
            XCTAssertEqual(MenuBar.lastBuild.hasHelp, help, where_)
            XCTAssertEqual(MenuBar.lastBuild.hasWindow, window, where_)
            XCTAssertTrue(KeyboardShortcuts.rows(root: root).contains(KeyboardShortcuts.Row(keys: "⌘?", path: "Help › Owlink Help")), where_)
        }
    }

    /// The descriptor for a system with neither Help nor Window: Owlink's
    /// Help at the end of the menu bar's root, not after a menu that isn't there.
    func testMenuBarHelpWithNeitherHelpNorWindow() throws {
        let all = MenuBar.insertions(hasFind: true, hasSpelling: true, hasAppSettings: true, hasHelp: false, hasWindow: false)
        XCTAssertFalse(all.contains { $0.place == .startOf(.help) || $0.place == .after(.window) })
        let help = try XCTUnwrap(all.first { $0.place == .endOf(.root) })
        XCTAssertEqual(all.filter { $0.place == .endOf(.root) }.count, 1)
        XCTAssertEqual(help.menu.title, "Help")
        XCTAssertFalse(help.menu.options.contains(.displayInline))
        XCTAssertEqual(commands(help.menu).map(\.title), Self.helpTitles)
        XCTAssertTrue(KeyboardShortcuts.rows(all).contains(KeyboardShortcuts.Row(keys: "⌘?", path: "Help › Owlink Help")))
        // With the system's Help, a missing Window menu changes nothing.
        let withHelp = MenuBar.insertions(hasFind: true, hasSpelling: true, hasAppSettings: true, hasHelp: true, hasWindow: false)
        XCTAssertEqual(withHelp.filter { $0.place == .startOf(.help) }.count, 1)
        XCTAssertFalse(withHelp.contains { $0.place == .endOf(.root) })
    }

    // MARK: Keyboard Shortcuts goes up in the window the command came from

    private static let showShortcuts = #selector(HelpCommands.showKeyboardShortcuts(_:))

    private func host(_ root: UIViewController, size: CGSize = CGSize(width: 800, height: 600)) -> UIWindow {
        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        window.rootViewController = root
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        windows.append(window)
        return window
    }

    private func detachedPreview() -> DetachedPreviewViewController {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md").path
        let viewer = DetachedPreviewViewController(target: PreviewWindows.Target(documentPath: path, editorWindow: "w", title: "doc.md"))
        _ = host(UINavigationController(rootViewController: viewer))
        return viewer
    }

    /// The topmost controller `root` shows.
    private func top(_ root: UIViewController) -> UIViewController {
        var top = root
        while let shown = top.presentedViewController { top = shown }
        return top
    }

    private func spin(_ done: () -> Bool) {
        for _ in 0..<40 where !done() { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    }

    /// Sends the menu bar's command up the responder chain from `start`,
    /// as UIKit does from a window's first responder, to whoever answers.
    @discardableResult private func send(from start: UIResponder) throws -> AnyObject {
        let target = try XCTUnwrap(start.target(forAction: Self.showShortcuts, withSender: nil) as? NSObject, "no responder answers")
        target.perform(Self.showShortcuts, with: nil)
        return target
    }

    /// An editor's window and a detached preview's, both on screen: the
    /// command from either is answered by that window's own responder and
    /// its sheet goes up there, also when the other window already has
    /// one; a second ask in the same window doesn't stack another.
    func testKeyboardShortcutsOpensInTheWindowThatAsked() throws {
        let editor = editor(iPhone: false)
        let editorNav = try XCTUnwrap(editor.navigationController)
        let viewer = detachedPreview()
        let previewNav = try XCTUnwrap(viewer.navigationController)

        // From the preview's window (the last made key): there, not in the editor's.
        XCTAssertTrue(try send(from: viewer.preview.view) === viewer)
        spin { previewNav.presentedViewController != nil }
        XCTAssertTrue(HelpMenu.isShortcutsSheet(previewNav.presentedViewController), "not in the preview's window")
        XCTAssertNil(editorNav.presentedViewController, "in the editor's window, which didn't ask")

        // From the editor's window, with the preview's sheet up: in the editor's.
        XCTAssertTrue(try send(from: editor.textView) === editor)
        spin { editorNav.presentedViewController != nil }
        XCTAssertTrue(HelpMenu.isShortcutsSheet(editorNav.presentedViewController), "dropped: the other window has the sheet")

        // Again in each: still one sheet per window.
        let first = try XCTUnwrap(editorNav.presentedViewController)
        spin { first.viewIfLoaded?.window != nil && previewNav.presentedViewController?.viewIfLoaded?.window != nil }
        try send(from: editor.textView)
        try send(from: viewer.view)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertTrue(top(editorNav) === first)
        XCTAssertNil(top(previewNav).presentedViewController)
        XCTAssertTrue(HelpMenu.isShortcutsSheet(top(previewNav)))
    }

    // MARK: Who answers, and the guards (no presentation to wait for)
    //
    // This target has no host app, and UIKit never completes a
    // presentation here (SettingsAndCloseTests): the sheet on top of the
    // editor's sheet and not over an alert are tested in the real app
    // (OwlinkUITests/HelpShortcutsUITests.swift). Who answers the command
    // and what stops it are decisions the code takes before UIKit presents
    // anything, so they are tested here, with SettingsAndCloseTests'
    // stand-ins reporting what the app's presentation chain would and
    // recording what they are asked to present.

    typealias Stand = SettingsAndCloseTests.Stand

    /// A stand-in navigation controller, as SettingsAndCloseTests.StandNav,
    /// that also records what it is asked to present, as Stand does:
    /// StandNav's own `present` is UIKit's, which never completes here, so
    /// a presentation that shouldn't happen would go unseen.
    final class RecordingNav: UINavigationController {
        var presented: UIViewController?
        var presenting: UIViewController?
        var presentCalls: [UIViewController] = []
        override func present(_ controller: UIViewController, animated flag: Bool, completion: (() -> Void)? = nil) {
            presentCalls.append(controller)
        }
        override var presentedViewController: UIViewController? { presented }
        override var presentingViewController: UIViewController? { presenting }
    }

    /// An alert that records what it is asked to present.
    final class RecordingAlert: UIAlertController {
        var presentCalls: [UIViewController] = []
        override func present(_ controller: UIViewController, animated flag: Bool, completion: (() -> Void)? = nil) {
            presentCalls.append(controller)
        }
    }

    /// What UIViewController's own `present` is asked for while `body`
    /// runs (presenter, presented), presenting nothing; put back after.
    /// The editor hands a sheet to `super.present` when nothing it shows
    /// is on top of its navigation controller, which is also the case
    /// with an alert straight on it (sheetPresenter() skips an alert), so
    /// no stand-in's `present` sees that call.
    private func recordingBasePresent(_ body: () -> Void) -> [(UIViewController, UIViewController)] {
        let sel = #selector(UIViewController.present(_:animated:completion:))
        guard let method = class_getInstanceMethod(UIViewController.self, sel) else {
            XCTFail("no UIViewController.present")
            return []
        }
        final class Calls { var all: [(UIViewController, UIViewController)] = [] }
        let calls = Calls()
        typealias Present = @convention(block) (UIViewController, UIViewController, Bool, (@convention(block) () -> Void)?) -> Void
        let record: Present = { presenter, presented, _, _ in calls.all.append((presenter, presented)) }
        let original = method_setImplementation(method, imp_implementationWithBlock(record))
        defer { method_setImplementation(method, original) }
        body()
        return calls.all
    }

    /// An iPad's editor in a stand-in navigation controller, which shows
    /// what a test says it presents.
    private func standEditor() -> (RecordingNav, EditorViewController) {
        WindowSupport.overrideForTests = (multipleScenes: true, isPhone: false)
        let doc = TextDocument(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md"))
        doc.language.choose(.markdown)
        doc.text = "# Owls\n"
        let editor = EditorViewController(document: doc, readModeOnOpen: false)
        let nav = RecordingNav(rootViewController: editor)
        _ = host(nav, size: CGSize(width: 1024, height: 768))
        return (nav, editor)
    }

    /// `controller` with its view in a window, as a shown sheet's or
    /// alert's is.
    private func shown<C: UIViewController>(_ controller: C) -> C {
        let w = UIWindow(frame: CGRect(x: 0, y: 0, width: 10, height: 10))
        w.addSubview(controller.view)
        w.isHidden = false
        windows.append(w)
        return controller
    }

    private func answerer(_ responder: UIResponder) -> AnyObject? {
        responder.target(forAction: Self.showShortcuts, withSender: nil) as AnyObject?
    }

    /// Over a sheet of the editor's the editor still answers (the command
    /// doesn't fall through to another window) and the list goes on top;
    /// already up, nothing more; over an alert, nothing.
    func testKeyboardShortcutsOverTheEditorsSheetAndAlert() throws {
        let (nav, editor) = standEditor()
        XCTAssertTrue(editor.canPerformAction(Self.showShortcuts, withSender: nil))
        let sheet = shown(Stand())
        nav.presented = sheet
        sheet.presenting = nav
        XCTAssertEqual(EditorCommandRouting.modal(over: nav), .sheet)
        XCTAssertFalse(editor.canPerformAction(#selector(EditorViewController.goToLine), withSender: nil), "the sheet policy is as it was")
        XCTAssertTrue(editor.canPerformAction(Self.showShortcuts, withSender: nil))
        XCTAssertTrue(sheet.presentingViewController === nav)
        // The editor answers, and what it presents goes on the sheet.
        XCTAssertTrue(try send(from: editor.textView) === editor)
        XCTAssertEqual(sheet.presentCalls.count, 1, "not presented on the editor's sheet")
        XCTAssertTrue(HelpMenu.isShortcutsSheet(sheet.presentCalls.first), "not on top of the editor's sheet")

        // From the sheet: it hands its commands to its presenter, the
        // editor's navigation controller (the app's own), which leads to
        // its editor.
        let appEditor = self.editor(iPhone: false)
        let appNav = try XCTUnwrap(appEditor.navigationController as? EditorNavigationController)
        XCTAssertTrue(answerer(appNav) === appEditor)
        let over = Stand()
        over.forwardTo = appNav
        XCTAssertTrue(answerer(over) === appEditor, "from a sheet over the editor, not its editor")

        // Already up on that sheet: the guard's own decision, and nothing
        // more is presented, on the editor's sheet or on the list. The
        // list is a recording stand-in for the sheet just presented (a
        // Shortcuts sheet, as HelpMenu.isShortcutsSheet tells): with the
        // guard gone the editor would present on it, the topmost.
        let list = shown(RecordingNav(rootViewController: KeyboardShortcutsViewController(rows: KeyboardShortcuts.current)))
        sheet.presented = list
        list.presenting = sheet
        XCTAssertTrue(editor.sheetPresenter() === list, "the list isn't where the editor would present")
        XCTAssertTrue(HelpMenu.isShortcutsSheet(editor.sheetPresenter()))
        XCTAssertTrue(editor.canPerformAction(Self.showShortcuts, withSender: nil))
        XCTAssertTrue(try send(from: editor.textView) === editor)
        XCTAssertEqual(sheet.presentCalls.count, 1, "a second sheet")
        XCTAssertTrue(list.presentCalls.isEmpty, "a second sheet on the first (the list)")
        sheet.presented = nil

        // An alert on the editor: the editor still answers (the command
        // goes to no other window) and presents nothing.
        let alert = RecordingAlert(title: "Owls", message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        _ = shown(alert)
        nav.presented = alert
        XCTAssertEqual(EditorCommandRouting.modal(over: nav), .alert)
        XCTAssertTrue(editor.canPerformAction(Self.showShortcuts, withSender: nil))
        XCTAssertTrue(answerer(editor.textView) === editor)
        let base = recordingBasePresent {
            editor.showKeyboardShortcuts(nil)
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        }
        XCTAssertTrue(base.isEmpty, "presented with an alert up: \(base.map { "\(type(of: $0.1)) by \(type(of: $0.0))" })")
        XCTAssertTrue(nav.presentCalls.isEmpty, "under the alert, on the editor's navigation controller")
        XCTAssertTrue(alert.presentCalls.isEmpty, "over the alert")

        // An alert on the editor's sheet: nothing goes on the sheet under
        // it (where the editor would present) nor on the alert.
        nav.presented = sheet
        sheet.presented = alert
        XCTAssertEqual(EditorCommandRouting.modal(over: nav), .alert)
        XCTAssertTrue(editor.sheetPresenter() === sheet)
        editor.showKeyboardShortcuts(nil)
        XCTAssertEqual(sheet.presentCalls.count, 1, "over an alert")
        XCTAssertTrue(alert.presentCalls.isEmpty, "over an alert")
        // With the alert gone the same call presents: the alert stopped it.
        sheet.presented = nil
        XCTAssertEqual(EditorCommandRouting.modal(over: nav), .sheet)
        editor.showKeyboardShortcuts(nil)
        XCTAssertEqual(sheet.presentCalls.count, 2, "nothing without the alert either")
        XCTAssertTrue(HelpMenu.isShortcutsSheet(sheet.presentCalls.last))
    }

    /// Each scene delegate answers for its own window: the browser's scene
    /// presents over its own root (or hands the command to the editor it
    /// shows), a preview's over its own, also when the other window
    /// already has the sheet. The browser, the preview and the editor
    /// answer for themselves.
    func testSceneDelegatesAnswerForTheirOwnWindow() throws {
        let browserRoot = Stand()
        let scene = SceneDelegate()
        scene.window = host(browserRoot)
        let previewRoot = Stand()
        let previewScene = PreviewSceneDelegate()
        previewScene.window = host(previewRoot)

        XCTAssertTrue(try send(from: previewScene) === previewScene)
        XCTAssertEqual(previewRoot.presentCalls.count, 1, "not in the preview's window, which asked")
        XCTAssertTrue(HelpMenu.isShortcutsSheet(previewRoot.presentCalls.first))
        XCTAssertNil(browserRoot.presentedViewController, "in the window that didn't ask")
        XCTAssertTrue(browserRoot.presentCalls.isEmpty, "in the window that didn't ask")
        // The preview window's sheet stays up from here on.
        previewRoot.presented = previewRoot.presentCalls.first

        XCTAssertTrue(try send(from: scene) === scene)
        XCTAssertEqual(browserRoot.presentCalls.count, 1, "dropped: the other window has the sheet")
        XCTAssertTrue(HelpMenu.isShortcutsSheet(browserRoot.presentCalls.first), "dropped: the other window has the sheet")
        XCTAssertEqual(previewRoot.presentCalls.count, 1, "in the window that didn't ask")

        // Again in each, each with its sheet up: still one per window.
        browserRoot.presented = browserRoot.presentCalls.first
        XCTAssertTrue(try send(from: scene) === scene)
        XCTAssertTrue(try send(from: previewScene) === previewScene)
        XCTAssertEqual(browserRoot.presentCalls.count, 1, "a second sheet on the first")
        XCTAssertEqual(previewRoot.presentCalls.count, 1, "a second sheet on the first")
        browserRoot.presented = nil

        // With an editor up in that window, the scene hands it to the
        // editor, over a sheet of the editor's too, and the editor
        // presents (on its sheet), not the scene (over its root).
        let (nav, editor) = standEditor()
        browserRoot.presented = nav
        XCTAssertTrue(scene.target(forAction: Self.showShortcuts, withSender: nil) as AnyObject === editor)
        let sheet = shown(Stand())
        nav.presented = sheet
        XCTAssertTrue(scene.target(forAction: Self.showShortcuts, withSender: nil) as AnyObject === editor)
        XCTAssertTrue(try send(from: scene) === editor)
        XCTAssertEqual(sheet.presentCalls.count, 1, "the editor didn't present on its sheet")
        XCTAssertTrue(HelpMenu.isShortcutsSheet(sheet.presentCalls.first))
        XCTAssertEqual(browserRoot.presentCalls.count, 1, "the scene presented over its root with an editor up")
        // The preview's scene has no editor to hand it to.
        XCTAssertTrue(answerer(previewScene) === previewScene)
        // No editor up any more: the scene answers again.
        browserRoot.presented = nil
        XCTAssertTrue(answerer(scene) === scene)

        // The document browser itself answers too.
        let browser = DocumentBrowserViewController()
        XCTAssertTrue(browser.target(forAction: Self.showShortcuts, withSender: nil) as AnyObject === browser)
        // The detached preview answers from anywhere in its window.
        let viewer = detachedPreview()
        XCTAssertTrue(answerer(viewer) === viewer)
        XCTAssertTrue(answerer(viewer.preview.view) === viewer)
        // The editor, from its text.
        XCTAssertTrue(answerer(editor.textView) === editor)
        // The app delegate's, at the end of every chain, isn't built into
        // this target; the window it picks is
        // testLastResortWindowIsNeverAGuess.
    }

    /// `presentShortcuts(over:)`: on the topmost controller, once; not over
    /// an alert; nothing without a root.
    func testPresentShortcutsOverARoot() throws {
        XCTAssertFalse(HelpMenu.presentShortcuts(over: nil))
        // Nothing presented: on the root itself.
        let bare = Stand()
        XCTAssertTrue(HelpMenu.presentShortcuts(over: bare))
        XCTAssertEqual(bare.presentCalls.count, 1)
        XCTAssertTrue(HelpMenu.isShortcutsSheet(bare.presentCalls.first))

        let root = Stand()
        let sheet = Stand()
        root.presented = sheet
        XCTAssertTrue(HelpMenu.presentShortcuts(over: root))
        XCTAssertEqual(sheet.presentCalls.count, 1, "not on the topmost controller")
        XCTAssertTrue(root.presentCalls.isEmpty, "under the sheet")
        sheet.presented = try XCTUnwrap(sheet.presentCalls.first)
        XCTAssertTrue(HelpMenu.isShortcutsSheet(sheet.presentedViewController))
        XCTAssertFalse(HelpMenu.presentShortcuts(over: root), "a second sheet on the first")
        XCTAssertNil(sheet.presentedViewController?.presentedViewController)
        XCTAssertEqual(sheet.presentCalls.count, 1, "a second sheet on the first")
        XCTAssertTrue(root.presentCalls.isEmpty)

        // A sheet on its way out isn't presented on: the root takes it.
        let leaving = Stand()
        let going = Stand()
        going.dismissing = true
        leaving.presented = going
        XCTAssertTrue(HelpMenu.presentShortcuts(over: leaving))
        XCTAssertEqual(leaving.presentCalls.count, 1)
        XCTAssertTrue(going.presentCalls.isEmpty, "on a sheet on its way out")

        let other = Stand()
        let alert = UIAlertController(title: "Owls", message: nil, preferredStyle: .alert)
        other.presented = alert
        XCTAssertFalse(HelpMenu.presentShortcuts(over: other))
        XCTAssertNil(alert.presentedViewController)
        XCTAssertTrue(other.presentCalls.isEmpty, "under an alert")
        // An alert on a sheet: neither.
        let under = Stand()
        let covered = Stand()
        under.presented = covered
        covered.presented = alert
        XCTAssertFalse(HelpMenu.presentShortcuts(over: under))
        XCTAssertTrue(covered.presentCalls.isEmpty, "under an alert")
        XCTAssertTrue(under.presentCalls.isEmpty, "under an alert")
        XCTAssertNil(alert.presentedViewController)
    }

    /// AppDelegate's last resort never guesses between windows: the only
    /// active one, or among several active the only key one, else none.
    func testLastResortWindowIsNeverAGuess() {
        typealias C = HelpMenu.Candidate<String>
        XCTAssertNil(HelpMenu.lastResort([C]()))
        XCTAssertEqual(HelpMenu.lastResort([C(active: true, key: false, root: "a")]), "a")
        XCTAssertEqual(HelpMenu.lastResort([C(active: false, key: true, root: "background"), C(active: true, key: false, root: "a")]), "a")
        XCTAssertNil(HelpMenu.lastResort([C(active: false, key: true, root: "background")]))
        // An editor and a detached preview both active, each with a key
        // window of its own scene: which one asked is not known.
        XCTAssertNil(HelpMenu.lastResort([C(active: true, key: true, root: "editor"), C(active: true, key: true, root: "preview")]))
        XCTAssertNil(HelpMenu.lastResort([C(active: true, key: false, root: "editor"), C(active: true, key: false, root: "preview")]))
        XCTAssertEqual(HelpMenu.lastResort([C(active: true, key: false, root: "editor"), C(active: true, key: true, root: "preview")]), "preview")
        XCTAssertEqual(HelpMenu.lastResort([C(active: true, key: true, root: "editor"), C(active: true, key: false, root: "preview"),
                                            C(active: false, key: true, root: "background")]), "editor")
        XCTAssertNil(HelpMenu.lastResort([C(active: true, key: true, root: nil), C(active: true, key: false, root: "preview")]))
    }
}
