import UIKit
import CedricCore
import os

/// The iPad menu bar (and the ⌘-hold overlay, and hardware-keyboard
/// shortcuts): what AppDelegate.buildMenu adds to the system's menus,
/// built here so the snapshot tests can check it (AppDelegate itself is
/// not in that target).
enum MenuBar {
    /// ⌘, and the menu build, for `log stream --predicate 'category == "Settings-key"'`.
    /// Times are seconds of system uptime, so a build, a scene connecting and a
    /// ⌘, can be put in order. (A rebuild retry delivered is logged at `.notice`:
    /// the backstop below should not be needed; if it ever fires, this shows it.)
    static let log = Logger(subsystem: "app.owlink.ios", category: "Settings-key")
    static func stamp() -> String { String(format: "%.3f", ProcessInfo.processInfo.systemUptime) }
    /// The gate only (a debug build, TestLaunch, and `-OwlinkGateMenuReady`
    /// in the launch): a 6-point view named `menu.built` appears in the
    /// window once `apply` has run. The menu bar is built only when the
    /// first hardware key of a launch arrives (os_log category
    /// Settings-key; nothing app-side builds it earlier: setNeedsRebuild,
    /// setNeedsRevalidate and UIMainMenuSystem.setBuildConfiguration were
    /// tried), and a ⌘, that beats that build goes to the system (its
    /// Settings app). The tests send one plain key first, then wait for
    /// this marker, then press ⌘,. Never in a production code path.
    static let menuReadyArgument = "-OwlinkGateMenuReady"
    static let menuDidBuild = Notification.Name("net.cyduck.owlink.menuDidBuild")
    @MainActor static func menuReadyMarkerWanted(arguments: [String] = ProcessInfo.processInfo.arguments,
                                                 enabled: Bool = TestLaunch.enabled) -> Bool {
        enabled && arguments.contains(menuReadyArgument)
    }
    /// Where a menu goes in the system's main menu.
    enum Place: Equatable {
        case startOf(UIMenu.Identifier), endOf(UIMenu.Identifier), after(UIMenu.Identifier)
        /// In place of the menu itself (`replace(menu:with:)`), not only
        /// its children: nothing of the system's menu (its own command,
        /// its ⌘,) is left behind.
        case replacing(UIMenu.Identifier)
    }

    struct Insertion {
        let menu: UIMenu
        let place: Place
    }

    /// What `build` does to the system's menus: `UIMenuBuilder`'s calls,
    /// behind a protocol so the snapshot tests can record them.
    @MainActor protocol Editing {
        func menu(for identifier: UIMenu.Identifier) -> UIMenu?
        func remove(menu identifier: UIMenu.Identifier)
        func insertChild(_ menu: UIMenu, atStartOfMenu identifier: UIMenu.Identifier)
        func insertChild(_ menu: UIMenu, atEndOfMenu identifier: UIMenu.Identifier)
        func insertSibling(_ menu: UIMenu, afterMenu identifier: UIMenu.Identifier)
        func replace(menu identifier: UIMenu.Identifier, with menu: UIMenu)
    }

    /// The app's own builder.
    @MainActor struct BuilderEditing: Editing {
        let builder: any UIMenuBuilder
        func menu(for identifier: UIMenu.Identifier) -> UIMenu? { builder.menu(for: identifier) }
        func remove(menu identifier: UIMenu.Identifier) { builder.remove(menu: identifier) }
        func insertChild(_ menu: UIMenu, atStartOfMenu identifier: UIMenu.Identifier) { builder.insertChild(menu, atStartOfMenu: identifier) }
        func insertChild(_ menu: UIMenu, atEndOfMenu identifier: UIMenu.Identifier) { builder.insertChild(menu, atEndOfMenu: identifier) }
        func insertSibling(_ menu: UIMenu, afterMenu identifier: UIMenu.Identifier) { builder.insertSibling(menu, afterMenu: identifier) }
        func replace(menu identifier: UIMenu.Identifier, with menu: UIMenu) { builder.replace(menu: identifier, with: menu) }
    }

    /// F2's input character (NSF2FunctionKey on the Mac), the binding
    /// Bookmarks have always had. UIKit has a named constant too,
    /// `UIKeyCommand.f2`; Keyboard Shortcuts names either one "F2"
    /// (KeyboardShortcuts.name).
    static let functionKeyF2 = "\u{F705}"

    /// UI tests only: the launch argument that adds `uiTestBookmarkKeys`.
    static let uiTestBookmarkKeysArgument = "-OwlinkUITestBookmarkKeys"
    /// The letters of `uiTestBookmarkKeys`, each with ⌃⌥⇧⌘.
    static let uiTestBookmarkAllMatchesInput = "m", uiTestClearBookmarksInput = "x"

