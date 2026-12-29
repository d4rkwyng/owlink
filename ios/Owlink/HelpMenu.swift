import UIKit
import CedricCore

/// The Help menu's commands in the menu bar. AppDelegate handles the
/// links: it is last in every responder chain, so they open with a
/// document open or not, from an editor's window, the document browser or
/// a preview window (the editor and the browser don't know that selector
/// and pass it on). A protocol, not AppDelegate's own methods, because
/// AppDelegate isn't in the snapshot tests' target and MenuBar, which
/// names the selectors, is.
///
/// Keyboard Shortcuts is a sheet, so it belongs to one window: the one
/// the command came from. The responders inside each kind of scene answer
/// `showKeyboardShortcuts(_:)` themselves (the editor, the document
/// browser, the detached preview, and both scene delegates for a window
/// with no first responder), so the responder chain of the focused window
/// finds its own and the sheet goes up there. AppDelegate's is the last
/// resort only (`HelpMenu.lastResort`).
@objc @MainActor protocol HelpCommands {
    /// Opens the `HelpMenu.Link` named by the sender's `propertyList` (a
    /// `UICommand` or `UIKeyCommand` from the menu bar).
    func openHelpLink(_ sender: Any?)
    /// Help › Keyboard Shortcuts: the sheet, in the window the command
    /// came from.
    func showKeyboardShortcuts(_ sender: Any?)
}

/// Help, as the Mac's (Sources/CedricApp/HelpMenu.swift): Owlink Help (the
/// manual at this version's release tag, ⌘?), Keyboard Shortcuts (every
/// menu shortcut), Owlink on GitHub, Report an Issue… and Privacy Policy.
/// The URLs are the shared core's (AboutInfo), so the two apps can't point at different
/// places. In the iPad menu bar (MenuBar) and, for an iPhone, which has no
/// menu bar, at the end of the ••• menu's More › (`touchMenu`).
enum HelpMenu {
    /// A web page Help opens. Its raw value is the command's `propertyList`:
    /// a name, not a URL, so a command can only open one of these.
    enum Link: String, CaseIterable {
        case help, repository, newIssue, privacy

        var url: URL {
            switch self {
            case .help: AboutInfo.help
            case .repository: AboutInfo.repository
            case .newIssue: AboutInfo.newIssue
            case .privacy: AboutInfo.privacyPolicy
            }
        }

        var title: String {
            switch self {
            case .help: String(localized: "Owlink Help")
            case .repository: String(localized: "Owlink on GitHub")
            case .newIssue: String(localized: "Report an Issue…")
            case .privacy: String(localized: "Privacy Policy")
            }
        }
    }

    static var shortcutsTitle: String { String(localized: "Keyboard Shortcuts") }

    /// The link a menu-bar command names, if it is one of Help's.
    static func link(from sender: Any?) -> Link? {
        ((sender as? UICommand)?.propertyList as? String).flatMap(Link.init(rawValue:))
    }

    /// Opens a page in the browser. The tests record instead.
    @MainActor static var openURL: @MainActor (URL) -> Void = { url in
        UIApplication.shared.open(url)
    }

    /// The ••• menu's Help ›, for touch: the menu bar's five, the same
    /// titles and links, each a UIAction (the ••• menu doesn't route
    /// through the responder chain). `showShortcuts` presents the sheet
    /// from the editor (on top of whatever it shows).
    @MainActor static func touchMenu(showShortcuts: @escaping @MainActor () -> Void) -> UIMenu {
        func action(_ link: Link, _ symbol: String) -> UIAction {
            let a = UIAction(title: link.title, image: UIImage(systemName: symbol)) { _ in openURL(link.url) }
            a.accessibilityIdentifier = "editor.menu.help.\(link.rawValue)"
            return a
        }
        let shortcuts = UIAction(title: shortcutsTitle, image: UIImage(systemName: "keyboard")) { _ in showShortcuts() }
        shortcuts.accessibilityIdentifier = "editor.menu.help.shortcuts"
        let menu = UIMenu(title: String(localized: "Help"), image: UIImage(systemName: "questionmark.circle"), children: [
            UIMenu(options: .displayInline, children: [action(.help, "book"), shortcuts]),
            UIMenu(options: .displayInline, children: [action(.repository, "chevron.left.forwardslash.chevron.right"),
                                                       action(.newIssue, "exclamationmark.bubble"),
                                                       action(.privacy, "hand.raised")]),
        ])
        return menu
    }

