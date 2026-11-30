import XCTest
import UIKit
import CedricCore

/// Settings › "Style tips in code" (parity row #96), through the state the
/// row binds to: the value under `AppSettings.Key.owlStyleTips` in the
/// standard defaults (what the row's @AppStorage reads and writes) and
/// `AppSettings.changed` (what its .onChange posts). The tap on the switch
/// itself belongs to the UI tests.
@MainActor
final class StyleTipsTests: XCTestCase {
    private let key = AppSettings.Key.owlStyleTips
    private let bareExceptID = "rules.py.bare-except"
    /// A correctness rule (always on, whatever the style setting): its hint
    /// shows that the rules have run over the document.
    private let alwaysOnID = "rules.py.none-compare"
    /// A bare `except:` (style tier), then `== None` (correctness tier).
    private let python = "try:\n    pass\nexcept:\n    pass\nx = None\nif x == None:\n    pass\n"

    private var windows: [UIWindow] = []
    private var oldStyleTips: Any?
    private var oldHints: Any?

    override func setUp() async throws {
        oldStyleTips = UserDefaults.standard.object(forKey: AppSettings.Key.owlStyleTips)
        oldHints = UserDefaults.standard.object(forKey: AppSettings.Key.owlHints)
        UserDefaults.standard.removeObject(forKey: AppSettings.Key.owlStyleTips)
        UserDefaults.standard.removeObject(forKey: AppSettings.Key.owlHints)
    }

    override func tearDown() async throws {
        for window in windows { window.isHidden = true; window.rootViewController = nil }
        windows = []
        restore(oldStyleTips, AppSettings.Key.owlStyleTips)
        restore(oldHints, AppSettings.Key.owlHints)
    }

    private func restore(_ value: Any?, _ key: String) {
        if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
    }