    /// UI tests only (OwlinkUITests/FindFocusBookmarkUITests.swift), never
    /// in a release build or a launch without `-OwlinkUITestBookmarkKeys`:
    /// ⌃⌥⇧⌘M and ⌃⌥⇧⌘X, hidden key commands in the main menu with the
    /// actions of Text › Bookmarks › Bookmark All Matches (⌥⌘F2) and Clear
    /// Bookmarks (⇧⌘F2). UIKit finds their target and asks
    /// `canPerformAction` along the first responder's chain exactly as for
    /// the F2 commands, so whether each is on while the Find field has the
    /// keyboard is the real answer. They are needed because a synthesized
    /// F2 chord did nothing on the iOS 27.2 iPad simulator (⇧⌘F2 with the
    /// text focused left the bookmarks; 2026-11-29), while ⌃⌥⇧⌘ with a
    /// letter arrives (HelpMenu.uiTestShortcutsKey), and XCUITest can't
    /// open the iPad menu bar. Their own `propertyList` keeps them distinct
    /// from the menu bar's commands (UIKit refuses two of the same action
    /// and property list); they are added after the menu is read for the
    /// Shortcuts list, and hidden, so they aren't listed.
    @MainActor static func uiTestBookmarkKeys(arguments: [String] = ProcessInfo.processInfo.arguments,
                                              enabled: Bool = TestLaunch.enabled) -> [UIKeyCommand] {
        guard enabled, arguments.contains(uiTestBookmarkKeysArgument) else { return [] }
        let keys = [
            UIKeyCommand(title: String(localized: "Bookmark All Matches"), action: #selector(EditorViewController.bookmarkAllMatchesMenu(_:)),
                         input: uiTestBookmarkAllMatchesInput, modifierFlags: [.control, .alternate, .shift, .command],
                         propertyList: "uiTestBookmarkKeys"),
            UIKeyCommand(title: String(localized: "Clear Bookmarks"), action: #selector(EditorViewController.clearBookmarksMenu(_:)),
                         input: uiTestClearBookmarksInput, modifierFlags: [.control, .alternate, .shift, .command],
                         propertyList: "uiTestBookmarkKeys"),
        ]
        for key in keys {
            key.attributes = .hidden
            key.wantsPriorityOverSystemBehavior = true
        }
        return keys
    }

    /// Owlink's Settings… menu, in place of the app menu's `.preferences`.
    static let settingsMenuIdentifier = UIMenu.Identifier("net.cyduck.owlink.settings")

    /// The latest build found the app menu's `.preferences` and replaced
    /// it with Owlink's Settings…. It is the current build's state, not
    /// a once-for-the-process flag: a later build without `.preferences`
    /// sets it back, and the retries start again (within the cap), so a
    /// system item that comes back afterwards is replaced too.
    @MainActor private(set) static var appSettingsReplaced = false
    /// Retries delivered so far (fired, not only scheduled) because the
    /// app menu had no Settings… item. At most one is pending at a time:
    /// a build that finds none schedules the next (and a scene becoming
    /// active does too) only when none is pending, so a burst of builds
    /// and activations doesn't spend the budget at once. When
    /// `maxAppSettingsRebuilds` have been delivered the asking stops: on
    /// a system that never adds the item, Settings… stays in the Cedric
    /// menu.
    @MainActor private(set) static var appSettingsRebuilds = 0
    /// The pending retry's serial (`nil`: none pending). A timer whose
    /// serial isn't this one (left from before a reset) does nothing.
    @MainActor private static var pendingRetry: Int?
    @MainActor private static var retrySerial = 0
    /// The cap on those retries (with `rebuildDelay`'s back-off, about a
    /// minute of trying: 0.25 + 0.5 + 1 + 2 + 4 + 7 × 8 seconds).
    static let maxAppSettingsRebuilds = 12
    /// How long before retry `attempt` (1, 2, …) fires: a quarter second,
    /// doubling, at most eight seconds. Not the next main-queue turn: the
    /// system's item may come later than that.
    static func rebuildDelay(attempt: Int) -> TimeInterval {
        min(0.25 * pow(2, Double(max(attempt, 1) - 1)), 8)
    }
    /// Schedules retry `attempt`, the one pending retry: after
    /// `rebuildDelay(attempt:)` it fires (`retryDidFire`). The tests
    /// record it instead and fire it themselves
    /// (`firePendingRetryForTesting`).
    @MainActor static var requestRebuild: @MainActor (_ attempt: Int) -> Void = { attempt in
        let serial = pendingRetry
        DispatchQueue.main.asyncAfter(deadline: .now() + rebuildDelay(attempt: attempt)) {
            MainActor.assumeIsolated { retryDidFire(serial: serial) }
        }
    }
    /// Asks UIKit to build the menus again (the tests record instead).
    @MainActor static var rebuildMenus: @MainActor () -> Void = {
        UIMenuSystem.main.setNeedsRebuild()
    }