    /// The Keyboard Shortcuts sheet, in its navigation controller (for
    /// the Done button).
    @MainActor static func shortcutsSheet() -> UINavigationController {
        let nav = UINavigationController(rootViewController: KeyboardShortcutsViewController(rows: KeyboardShortcuts.current))
        nav.modalPresentationStyle = .formSheet
        nav.sheetPresentationController?.detents = [.medium(), .large()]
        nav.sheetPresentationController?.prefersGrabberVisible = true
        return nav
    }

    /// Whether `controller` is the Keyboard Shortcuts sheet (so a second
    /// ask doesn't stack another on it).
    @MainActor static func isShortcutsSheet(_ controller: UIViewController?) -> Bool {
        (controller as? UINavigationController)?.viewControllers.first is KeyboardShortcutsViewController
    }

    /// Where the menu bar's Keyboard Shortcuts goes in a window whose
    /// responder got the command: on the topmost controller `root` shows
    /// that isn't on its way out. Not over an alert (it takes the keys and
    /// is answered first), and nothing when the sheet is already up in
    /// this window (another window's sheet doesn't count). Returns whether
    /// it presented.
    @MainActor @discardableResult static func presentShortcuts(over root: UIViewController?) -> Bool {
        guard var top = root else { return false }
        while let shown = top.presentedViewController, !shown.isBeingDismissed { top = shown }
        guard !(top is UIAlertController), !isShortcutsSheet(top) else { return false }
        top.present(shortcutsSheet(), animated: true)
        return true
    }

    /// UI tests only: the launch argument that adds `uiTestShortcutsKey`.
    static let uiTestShortcutsKeyArgument = "-OwlinkUITestShortcutsKey"

    /// UI tests only (OwlinkUITests/HelpShortcutsUITests.swift), never in a
    /// release build or a launch without `-OwlinkUITestShortcutsKey`: ⌃⌥⇧⌘K,
    /// a hidden key command in the main menu that sends the menu bar's own
    /// `showKeyboardShortcuts(_:)` up the responder chain from the key
    /// window's first responder (or the window itself), as UIKit does for
    /// Help › Keyboard Shortcuts, so the per-window routing the tests check
    /// is the real one. It is needed because Help › Keyboard Shortcuts has
    /// no key of its own, XCUITest can't open the iPad menu bar, and the
    /// ••• menu (which calls the editor directly, not the chain) isn't
    /// reachable over Settings or an alert, nor in the document browser or
    /// a preview window at all. Its own `propertyList` keeps it distinct from
    /// the menu bar's command (UIKit refuses two of the same action and
    /// property list); it is added after the menu is read for the Shortcuts
    /// list, and hidden, so it isn't listed.
    @MainActor static func uiTestShortcutsKey(arguments: [String] = ProcessInfo.processInfo.arguments,
                                              enabled: Bool = TestLaunch.enabled) -> UIKeyCommand? {
        guard enabled, arguments.contains(uiTestShortcutsKeyArgument) else { return nil }
        let key = UIKeyCommand(title: shortcutsTitle, action: #selector(HelpCommands.showKeyboardShortcuts(_:)),
                               input: "k", modifierFlags: [.control, .alternate, .shift, .command],
                               propertyList: "uiTestShortcutsKey")
        key.attributes = .hidden
        key.wantsPriorityOverSystemBehavior = true
        return key
    }

    /// A window AppDelegate might present in when no responder in the
    /// command's own window answered (none of Owlink's scenes: each has
    /// its own).
    struct Candidate<Root> {
        /// Its scene is foreground-active.
        var active: Bool
        /// It is the app's key window.
        var key: Bool
        var root: Root?
    }

    /// The last resort's window: the only foreground-active one, or among
    /// several the only key one. Otherwise none: the command doesn't say
    /// which window it came from, and a guess could open the sheet in a
    /// window the user isn't looking at.
    static func lastResort<Root>(_ candidates: [Candidate<Root>]) -> Root? {
        let active = candidates.filter(\.active)
        if active.count == 1 { return active[0].root }
        let key = active.filter(\.key)
        return key.count == 1 ? key[0].root : nil
    }

