import XCTest
import UIKit
import CedricCore
import CedricAI

/// Fix it, Show Me, an edit's Apply and a cited line all act on the text as it is now, as on the Mac: never on text
/// that only looks the same, and never under a word an input method is still composing.
@MainActor
final class HintStillAppliesTests: XCTestCase {
    private var windows: [UIWindow] = []
    private var oldHints: Any?

    override func setUp() async throws {
        oldHints = UserDefaults.standard.object(forKey: AppSettings.Key.owlHints)
        UserDefaults.standard.removeObject(forKey: AppSettings.Key.owlHints)
    }

    override func tearDown() async throws {
        for window in windows { window.isHidden = true; window.rootViewController = nil }
        windows = []
        if let oldHints { UserDefaults.standard.set(oldHints, forKey: AppSettings.Key.owlHints) } else {
            UserDefaults.standard.removeObject(forKey: AppSettings.Key.owlHints)
        }
    }

    private func editor(_ text: String, fileName: String) -> EditorViewController {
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
        editor.textView.becomeFirstResponder()
        windows.append(window)
        return editor
    }

    private func spin(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    private func wait(_ timeout: TimeInterval = 8, until condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() >= deadline { return false }
            spin(0.05)
        }
        return true
    }

    private func snapshot(_ text: String, _ name: String, _ language: Language) -> EditorOwl.Snapshot {
        let ns = text as NSString
        return EditorOwl.Snapshot(text: ns, visible: NSRange(location: 0, length: ns.length), selection: NSRange(location: 0, length: 0),
                                  fileName: name, language: language, generation: 1, facts: OwlDocumentFacts(isWholeDocument: true))
    }

    /// The offline rules' hint `id` for `text`, as the editor gets it.
    private func hint(_ id: String, _ text: String, _ name: String, _ language: Language) throws -> EditorOwl {
        let owl = EditorOwl()
        let snap = snapshot(text, name, language)
        owl.schedule { snap }
        XCTAssertTrue(wait { owl.hints.contains { $0.hint.id == id } }, "no \(id): \(owl.hints.map(\.hint.id))")
        for _ in owl.hints where owl.visible?.hint.id != id { owl.showNext() }
        XCTAssertEqual(owl.visible?.hint.id, id)
        return owl
    }

    /// FIX (astra-713).
    func testAddingAFirstLineIsNotDoneAfterOneWasTyped() throws {
        let text = "echo hello\nls -l\n"
        let owl = try hint("rules.sh.shebang", text, "run.sh", .shell)
        XCTAssertNotNil(owl.fix(in: text as NSString))
        XCTAssertNil(owl.fix(in: ("#!/bin/zsh\n" + text) as NSString))
        // From Recent hints too.
        owl.markShown(try XCTUnwrap(owl.visible))
        XCTAssertTrue(owl.showAgain(owl.recent[0], text: ("#!/bin/zsh\n" + text) as NSString, generation: 2))
    }

    /// FIX (astra-762): with text added after it, Fix it formatted only the start of the file.
    func testFormattingJSONNeedsTheWholeFile() throws {
        let json = "{\"a\":1,\"b\":[1,2,3],\"c\":{\"d\":\"e\",\"f\":\"g\"},\"h\":\"some longer text here\",\"i\":[4,5,6,7,8,9]}"
        let owl = try hint(RulesHintProvider.jsonID, json, "data.json", .json)
        XCTAssertNotNil(owl.fix(in: json as NSString))
        XCTAssertNil(owl.fix(in: (json + "\n{\"more\":1}") as NSString))
    }

    /// FIX (astra-804): Show Me selected whatever had moved to the old place.
    func testShowMeDoesNotSelectOtherText() {
        let editor = editor("At the end of the day it works.\n", fileName: "note.md")
        spin(1)
        let entry = OwlCoordinator.Shown(hint: OwlHint(id: "rules.style.cliche:at the end of the day", kind: .tip, title: "Cliché",
                                                       range: NSRange(location: 0, length: 21), source: "ai"),
                                         documentID: UUID(), date: Date(), documentRange: NSRange(location: 0, length: 21),
                                         expected: "At the end of the day")
        editor.owl.showAgain(entry, text: editor.textView.textStorage.string as NSString, generation: editor.generation)
        editor.applyFix()
        XCTAssertEqual(editor.textView.selectedRange, NSRange(location: 0, length: 21), "still there: selected")
        editor.owl.showAgain(entry, text: editor.textView.textStorage.string as NSString, generation: editor.generation)
        editor.applyTextEdit(TextEdit(range: NSRange(location: 0, length: 0), replacement: "New words first.\n",
                                      selection: NSRange(location: 3, length: 0)), actionName: "Edit")
        editor.applyFix()
        XCTAssertEqual(editor.textView.selectedRange, NSRange(location: 3, length: 0), "the caret stays")
    }

    /// Undo named the whole hint: "Undo “the the”? A word typed twice. Fix it?".
    func testAFixHasAShortUndoName() {
        let editor = editor("Fix the the bug.\n", fileName: "note.md")
        spin(1)
        let entry = OwlCoordinator.Shown(hint: OwlHint(id: RulesHintProvider.duplicateWordID, kind: .tip, title: "“the the”? A word typed twice. Fix it?",
                                                       range: NSRange(location: 4, length: 7), replacement: "the", source: "rules"),
                                         documentID: UUID(), date: Date(), documentRange: NSRange(location: 4, length: 7),
                                         expected: "the the")
        editor.owl.showAgain(entry, text: editor.textView.textStorage.string as NSString, generation: editor.generation)
        editor.applyFix()
        XCTAssertEqual(editor.textView.text, "Fix the bug.\n")
        XCTAssertEqual(editor.textView.undoManager?.undoActionName, "Cedric’s Fix")
    }