    /// Schedules the next retry if the current build hasn't replaced
    /// `.preferences`, none is pending, and the cap isn't reached.
    @MainActor private static func rebuildForAppSettingsIfNeeded() {
        guard !appSettingsReplaced, pendingRetry == nil, appSettingsRebuilds < maxAppSettingsRebuilds else { return }
        retrySerial += 1
        pendingRetry = retrySerial
        requestRebuild(appSettingsRebuilds + 1)
    }

    /// The pending retry's time has come. If `.preferences` has been
    /// replaced since it was scheduled, it does nothing (and isn't
    /// counted); otherwise it is counted as delivered and asks for a
    /// rebuild, whose build schedules the next if still needed.
    @MainActor private static func retryDidFire(serial: Int?) {
        guard let serial, pendingRetry == serial else { return }
        pendingRetry = nil
        guard !appSettingsReplaced, appSettingsRebuilds < maxAppSettingsRebuilds else { return }
        appSettingsRebuilds += 1
        log.notice("backstop: menu rebuild retry \(appSettingsRebuilds) delivered at \(stamp()) (the app menu had no Settings… to replace)")
        rebuildMenus()
    }

    /// A scene became active: a later point in the app's life at which
    /// the system's app menu may have its Settings… item by now. Schedules
    /// a retry if the current build hasn't replaced it (one pending at
    /// most, within the same cap).
    @MainActor static func sceneDidActivate() {
        rebuildForAppSettingsIfNeeded()
    }

    @MainActor static func build(_ builder: any UIMenuBuilder) {
        apply(to: BuilderEditing(builder: builder))
    }

    /// 0.5.2 (18): ⌘, over Ask Cedric's sheet opened the system Settings
    /// app on a second launch. The recording shows the system Settings
    /// app coming up; it does not show when the app menu's `.preferences`
    /// ("Owlink Settings…", ⌘,) appeared, nor that it was the item that
    /// took ⌘, — replacing its children may already have been enough if
    /// the system's command was one of them. The likely cause, from the
    /// code: `hasAppSettings` was read once, so a menu built before the
    /// system added `.preferences` never put our ⌘, in its place. Now
    /// `.preferences` is replaced whole whenever a build finds it, and
    /// while the current build hasn't found it, one retry at a time is
    /// scheduled (with a back-off, by builds and by a scene becoming
    /// active, up to a cap of delivered retries) until a build finds and
    /// replaces it. (The responders' ⌘, — `settingsKey()` —
    /// is the other half, and stays whatever the menu does.)
    @MainActor static func apply(to builder: some Editing) {
        let hasAppSettings = builder.menu(for: .preferences) != nil
        let built = Build(hasFind: builder.menu(for: .find) != nil, hasSpelling: builder.menu(for: .spelling) != nil,
                          hasAppSettings: hasAppSettings, hasHelp: builder.menu(for: .help) != nil,
                          hasWindow: builder.menu(for: .window) != nil)
        lastBuild = built
        log.notice("menu build at \(stamp()): app menu Settings… \(hasAppSettings ? "found, replaced" : "not there")")
        let all = insertions(hasFind: built.hasFind, hasSpelling: built.hasSpelling,
                             hasAppSettings: built.hasAppSettings, hasHelp: built.hasHelp, hasWindow: built.hasWindow)
        // Owlink's own Format menu (Markdown) replaces the system's.
        builder.remove(menu: .format)
        for i in all {
            switch i.place {
            case .startOf(let id):
                // Help: the system's own command on ⌘? goes first, or the
                // builder refuses Owlink's whole group (see `clearing`).
                if id == .help, let system = builder.menu(for: id),
                   let cleared = clearing(keyCommands(in: i.menu), from: system) {
                    builder.replace(menu: id, with: cleared)
                }
                builder.insertChild(i.menu, atStartOfMenu: id)
            case .endOf(let id): builder.insertChild(i.menu, atEndOfMenu: id)
            case .after(let id): builder.insertSibling(i.menu, afterMenu: id)
            case .replacing(let id): builder.replace(menu: id, with: i.menu)
            }
        }
        // The whole menu bar as it now is, the system's menus with
        // Owlink's in them: what Help › Keyboard Shortcuts lists.
        lastRoot = builder.menu(for: .root)
        // The current build's state: replaced now, or missing now (again,
        // perhaps, after an earlier build replaced it), in which case the
        // retries go on (one pending at most, within the cap).
        appSettingsReplaced = hasAppSettings
        if menuReadyMarkerWanted() { NotificationCenter.default.post(name: menuDidBuild, object: nil) }
        if !hasAppSettings {
            rebuildForAppSettingsIfNeeded()
        }
    }