    /// AppDelegate's `showKeyboardShortcuts(_:)`.
    @MainActor static func presentShortcutsAsLastResort() {
        let candidates = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.map { scene in
            let window = scene.windows.first(where: \.isKeyWindow) ?? scene.keyWindow ?? scene.windows.first
            return Candidate(active: scene.activationState == .foregroundActive, key: window?.isKeyWindow == true,
                             root: window?.rootViewController)
        }
        presentShortcuts(over: lastResort(candidates))
    }
}

/// Help › Keyboard Shortcuts' list: every key command in the menu bar, the
/// system's menus that Owlink keeps (Edit's Undo, Cut, Copy, Paste, Find…)
/// as well as Owlink's own, read from the main menu as last built
/// (`MenuBar.lastRoot`), as the Mac walks NSApp.mainMenu, so it can't
/// drift from the menu bar; written as the Mac's MenuShortcuts.name
/// ("⇧⌘T", modifiers in the order ⌃⌥⇧⌘) with the menu path ("File › Save").
@MainActor enum KeyboardShortcuts {
    struct Row: Equatable {
        let keys: String
        let path: String
    }

    /// "⌃⌥⇧⌘" then the key: arrows, F-keys, Return and the like by their
    /// symbols, letters in capitals. An upper-case input (none in Owlink's
    /// menus, but the Mac's rule) counts as ⇧. Only a one-character
    /// input: UIKit names arrows, Escape and F-keys with capitals
    /// ("UIKeyInputUpArrow"), which aren't ⇧.
    static func name(input: String, modifiers: UIKeyModifierFlags) -> String {
        var s = ""
        if modifiers.contains(.control) { s += "⌃" }
        if modifiers.contains(.alternate) { s += "⌥" }
        let shiftedCharacter = input.count == 1 && input != input.lowercased()
        if modifiers.contains(.shift) || shiftedCharacter { s += "⇧" }
        if modifiers.contains(.command) { s += "⌘" }
        switch input {
        case UIKeyCommand.inputUpArrow: s += "↑"
        case UIKeyCommand.inputDownArrow: s += "↓"
        case UIKeyCommand.inputLeftArrow: s += "←"
        case UIKeyCommand.inputRightArrow: s += "→"
        case UIKeyCommand.inputEscape: s += "⎋"
        case UIKeyCommand.inputPageUp: s += "⇞"
        case UIKeyCommand.inputPageDown: s += "⇟"
        case UIKeyCommand.inputHome: s += "↖"
        case UIKeyCommand.inputEnd: s += "↘"
        case UIKeyCommand.inputDelete: s += "⌦"
        case "\u{8}": s += "⌫"
        case "\r": s += "↩"
        case "\t": s += "⇥"
        case " ": s += "␣"
        default:
            // F1–F12: UIKit's constants (UIKeyCommand.f1…), or U+F704–U+F70F
            // (NSF1FunctionKey… on the Mac; MenuBar.functionKeyF2).
            if let index = functionKeys.firstIndex(of: input) {
                s += "F\(index + 1)"
            } else if let v = input.unicodeScalars.first?.value, input.unicodeScalars.count == 1, (0xF704...0xF70F).contains(v) {
                s += "F\(v - 0xF703)"
            } else {
                s += input.uppercased()
            }
        }
        return s
    }

    /// UIKit's F1–F12 inputs, in order.
    static let functionKeys = [UIKeyCommand.f1, UIKeyCommand.f2, UIKeyCommand.f3, UIKeyCommand.f4, UIKeyCommand.f5, UIKeyCommand.f6,
                               UIKeyCommand.f7, UIKeyCommand.f8, UIKeyCommand.f9, UIKeyCommand.f10, UIKeyCommand.f11, UIKeyCommand.f12]

    /// Where an insertion's commands appear: the system menu it goes in
    /// ("Edit › Find"), or nothing for a menu of its own beside them
    /// (`.after`), whose title starts the path.
    static func basePath(_ place: MenuBar.Place) -> [String] {
        switch place {
        case .after: return []
        case .startOf(let id), .endOf(let id), .replacing(let id):
            switch id {
            case .file: return [String(localized: "File")]
            case .edit: return [String(localized: "Edit")]
            case .find: return [String(localized: "Edit"), String(localized: "Find")]
            case .spelling: return [String(localized: "Edit"), String(localized: "Spelling and Grammar")]
            case .view: return [String(localized: "View")]
            case .help: return [String(localized: "Help")]
            case .preferences, .application: return ["Owlink"]
            default: return []
            }
        }
    }