    /// FIX (astra-728).
    func testTheOwlWaitsWhileAWordIsBeingComposed() {
        let owl = EditorOwl()
        var composing = true
        var looked = 0
        owl.isComposing = { composing }
        owl.schedule { looked += 1; return self.snapshot("echo hello\nls -l\n", "run.sh", .shell) }
        spin(2)
        XCTAssertEqual(looked, 0)
        composing = false
        XCTAssertTrue(wait { !owl.hints.isEmpty }, "checked once the word is done")
    }

    private struct OneHint: OwlHintProvider {
        var name: String { "local:test" }
        func hints(for context: OwlContext) async -> [OwlHint] {
            [OwlHint(id: "ai-one", kind: .fix, title: "Say it plainly", range: NSRange(location: 0, length: 3), replacement: "One", source: "local:test")]
        }
    }

    /// FIX (astra-767): an automatic check's hint opened its bubble over an open Ask Cedric. One asked for still does.
    func testAnAutomaticHintWaitsBehindTheBadgeWhileAskCedricIsOpen() throws {
        for (quiet, asking) in [(true, true), (false, true), (true, false)] {
            let name = "cedric-tests-owl-ask-\(UUID().uuidString)"
            let d = try XCTUnwrap(UserDefaults(suiteName: name))
            defer { d.removePersistentDomain(forName: name) }
            LocalAISettings(enabled: true, backend: .ollama, model: "m", automaticChecks: true).save(to: d)
            LocalAISettings.recordServerConsent(in: d)
            let text = String(repeating: "The quick brown fox jumps over the lazy dog. ", count: 8)
            let editor = editor(text, fileName: "note.txt")
            editor.owl.defaults = d
            editor.owl.providerOverride = { _ in OneHint() }
            if asking {
                editor.askCedric()
                XCTAssertTrue(wait { editor.askIsOpen })
            }
            editor.owl.askAI({ self.snapshot(text, "note.txt", .plain) }, quiet: quiet)
            XCTAssertTrue(wait { editor.owl.visible?.hint.id == "ai-one" }, "the hint is there")
            XCTAssertEqual(editor.bubbleOpen, !(quiet && asking), "quiet \(quiet), asking \(asking)")
            editor.owl.cancel()
        }
    }

    /// FIX (astra-728, astra-763): an edit under a composition.
    func testNoEditGoesInUnderACompositionAndTheEditorSaysItIsComposing() throws {
        let text = "let s = \u{201C}hello\n"
        let editor = editor(text, fileName: "main.swift")
        XCTAssertTrue(wait { editor.owl.visible?.hint.id == RulesHintProvider.smartQuotesID })
        editor.askCedric()
        let model = try XCTUnwrap(editor.askModel)
        XCTAssertFalse(editor.owl.isComposing())
        editor.textView.selectedRange = NSRange(location: 14, length: 0)
        editor.textView.setMarkedText("\u{304B}\u{306A}", selectedRange: NSRange(location: 2, length: 0))
        try XCTSkipIf(editor.textView.markedTextRange == nil, "no composition here")
        XCTAssertTrue(editor.owl.isComposing())
        let composing = editor.textView.text
        editor.applyFix()
        XCTAssertEqual(editor.textView.text, composing)
        XCTAssertNotNil(editor.textView.markedTextRange)
        let proposal = OwlEditProposal(range: NSRange(location: 0, length: 3), original: "let", replacement: "var", reason: "test",
                                       firstLine: 1, lastLine: 1, generation: editor.generation, anchor: .text)
        XCTAssertEqual(model.apply(proposal), .refused)
        XCTAssertEqual(editor.textView.text, composing)
        editor.textView.unmarkText()
        XCTAssertEqual(model.apply(proposal), .applied, "once the word is done")
    }

    /// FIX (astra-815): a tapped "Line N" went to that number, whatever the line said by then.
    func testACitedLineIsFoundAfterAnEdit() async throws {
        let text = "alpha\nbravo\ncharlie\ndelta\n"
        var now = text
        let model = AskCedricModel(fileName: nil, language: .plain)
        model.makeSnapshot = { OwlDocumentSnapshot(text: text, generation: 0) }
        model.documentNow = {
            .init(text: now as NSString, generation: 1, readOnly: false, large: false, lines: LineIndex(now as NSString))
        }
        model.settingsProvider = { .default }
        model.makeEngine = { _ in Citing() }
        await model.prepare()
        model.ask("What is on line 3?")
        await model.task?.value
        let entry = try XCTUnwrap(model.entries.last { $0.role == .owl })
        XCTAssertTrue(entry.text.contains("line 3"), entry.text)
        XCTAssertEqual(model.lineNow(3, in: entry), 3)
        now = "zero\n" + text
        XCTAssertEqual(model.lineNow(3, in: entry), 4)
        now = "alpha\nbravo\n"
        XCTAssertNil(model.lineNow(3, in: entry))
    }

    private struct Citing: OwlChatEngine {
        var title: String { "Fake" }
        var scoreKey: String { "fake" }
        var contextBudget: Int { 6_000 }
        func turn(_ messages: [OwlChatMessage], tools: [OwlToolSpec], toolbox: OwlToolbox?, maxTokens: Int,
                  onText: @escaping @Sendable (String) -> Void) async throws -> OwlTurn {
            .answer("It says charlie on line 3.")
        }
    }
}