    /// The key commands in `element`, its submenus' too.
    @MainActor static func keyCommands(in element: UIMenuElement) -> [UIKeyCommand] {
        if let menu = element as? UIMenu { return menu.children.flatMap { keyCommands(in: $0) } }
        return (element as? UIKeyCommand).map { [$0] } ?? []
    }

    /// `menu` without the key commands (its submenus' too) that have the
    /// shortcut of one of `taken`, or `nil` when it has none of them.
    ///
    /// iPadOS 27.2's menu builder refuses an insertion whole (it logs
    /// "Inserted elements conflict with existing elements" and inserts
    /// nothing) when one of the inserted key commands has the shortcut of
    /// a command already in the main menu; `wantsPriorityOverSystemBehavior`
    /// doesn't exempt it. The system's Help menu there comes with a
    /// command of its own on ⌘? (`showHelp:`, which nothing in Owlink
    /// answers, so it is never shown), and Owlink Help is on ⌘? too: none
    /// of Owlink's Help group (Owlink Help, Keyboard Shortcuts, the two
    /// links) was in the menu bar's Help, which had only the system's
    /// Search field and "More Keyboard Shortcuts". The system's command is
    /// taken out first, so Owlink's group goes in. Two commands have the
    /// same shortcut when UIKit says they're equal (`UIKeyCommand.isEqual`:
    /// the input and the modifiers, whatever the action), which is what
    /// its builder compares.
    @MainActor static func clearing(_ taken: [UIKeyCommand], from menu: UIMenu) -> UIMenu? {
        var changed = false
        let kept = menu.children.compactMap { child -> UIMenuElement? in
            if let key = child as? UIKeyCommand, taken.contains(where: { $0.isEqual(key) }) {
                changed = true
                return nil
            }
            if let sub = child as? UIMenu, let cleared = clearing(taken, from: sub) {
                changed = true
                return cleared
            }
            return child
        }
        return changed ? menu.replacingChildren(kept) : nil
    }

    /// Which of the system's menus the latest build found, so Help ›
    /// Keyboard Shortcuts lists the menu bar as it is (Settings… in the
    /// app menu or in Cedric, Mark All in Edit › Find or in Edit). Before
    /// any build: as a current iPad's.
    struct Build: Equatable {
        var hasFind = true, hasSpelling = true, hasAppSettings = true, hasHelp = true, hasWindow = true
    }
    @MainActor private(set) static var lastBuild = Build()

    /// The main menu the latest build left (`.root`, after Owlink's
    /// insertions): the system's File, Edit (Undo, Cut, Copy, Paste, Find…),
    /// View, Window and Help with Owlink's commands in them, and Owlink's
    /// own menus. `nil` before any build, or when the builder has no root.
    @MainActor private(set) static var lastRoot: UIMenu?

    /// For the tests: as at launch, nothing replaced, no retry pending or
    /// delivered (a timer left from before does nothing).
    @MainActor static func resetRebuildForTesting() {
        appSettingsReplaced = false
        appSettingsRebuilds = 0
        pendingRetry = nil
        lastBuild = Build()
        lastRoot = nil
    }

    /// For the tests: the pending retry fires now (as its timer would),
    /// if one is pending. Returns whether one was.
    @MainActor @discardableResult static func firePendingRetryForTesting() -> Bool {
        guard let serial = pendingRetry else { return false }
        retryDidFire(serial: serial)
        return true
    }

    /// For the tests: a retry is scheduled and hasn't fired yet.
    @MainActor static var retryPendingForTesting: Bool { pendingRetry != nil }