    /// The titled, visible key commands under `element`, in menu order,
    /// each with its path. A submenu's title is a step of the path; an
    /// inline group's isn't. Hidden aliases (⌘= for Bigger) aren't listed;
    /// the command they stand in for is.
    private static func collect(_ element: UIMenuElement, _ path: [String], into out: inout [Row]) {
        switch element {
        case let menu as UIMenu:
            var inner = path
            if !menu.options.contains(.displayInline) {
                if !menu.title.isEmpty {
                    inner.append(menu.title)
                } else if menu.identifier == .application {
                    inner.append("Owlink")
                }
            }
            for child in menu.children { collect(child, inner, into: &out) }
        case let key as UIKeyCommand:
            guard let input = key.input, !key.title.isEmpty, !key.attributes.contains(.hidden) else { return }
            out.append(Row(keys: name(input: input, modifiers: key.modifierFlags), path: (path + [key.title]).joined(separator: " › ")))
        default:
            break
        }
    }

    /// Every titled, visible key command in `insertions` (Owlink's
    /// additions only), in menu order.
    static func rows(_ insertions: [MenuBar.Insertion]) -> [Row] {
        var out: [Row] = []
        for i in insertions { collect(i.menu, basePath(i.place), into: &out) }
        return out
    }

    /// Every titled, visible key command in the main menu `root` (the
    /// builder's `.root` after `MenuBar.apply`), in menu order: the
    /// system's commands and Owlink's alike.
    static func rows(root: UIMenu) -> [Row] {
        var out: [Row] = []
        for child in root.children { collect(child, [], into: &out) }
        return out
    }

    /// The menu bar as last built, the system's commands included. Before
    /// any build (or from a builder with no root) there is no menu bar to
    /// read: Owlink's own commands, placed as the last build found the
    /// system's menus.
    static var current: [Row] {
        if let root = MenuBar.lastRoot {
            let all = rows(root: root)
            if !all.isEmpty { return all }
        }
        let built = MenuBar.lastBuild
        return rows(MenuBar.insertions(hasFind: built.hasFind, hasSpelling: built.hasSpelling,
                                       hasAppSettings: built.hasAppSettings, hasHelp: built.hasHelp, hasWindow: built.hasWindow))
    }

    /// The sheet's text: the keys in a column as wide as the widest (six
    /// at least, as on the Mac), two spaces, the path; one row a line.
    static func text(_ rows: [Row]) -> String {
        let width = max(rows.map(\.keys.count).max() ?? 0, 6) + 2
        return rows.map { row in
            row.keys + String(repeating: " ", count: max(width - row.keys.count, 1)) + row.path
        }.joined(separator: "\n")
    }
}

/// Help › Keyboard Shortcuts: the list, monospaced so the keys line up,
/// read-only (selectable, to copy a line), scrolling, with Done.
final class KeyboardShortcutsViewController: UIViewController {
    let rows: [KeyboardShortcuts.Row]
    let textView = UITextView()

    init(rows: [KeyboardShortcuts.Row]) {
        self.rows = rows
        super.init(nibName: nil, bundle: nil)
        title = HelpMenu.shortcutsTitle
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        view.accessibilityIdentifier = "help.shortcuts"
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: String(localized: "Done"), style: .done, target: self, action: #selector(done))
        navigationItem.rightBarButtonItem?.accessibilityIdentifier = "help.shortcuts.done"
        textView.translatesAutoresizingMaskIntoConstraints = false
        textView.isEditable = false
        textView.isSelectable = true
        textView.alwaysBounceVertical = true
        textView.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .monospacedSystemFont(ofSize: 13, weight: .regular))
        textView.adjustsFontForContentSizeCategory = true
        textView.textContainerInset = UIEdgeInsets(top: 10, left: 6, bottom: 10, right: 6)
        textView.text = KeyboardShortcuts.text(rows)
        textView.accessibilityLabel = HelpMenu.shortcutsTitle
        textView.accessibilityIdentifier = "help.shortcuts.text"
        view.addSubview(textView)
        NSLayoutConstraint.activate([
            textView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            textView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            textView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    @objc private func done() { dismiss(animated: true) }
}