    private func editor(_ text: String, fileName: String = "script.py") -> EditorViewController {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true).appendingPathComponent(fileName)
        let doc = TextDocument(fileURL: url)
        doc.text = text
        doc.language = .forFile(named: fileName, content: text)
        let editor = EditorViewController(document: doc, readModeOnOpen: false)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.rootViewController = UINavigationController(rootViewController: editor)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        windows.append(window)
        return editor
    }

    /// Runs the main run loop until `condition` holds, for at most `timeout`.
    @discardableResult
    private func wait(_ timeout: TimeInterval = 5, until condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() >= deadline { return false }
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        return true
    }

    private func ruleIDs(_ editor: EditorViewController) -> [String] {
        editor.owl.hints.filter { $0.hint.source == "rules" }.map(\.hint.id)
    }

    /// What the Settings row does when its switch flips: @AppStorage writes
    /// the value under the key, .onChange posts `AppSettings.changed`.
    private func flipRow(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: key)
        AppSettings.post()
    }

    // MARK: The setting

    func testOffByDefaultAndReadsTheRowsDefaultsKey() {
        XCTAssertEqual(key, "ios.owlStyleTips")
        XCTAssertNil(UserDefaults.standard.object(forKey: key))
        XCTAssertFalse(AppSettings.owlStyleTips, "Style tips in code is off until turned on")
        UserDefaults.standard.set(true, forKey: key)
        XCTAssertTrue(AppSettings.owlStyleTips)
        UserDefaults.standard.set(false, forKey: key)
        XCTAssertFalse(AppSettings.owlStyleTips)
        UserDefaults.standard.set(true, forKey: key)
        XCTAssertTrue(AppSettings.owlStyleTips)
        UserDefaults.standard.removeObject(forKey: key)
        XCTAssertFalse(AppSettings.owlStyleTips)
    }

    /// The setter writes the same key and tells open editors.
    func testSetterWritesTheKeyAndPostsChanged() {
        var posts = 0
        let token = NotificationCenter.default.addObserver(forName: AppSettings.changed, object: nil, queue: nil) { _ in posts += 1 }
        defer { NotificationCenter.default.removeObserver(token) }
        AppSettings.owlStyleTips = true
        XCTAssertEqual(UserDefaults.standard.object(forKey: key) as? Bool, true)
        XCTAssertEqual(posts, 1)
        AppSettings.owlStyleTips = false
        XCTAssertEqual(UserDefaults.standard.object(forKey: key) as? Bool, false)
        XCTAssertEqual(posts, 2)
    }

    /// `-OwlinkResetSettings` must bring it back to its default (off).
    func testLaunchResetClearsStyleTips() {
        XCTAssertTrue(AppSettings.launchResetKeys.contains(AppSettings.Key.owlStyleTips))
    }

    // MARK: The editor

    func testOwlSnapshotFactsFollowTheDefaultsValue() {
        let editor = editor(python)
        XCTAssertFalse(editor.owlSnapshot().facts.styleTips, "off by default")
        UserDefaults.standard.set(true, forKey: key)
        XCTAssertTrue(editor.owlSnapshot().facts.styleTips)
        UserDefaults.standard.set(false, forKey: key)
        XCTAssertFalse(editor.owlSnapshot().facts.styleTips)
        UserDefaults.standard.set(true, forKey: key)
        XCTAssertTrue(editor.owlSnapshot().facts.styleTips)
        UserDefaults.standard.removeObject(forKey: key)
        XCTAssertFalse(editor.owlSnapshot().facts.styleTips)
    }

    /// Flipping the row shows and removes the style hint in an open editor,
    /// with no edit in between.
    func testFlippingTheRowShowsAndRemovesTheStyleHintWithoutAnEdit() {
        AppSettings.owlHints = true
        let editor = editor(python)
        XCTAssertEqual(editor.document.language.language, .python)
        let text = editor.textView.text
        let generation = editor.owlSnapshot().generation

        // Off: the rules have run (the always-on hint is there) and the
        // style hint is not among them.
        XCTAssertTrue(wait { self.ruleIDs(editor).contains(self.alwaysOnID) },
                      "the owl's first pass never showed \(alwaysOnID); hints: \(ruleIDs(editor))")
        XCTAssertFalse(ruleIDs(editor).contains(bareExceptID), "style tips are off: \(ruleIDs(editor))")

        // On.
        flipRow(true)
        XCTAssertTrue(wait { self.ruleIDs(editor).contains(self.bareExceptID) },
                      "turning the setting on did not bring \(bareExceptID); hints: \(ruleIDs(editor))")
        XCTAssertTrue(ruleIDs(editor).contains(alwaysOnID))

        // Off again: the style hint goes, the always-on one stays.
        flipRow(false)
        XCTAssertTrue(wait { !self.ruleIDs(editor).contains(self.bareExceptID) },
                      "turning the setting off left \(bareExceptID); hints: \(ruleIDs(editor))")
        XCTAssertTrue(ruleIDs(editor).contains(alwaysOnID), "the rules ran, not just cleared: \(ruleIDs(editor))")

        // And on once more, so "off" above was not a one-way trip.
        flipRow(true)
        XCTAssertTrue(wait { self.ruleIDs(editor).contains(self.bareExceptID) },
                      "turning the setting back on did not bring \(bareExceptID); hints: \(ruleIDs(editor))")

        XCTAssertEqual(editor.textView.text, text, "no edit was made")
        XCTAssertEqual(editor.owlSnapshot().generation, generation, "no edit was made")
    }

    // MARK: The Settings screen's row

    /// Puts the real Settings screen in a window of its own.
    private func showSettings() {
        let settings = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        settings.rootViewController = UIHostingSettings.make()
        settings.isHidden = false
        settings.layoutIfNeeded()
        windows.append(settings)
    }

    /// The row itself, in the mounted Settings screen. This test only writes
    /// the value under the row's key, as the switch does through
    /// @AppStorage, which posts nothing by itself. It never posts
    /// `AppSettings.changed` and never uses the `AppSettings` setter: the
    /// notification the open editor needs has to come from the row's
    /// .onChange. So a row bound to another key, or one without its
    /// .onChange, fails here.
    func testMountedSettingsRowPostsChangedAndRechecksTheOpenEditor() {
        UserDefaults.standard.set(true, forKey: AppSettings.Key.owlHints)
        let editor = editor(python)
        XCTAssertEqual(editor.document.language.language, .python)
        showSettings()

        // Off: the rules have run, and the style hint is not among them.
        XCTAssertTrue(wait { self.ruleIDs(editor).contains(self.alwaysOnID) },
                      "the owl's first pass never showed \(alwaysOnID); hints: \(ruleIDs(editor))")
        wait(1.5) { false }   // let the Settings screen finish appearing
        XCTAssertFalse(ruleIDs(editor).contains(bareExceptID), "style tips are off: \(ruleIDs(editor))")

        // Nothing posts `AppSettings.changed` while the key is left alone,
        // so a post after the write below is the row's.
        let quiet = expectation(forNotification: AppSettings.changed, object: nil)
        quiet.isInverted = true
        wait(for: [quiet], timeout: 0.5)

        // On: written under the key only. The view posts; the editor rechecks.
        let postedOn = expectation(forNotification: AppSettings.changed, object: nil)
        UserDefaults.standard.set(true, forKey: key)
        wait(for: [postedOn], timeout: 5)
        XCTAssertTrue(wait { self.ruleIDs(editor).contains(self.bareExceptID) },
                      "the row turned on did not bring \(bareExceptID); hints: \(ruleIDs(editor))")
        XCTAssertTrue(ruleIDs(editor).contains(alwaysOnID))

        // Off: the same way. The style hint goes, the always-on one stays.
        let postedOff = expectation(forNotification: AppSettings.changed, object: nil)
        UserDefaults.standard.set(false, forKey: key)
        wait(for: [postedOff], timeout: 5)
        XCTAssertTrue(wait { !self.ruleIDs(editor).contains(self.bareExceptID) },
                      "the row turned off left \(bareExceptID); hints: \(ruleIDs(editor))")
        XCTAssertTrue(ruleIDs(editor).contains(alwaysOnID), "the rules ran, not just cleared: \(ruleIDs(editor))")
    }
}