    /// ⌘, for the responders that stay in the chain whatever has the keys
    /// (the editor's navigation controller, Ask Cedric's sheet): Owlink's
    /// Settings, ahead of the system's ⌘, (the system Settings app). No
    /// title, so it is not listed a second time next to the menu's.
    @MainActor static func settingsKey() -> UIKeyCommand {
        let key = UIKeyCommand(input: ",", modifierFlags: .command, action: #selector(EditorViewController.showSettings))
        key.wantsPriorityOverSystemBehavior = true
        return key
    }

    /// In the order they are applied. `hasFind` / `hasSpelling`: the
    /// system's Edit › Find and Edit › Spelling menus exist.
    /// `hasAppSettings`: the app menu has the system's Settings… item.
    /// `hasHelp`: the system's Help menu exists. `hasWindow`: its Window
    /// menu does (where Owlink's own Help goes without the system's).
    static func insertions(hasFind: Bool, hasSpelling: Bool, hasAppSettings: Bool = false, hasHelp: Bool = true,
                           hasWindow: Bool = true) -> [Insertion] {
        var out: [Insertion] = []
        /// Shortcuts iPadOS, UIKit, `UITextView` or the preview's
        /// `WKWebView` may take ahead of Owlink's (⌘W Close Window, ⌘B /
        /// ⌘I `toggleBoldface:` / `toggleItalics:`, ⌘+ / ⌘- / ⌘0 zoom, ⌘[ /
        /// ⌘] history, …): Owlink's command wins over the system's
        /// behavior. (0.5.2 (18): ⇧⌘P was found not reaching the editor.)
        func claimed(_ key: UIKeyCommand) -> UIKeyCommand {
            key.wantsPriorityOverSystemBehavior = true
            return key
        }
        let save = UIKeyCommand(title: String(localized: "Save"), action: #selector(EditorViewController.saveDocument),
                                input: "s", modifierFlags: .command)
        let close = UIKeyCommand(title: String(localized: "Close"), action: #selector(EditorViewController.closeDocument),
                                 input: "w", modifierFlags: .command)
        let window = UIKeyCommand(title: String(localized: "New Window"), action: #selector(EditorViewController.newWindow),
                                  input: "n", modifierFlags: [.command, .alternate])
        for k in [save, close, window] { k.wantsPriorityOverSystemBehavior = true }
        let print = UICommand(title: String(localized: "Print…"), action: #selector(EditorViewController.printDocument))
        let exportHTML = UICommand(title: String(localized: "Export as HTML…"), action: #selector(EditorViewController.exportHTMLDocument))
        let exportPDF = UICommand(title: String(localized: "Export as PDF…"), action: #selector(EditorViewController.exportPDFDocument))
        out.append(Insertion(menu: UIMenu(options: .displayInline, children: [save, print, exportHTML, exportPDF, close, window]), place: .endOf(.file)))

        let goTo = UIKeyCommand(title: String(localized: "Go to Line…"), action: #selector(EditorViewController.goToLine),
                                input: "l", modifierFlags: .command)
        goTo.wantsPriorityOverSystemBehavior = true
        out.append(Insertion(menu: UIMenu(options: .displayInline, children: [goTo]), place: .endOf(.edit)))
        // Mark All / Clear Marks, with the Mac's shortcuts, in Edit › Find.
        let marks = UIMenu(options: .displayInline, children: [
            UIKeyCommand(title: String(localized: "Mark All"), action: #selector(EditorViewController.markAll),
                         input: "m", modifierFlags: [.control, .command]),
            UIKeyCommand(title: String(localized: "Clear Marks"), action: #selector(EditorViewController.clearMarks),
                         input: "m", modifierFlags: [.control, .command, .shift]),
        ])
        if hasFind {
            out.append(Insertion(menu: marks, place: .endOf(.find)))
        } else {
            out.append(Insertion(menu: marks, place: .endOf(.edit)))
        }
        let copyHTML = UICommand(title: String(localized: "Copy as HTML"), action: #selector(EditorViewController.copyAsHTML))
        let copyRich = UICommand(title: String(localized: "Copy as Rich Text"), action: #selector(EditorViewController.copyAsRichText))
        // The Mac's transforms (⌃⌘ + a letter), then Explain & tidy.
        let tools = UIMenu(title: String(localized: "Text Tools"), children: EditorViewController.textTransformKeyCommands() + [
            UIMenu(options: .displayInline, children: [
                UICommand(title: String(localized: "Explain Regex"), action: #selector(EditorViewController.explainRegex)),
                UICommand(title: String(localized: "Decode Selection"), action: #selector(EditorViewController.decodeSelection)),
                UICommand(title: String(localized: "Find TODOs"), action: #selector(EditorViewController.findTodos)),
            ]),
        ])
        out.append(Insertion(menu: tools, place: .endOf(.edit)))
        out.append(Insertion(menu: UIMenu(options: .displayInline, children: [copyHTML, copyRich]), place: .endOf(.edit)))
        // Edit › Spelling and Grammar: Fix Typos… (⌥⌘;) and the Mac's two settings (checkmarks via validate).
        let proofing = [
            UIKeyCommand(title: String(localized: "Fix Typos…"), action: #selector(EditorViewController.fixTypos),
                         input: ";", modifierFlags: [.command, .alternate]),
            UICommand(title: String(localized: "Check Spelling While Typing"), action: #selector(EditorViewController.toggleCheckSpelling)),
            UICommand(title: String(localized: "Check Grammar in Prose"), action: #selector(EditorViewController.toggleCheckGrammar)),
        ]
        if hasSpelling {
            out.append(Insertion(menu: UIMenu(options: .displayInline, children: proofing), place: .endOf(.spelling)))
        } else {
            out.append(Insertion(menu: UIMenu(title: String(localized: "Spelling and Grammar"), children: proofing), place: .endOf(.edit)))
        }

        let preview = UIKeyCommand(title: String(localized: "Preview"), action: #selector(EditorViewController.togglePreview),
                                   input: "p", modifierFlags: [.command, .shift])
        let focus = UIKeyCommand(title: String(localized: "Focus Preview"), action: #selector(EditorViewController.toggleFocusPreview),
                                 input: "p", modifierFlags: [.command, .alternate])
        let refresh = UIKeyCommand(title: String(localized: "Refresh Preview"), action: #selector(EditorViewController.refreshPreviewMenu),
                                   input: "r", modifierFlags: [.command, .alternate])
        let bigger = UIKeyCommand(title: String(localized: "Bigger"), action: #selector(EditorViewController.biggerFont),
                                  input: "+", modifierFlags: .command)
        let bigger2 = UIKeyCommand(title: String(localized: "Bigger"), action: #selector(EditorViewController.biggerFont),
                                   input: "=", modifierFlags: .command, propertyList: "=")
        bigger2.attributes = .hidden
        let smaller = UIKeyCommand(title: String(localized: "Smaller"), action: #selector(EditorViewController.smallerFont),
                                   input: "-", modifierFlags: .command)
        let actual = UIKeyCommand(title: String(localized: "Actual Size"), action: #selector(EditorViewController.actualSizeFont),
                                  input: "0", modifierFlags: .command)
        for k in [preview, focus, refresh, bigger, bigger2, smaller, actual] { k.wantsPriorityOverSystemBehavior = true }
        let wrap = UIKeyCommand(title: String(localized: "Wrap Lines"), action: #selector(EditorViewController.toggleWrap),
                                input: "w", modifierFlags: [.command, .alternate])
        let detach = UICommand(title: String(localized: "Open Preview in New Window"),
                               action: #selector(EditorViewController.openPreviewInNewWindow))
        let javaScript = UICommand(title: String(localized: "Allow JavaScript in Preview"),
                                   action: #selector(EditorViewController.togglePreviewJavaScript))
        javaScript.accessibilityIdentifier = "editor.menu.allowJavaScript"
        let network = UICommand(title: String(localized: "Allow Network in Preview"),
                                action: #selector(EditorViewController.togglePreviewNetwork))
        network.accessibilityIdentifier = "editor.menu.allowNetwork"
        let contextBar = UICommand(title: AppSettings.showContextBar ? String(localized: "Hide Context Bar") : String(localized: "Show Context Bar"),
                                   action: #selector(EditorViewController.toggleContextBarMenu))
        let invisibles = UICommand(title: AppSettings.showInvisibles ? String(localized: "Hide Invisibles") : String(localized: "Show Invisibles"),
                                   action: #selector(EditorViewController.toggleInvisibles))
        let statistics = UICommand(title: String(localized: "Show Statistics"), action: #selector(EditorViewController.showStatistics))
        out.append(Insertion(menu: UIMenu(options: .displayInline, children: [preview, focus, detach, refresh, javaScript, network, bigger, bigger2, smaller, actual, wrap, invisibles, contextBar, statistics]), place: .startOf(.view)))
        let writing = UIMenu(title: String(localized: "Writing Mode"), children: [
            UICommand(title: String(localized: "Typewriter Scrolling"), action: #selector(EditorViewController.toggleTypewriter)),
            UICommand(title: String(localized: "Focus"), action: #selector(EditorViewController.toggleWritingFocus)),
            UIMenu(options: .displayInline, children: [
                UICommand(title: String(localized: "Focus on Paragraph"), action: #selector(EditorViewController.focusParagraph)),
                UICommand(title: String(localized: "Focus on Sentence"), action: #selector(EditorViewController.focusSentence)),
            ]),
        ])
        out.append(Insertion(menu: writing, place: .endOf(.view)))

        func key(_ title: String, _ action: Selector, _ input: String, _ modifiers: UIKeyModifierFlags = .command) -> UIKeyCommand {
            UIKeyCommand(title: title, action: action, input: input, modifierFlags: modifiers)
        }
        func command(_ title: String, _ action: Selector) -> UICommand { UICommand(title: title, action: action) }
        let line = UIMenu(title: String(localized: "Line"), children: [
            key(String(localized: "Duplicate Line"), #selector(EditorViewController.duplicateLine(_:)), "d", [.command, .shift]),
            key(String(localized: "Move Line Up"), #selector(EditorViewController.moveLineUp(_:)), UIKeyCommand.inputUpArrow, [.control, .command]),
            key(String(localized: "Move Line Down"), #selector(EditorViewController.moveLineDown(_:)), UIKeyCommand.inputDownArrow, [.control, .command]),
            key(String(localized: "Delete Line"), #selector(EditorViewController.deleteLine(_:)), "k", [.command, .shift]),
            claimed(key(String(localized: "Comment Selection"), #selector(EditorViewController.commentSelection(_:)), "/")),
            claimed(key(String(localized: "Indent"), #selector(EditorViewController.indentLines(_:)), "]")),
            claimed(key(String(localized: "Outdent"), #selector(EditorViewController.outdentLines(_:)), "[")),
            command(String(localized: "Keep Lines Matching…"), #selector(EditorViewController.keepLinesMatching(_:))),
            command(String(localized: "Delete Lines Matching…"), #selector(EditorViewController.deleteLinesMatching(_:))),
        ])
        let indentation = UIMenu(title: String(localized: "Indentation"), children: [
            UIMenu(options: .displayInline, children: [
                command(String(localized: "Indent Using Spaces"), #selector(EditorViewController.indentUsingSpaces(_:))),
                command(String(localized: "Indent Using Tabs"), #selector(EditorViewController.indentUsingTabs(_:))),
            ]),
            UIMenu(options: .displayInline, children: Indentation.widths.map { width in
                UICommand(title: String(localized: "Tab Width: \(width)"), action: #selector(EditorViewController.tabWidthMenu(_:)),
                          propertyList: width)
            }),
            command(String(localized: "Convert Indentation to Spaces"), #selector(EditorViewController.convertIndentationToSpaces(_:))),
            command(String(localized: "Convert Indentation to Tabs"), #selector(EditorViewController.convertIndentationToTabs(_:))),
        ])
        let f2 = functionKeyF2
        let bookmarks = UIMenu(title: String(localized: "Bookmarks"), children: [
            key(String(localized: "Bookmark Line"), #selector(EditorViewController.toggleBookmarkMenu(_:)), f2, .command),
            key(String(localized: "Next Bookmark"), #selector(EditorViewController.nextBookmarkMenu(_:)), f2, []),
            key(String(localized: "Previous Bookmark"), #selector(EditorViewController.previousBookmarkMenu(_:)), f2, .shift),
            key(String(localized: "Bookmark All Matches"), #selector(EditorViewController.bookmarkAllMatchesMenu(_:)), f2, [.command, .alternate]),
            key(String(localized: "Clear Bookmarks"), #selector(EditorViewController.clearBookmarksMenu(_:)), f2, [.command, .shift]),
            UIMenu(options: .displayInline, children: [
                command(String(localized: "Copy Bookmarked Lines"), #selector(EditorViewController.copyBookmarkedLinesMenu(_:))),
                command(String(localized: "Delete Bookmarked Lines"), #selector(EditorViewController.deleteBookmarkedLinesMenu(_:))),
            ]),
        ])
        // The Mac's shortcuts: ⌥⌘← / ⌥⌘→, with ⇧ for all.
        let left = UIKeyCommand.inputLeftArrow, right = UIKeyCommand.inputRightArrow
        let folding = UIMenu(title: String(localized: "Folding"), children: [
            key(String(localized: "Fold"), #selector(EditorViewController.foldMenu(_:)), left, [.command, .alternate]),
            key(String(localized: "Unfold"), #selector(EditorViewController.unfoldMenu(_:)), right, [.command, .alternate]),
            key(String(localized: "Fold All"), #selector(EditorViewController.foldAllMenu(_:)), left, [.command, .alternate, .shift]),
            key(String(localized: "Unfold All"), #selector(EditorViewController.unfoldAllMenu(_:)), right, [.command, .alternate, .shift]),
            UIMenu(options: .displayInline, children: (1...3).map { (level: Int) in
                UICommand(title: String(localized: "Fold to Level \(level)"), action: #selector(EditorViewController.foldToLevelMenu(_:)),
                          propertyList: level)
            }),
        ])
        out.append(Insertion(menu: UIMenu(title: String(localized: "Text"), children: [line, indentation, bookmarks, folding]), place: .after(.edit)))
        let markdown = UIMenu(title: String(localized: "Markdown"), children: [
            claimed(key(String(localized: "Bold"), #selector(EditorViewController.markdownBoldMenu(_:)), "b")),
            claimed(key(String(localized: "Italic"), #selector(EditorViewController.markdownItalicMenu(_:)), "i")),
            key(String(localized: "Strikethrough"), #selector(EditorViewController.markdownStrikethroughMenu(_:)), "x", [.command, .shift]),
            key(String(localized: "Inline Code"), #selector(EditorViewController.markdownCodeMenu(_:)), "`", .control),
            claimed(key(String(localized: "Link"), #selector(EditorViewController.markdownLinkMenu(_:)), "k")),
            command(String(localized: "Image Link"), #selector(EditorViewController.markdownImageMenu(_:))),
            command(String(localized: "Insert Image…"), #selector(EditorViewController.markdownInsertImageFileMenu(_:))),
            command(String(localized: "Body"), #selector(EditorViewController.markdownBodyMenu(_:))),
            key(String(localized: "Heading 1"), #selector(EditorViewController.markdownHeading1Menu(_:)), "1"),
            key(String(localized: "Heading 2"), #selector(EditorViewController.markdownHeading2Menu(_:)), "2"),
            key(String(localized: "Heading 3"), #selector(EditorViewController.markdownHeading3Menu(_:)), "3"),
            command(String(localized: "Bulleted List"), #selector(EditorViewController.markdownBulletListMenu(_:))),
            command(String(localized: "Numbered List"), #selector(EditorViewController.markdownNumberedListMenu(_:))),
            key(String(localized: "Checkbox"), #selector(EditorViewController.toggleCheckboxMenu(_:)), "\r"),
            command(String(localized: "Quote"), #selector(EditorViewController.markdownQuoteMenu(_:))),
            command(String(localized: "Code Block"), #selector(EditorViewController.markdownCodeBlockMenu(_:))),
            command(String(localized: "Insert Table"), #selector(EditorViewController.markdownTableMenu(_:))),
            command(String(localized: "Format Table"), #selector(EditorViewController.formatTableMenu(_:))),
        ])
        out.append(Insertion(menu: UIMenu(title: String(localized: "Format"), children: [markdown]), place: .after(.view)))

        let ask = UIKeyCommand(title: String(localized: "Ask Cedric…"), action: #selector(EditorViewController.askCedric),
                               input: "k", modifierFlags: [.command, .shift])
        let check = UIKeyCommand(title: String(localized: "Check with Cedric"), action: #selector(EditorViewController.checkWithCedric),
                                 input: "h", modifierFlags: [.command, .alternate])
        let checkScript = UICommand(title: String(localized: "Check Script for Risks…"),
                                    action: #selector(EditorViewController.checkScriptForRisks))
        let explain = UIKeyCommand(title: String(localized: "Explain Selection"), action: #selector(EditorViewController.explainSelection),
                                   input: "e", modifierFlags: [.command, .alternate])
        let rewrite = UIKeyCommand(title: String(localized: "Rewrite Selection"), action: #selector(EditorViewController.rewriteSelection),
                                   input: "e", modifierFlags: [.command, .alternate, .shift])
        let settings = UIKeyCommand(title: String(localized: "Settings…"), action: #selector(EditorViewController.showSettings),
                                    input: ",", modifierFlags: .command)
        // ⌘, Settings…: iPadOS's app menu has its own "Owlink Settings…"
        // on ⌘, (orderFrontPreferencesPanel:), which opens Owlink's page in
        // the system Settings app. It took ⌘, over ours, so ⌘, left Owlink. Ours takes its place there (the whole
        // `.preferences` menu, see `apply`), ahead of the system's
        // behavior; without that item (older systems, or a menu built
        // before the system added it: `apply` builds again) it stays in
        // the Cedric menu. Settings… is in the menu bar once either way.
        settings.wantsPriorityOverSystemBehavior = true
        if hasAppSettings {
            out.append(Insertion(menu: UIMenu(title: "Cedric", children: [ask, explain, rewrite, check, checkScript]), place: .after(.view)))
            out.append(Insertion(menu: UIMenu(title: "", identifier: settingsMenuIdentifier, options: .displayInline, children: [settings]),
                                 place: .replacing(.preferences)))
        } else {
            out.append(Insertion(menu: UIMenu(title: "Cedric", children: [ask, explain, rewrite, check, checkScript, settings]), place: .after(.view)))
        }

        // Help, as the Mac's: Owlink Help (⌘?), Keyboard Shortcuts | Owlink
        // on GitHub, Report an Issue…. AppDelegate opens the links (last in
        // every chain: they work with no document open too); Keyboard
        // Shortcuts is answered in the window the command came from (see
        // HelpCommands). Each link command names its page by
        // `propertyList` (HelpMenu.Link), the shared core's URLs. In the
        // system's Help menu (in place of the system's own command on ⌘?,
        // where it has one: see `clearing`); on a system without one, a
        // Help menu of Owlink's own after Window, or last in the menu bar
        // when there is no Window menu to put it after either.
        func link(_ l: HelpMenu.Link) -> UICommand {
            UICommand(title: l.title, action: #selector(HelpCommands.openHelpLink(_:)), propertyList: l.rawValue)
        }
        let manual = claimed(UIKeyCommand(title: HelpMenu.Link.help.title, action: #selector(HelpCommands.openHelpLink(_:)),
                                          input: "?", modifierFlags: .command, propertyList: HelpMenu.Link.help.rawValue))
        let shortcuts = UICommand(title: HelpMenu.shortcutsTitle, action: #selector(HelpCommands.showKeyboardShortcuts(_:)))
        let help: [UIMenuElement] = [
            UIMenu(options: .displayInline, children: [manual, shortcuts]),
            UIMenu(options: .displayInline, children: [link(.repository), link(.newIssue)]),
        ]
        if hasHelp {
            out.append(Insertion(menu: UIMenu(options: .displayInline, children: help), place: .startOf(.help)))
        } else {
            out.append(Insertion(menu: UIMenu(title: String(localized: "Help"), children: help),
                                 place: hasWindow ? .after(.window) : .endOf(.root)))
        }
        return out
    }
}
