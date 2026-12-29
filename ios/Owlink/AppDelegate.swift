import UIKit
import CedricCore
import CedricAI

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        BuiltInSetup.install()
        BuiltInPreload.ifWanted()
        // No document is open yet: opened-version copies left by a crash go.
        SaveSafetyStores.revert.clearAll()
        // Safety copies (conflict versions and the like) are kept 7 days.
        let copies = SaveSafetyStores.copies
        let shared = ShareCopy.leftovers()
        DispatchQueue.global(qos: .utility).async {
            copies.prune()
            for folder in shared { try? FileManager.default.removeItem(at: folder) }
        }
        if TestLaunch.enabled, ProcessInfo.processInfo.arguments.contains("-OwlinkResetSettings") {
            for k in AppSettings.launchResetKeys {
                UserDefaults.standard.removeObject(forKey: k)
            }
        }
        // ⌘, Settings…: a scene becoming active is a later point at which
        // the app menu may have its own Settings… item to be replaced
        // (0.5.2 (18); see MenuBar.apply).
        NotificationCenter.default.addObserver(forName: UIScene.didActivateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { MenuBar.sceneDidActivate() }
        }
        return true
    }

    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let c = UISceneConfiguration(name: "Default", sessionRole: session.role)
        // "Open Preview in New Window" (or a preview dragged out, or one
        // restored after a relaunch): a preview-only window.
        let route = DetachedPreviews.route(activities: options.userActivities, session: session.userInfo)
        if case .preview = route {
            c.delegateClass = PreviewSceneDelegate.self
        } else {
            c.delegateClass = SceneDelegate.self
        }
        return c
    }

    func application(_ application: UIApplication, didDiscardSceneSessions sessions: Set<UISceneSession>) {
        WindowDocuments.discarded(sessions)
    }

    // MARK: Menus (iPad menu bar, ⌘-hold overlay, hardware keyboards)

    override func buildMenu(with builder: any UIMenuBuilder) {
        super.buildMenu(with: builder)
        guard builder.system == .main else { return }
        MenuBar.build(builder)
        // UI tests only (TestLaunch, -OwlinkUITestShortcutsKey): a hidden
        // key for Help › Keyboard Shortcuts, sent up the same responder
        // chain as the menu bar's command (HelpMenu.uiTestShortcutsKey).
        // The same for Bookmark All Matches and Clear Bookmarks, whose F2
        // chords did nothing when XCUITest sent them (MenuBar.uiTestBookmarkKeys).
        let testKeys = [HelpMenu.uiTestShortcutsKey()].compactMap { $0 } + MenuBar.uiTestBookmarkKeys()
        if !testKeys.isEmpty {
            let group = UIMenu(options: .displayInline, children: testKeys)
            if builder.menu(for: .file) != nil {
                builder.insertChild(group, atEndOfMenu: .file)
            } else {
                builder.insertChild(group, atEndOfMenu: .root)
            }
        }
    }
}

/// Help's menu-bar commands (HelpMenu). The links open from here, at the
/// end of every responder chain, so they work in any window, with or
/// without a document, and over a sheet.
extension AppDelegate: HelpCommands {
    @objc func openHelpLink(_ sender: Any?) {
        guard let link = HelpMenu.link(from: sender) else { return }
        HelpMenu.openURL(link.url)
    }

    /// The last resort. The window the command came from answers it
    /// first (its editor, browser or preview, or its scene delegate: see
    /// HelpCommands), so this is reached only from a window with none of
    /// those, and presents only where there is no doubt which window that
    /// is (`HelpMenu.lastResort`).
    @objc func showKeyboardShortcuts(_ sender: Any?) {
        HelpMenu.presentShortcutsAsLastResort()
    }
}

/// The built-in model engine: llama.cpp is compiled into the app for iOS
/// device builds only (no simulator slice in the pinned XCFramework).
enum BuiltInSetup {
    static func install() {
        _ = DeviceMemoryBudget.coldLaunch   // sampled now, before any model is resident
        #if CEDRIC_BUILTIN
        BuiltInPlatform.runtime = MemoryGatedRuntime(LlamaRuntime())
        #endif
    }
}
