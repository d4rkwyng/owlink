import XCTest
import UIKit
import CedricCore

/// Ask Cedric's Apply on iOS (EditorViewController.apply, behind
/// AskCedricModel.apply): a proposal that replaces ONE quote character is an
/// edit of the file, not typing. The editor's typing rules (auto-pair, wrap a
/// selection) must not act on it; it is one undo step and leaves the new text
/// selected.
@MainActor
final class AskCedricApplyQuoteTests: XCTestCase {
    private var windows: [UIWindow] = []
    private var oldAutoClose: Any?

    override func setUp() async throws {
        // The typing rules read this; set it, don't inherit it.
        oldAutoClose = AppSettings.defaults.object(forKey: AppSettings.Key.autoCloseBrackets)
        AppSettings.autoCloseBrackets = true
    }

    override func tearDown() async throws {
        for window in windows { window.isHidden = true; window.rootViewController = nil }
        windows = []
        if let oldAutoClose { AppSettings.defaults.set(oldAutoClose, forKey: AppSettings.Key.autoCloseBrackets) } else {
            AppSettings.defaults.removeObject(forKey: AppSettings.Key.autoCloseBrackets)
        }
    }

    private func editor(_ text: String) -> EditorViewController {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true).appendingPathComponent("main.swift")
        let doc = TextDocument(fileURL: url)
        doc.text = text
        doc.language = .forFile(named: "main.swift", content: text)
        let editor = EditorViewController(document: doc, readModeOnOpen: false)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.rootViewController = UINavigationController(rootViewController: editor)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        editor.textView.becomeFirstResponder()
        windows.append(window)
        return editor
    }

    /// Applies "replace `original` (one character) with `replacement`" as Ask Cedric's Apply button does,
    /// then checks the text, the selection and that one Undo puts it all back.
    private func check(_ text: String, original: String, replacement: String, expected: String,
                       file: StaticString = #filePath, line: UInt = #line) {
        let editor = editor(text)
        editor.askCedric()
        guard let model = editor.askModel else { return XCTFail("no Ask Cedric model", file: file, line: line) }
        let at = (text as NSString).range(of: original)
        let proposal = OwlEditProposal(range: at, original: original, replacement: replacement, reason: "test",
                                       firstLine: 1, lastLine: 1, generation: editor.generation, anchor: .text)
        XCTAssertEqual(model.apply(proposal), .applied, file: file, line: line)
        XCTAssertEqual(editor.textView.text, expected, file: file, line: line)
        XCTAssertEqual(editor.textView.selectedRange, NSRange(location: at.location, length: (replacement as NSString).length),
                       "the new text is selected", file: file, line: line)
        editor.textView.undoManager?.undo()
        XCTAssertEqual(editor.textView.text, text, "one Undo restores it", file: file, line: line)
    }

    /// Typing in a long file: its cards are checked again a moment later, off the main thread, and show the new verdict.
    func testALongFilesCardFollowsTheTyping() async throws {
        let editor = editor(String(repeating: "one line of text\n", count: 4_000) + "the limit is 10\n")
        editor.askCedric()
        let model = try XCTUnwrap(editor.askModel)
        model.askIsVisible = { true }
        let s = OwlDocumentSnapshot(text: editor.textView.text, generation: editor.generation, fileName: "a.txt", language: "plain")
        XCTAssertGreaterThan(s.length, OwlCardChecker.inlineLimit)
        let p = try OwlEditProposal.anchored(find: "limit is 10", replace: "limit is 20", in: s).get()
        model.entries = [.init(role: .owl, text: "", cards: [.init(id: 0, proposal: p, needsShowAll: false, firstLine: 4_001, lastLine: 4_001)])]
        model.refreshCards()
        func card() -> AskCedricModel.Card? { model.entries.first?.cards.first }
        func ready() -> Bool { if case .ready = card()?.state { true } else { false } }
        func until(_ what: String, _ done: () -> Bool) async {
            let end = Date().addingTimeInterval(10)
            while !done(), Date() < end { try? await Task.sleep(for: .milliseconds(20)) }
            XCTAssertTrue(done(), "\(what): \(String(describing: card()?.state)) line \(card()?.firstLine ?? 0)")
        }
        XCTAssertTrue(ready())
        editor.textView.selectedRange = NSRange(location: 0, length: 0)
        editor.textView.insertText("new\n")
        await until("the line moved") { ready() && card()?.firstLine == 4_002 }
        editor.textView.insertText("the limit is 10\n")
        await until("its text is there twice") { !ready() }
        editor.textView.undoManager?.undo()
        await until("and once again") { ready() }
    }

    /// astra-788: a card for the selected lines stays ready after typing above them and then below them, although
    /// the same text is also elsewhere.
    func testASelectionsCardFollowsTypingOnBothSides() async throws {
        let part = "one\nlimit is 10\n"
        let editor = editor(part + "--\n" + part + "--\n" + part)
        editor.askCedric()
        let model = try XCTUnwrap(editor.askModel)
        model.askIsVisible = { true }
        let box = NSRange(location: (part as NSString).length + 3, length: (part as NSString).length)
        var p = OwlEditProposal(range: NSRange(location: box.location + 4, length: 11), original: "limit is 10", replacement: "limit is 20",
                                reason: "", firstLine: 5, lastLine: 5, generation: editor.generation, anchor: .text)
        p.confine(to: box, in: editor.textView.text as NSString)
        model.entries = [.init(role: .owl, text: "", cards: [.init(id: 0, proposal: p, needsShowAll: false, firstLine: 5, lastLine: 5)])]
        model.refreshCards()
        func card() -> AskCedricModel.Card? { model.entries.first?.cards.first }
        func ready() -> Bool { if case .ready = card()?.state { true } else { false } }
        XCTAssertTrue(ready())
        editor.textView.selectedRange = NSRange(location: 0, length: 0)
        editor.textView.insertText("new\n")
        let end = Date().addingTimeInterval(10)
        while card()?.firstLine != 6, Date() < end { try? await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(ready() && card()?.firstLine == 6, "\(String(describing: card()?.state))")
        editor.textView.selectedRange = NSRange(location: (editor.textView.text as NSString).length, length: 0)
        editor.textView.insertText("end\n")
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertTrue(ready(), "\(String(describing: card()?.state))")
        guard case .ready(let at) = card()?.state else { return }
        XCTAssertEqual(at, NSRange(location: box.location + 8, length: 11))
    }

    /// astra-479: a card checked when it was made is checked again against
    /// the text and the language as they are now, as on the Mac.
    func testApplyChecksTheEditAgainstTheTextAsItIsNow() throws {
        let editor = editor("{\"limit\": 10}\n")
        editor.setLanguage(.json)
        editor.askCedric()
        let model = try XCTUnwrap(editor.askModel)
        func card(_ find: String, _ replace: String) throws -> UUID {
            let s = OwlDocumentSnapshot(text: editor.textView.text, generation: editor.generation, fileName: "main.swift",
                                        language: editor.document.language.language.rawValue)
            var p = try OwlEditProposal.anchored(find: find, replace: replace, in: s).get()
            p.validate(in: s, script: nil)
            let entry = AskCedricModel.Entry(role: .owl, text: "", cards: [
                .init(id: 0, proposal: p, needsShowAll: false, firstLine: 1, lastLine: 1)])
            model.entries = [entry]
            model.refreshCards()
            return entry.id
        }
        func state() -> OwlEditProposal.ApplyState? { model.entries.first?.cards.first?.state }
        func ready() -> Bool { if case .ready = state() { true } else { false } }

        func setText(_ t: String) {
            XCTAssertTrue(editor.applyTextEdits([(NSRange(location: 0, length: editor.textView.textStorage.length), t)],
                                                selection: NSRange(location: 0, length: 0), actionName: "Test"))
        }

        var id = try card("10", "\"unlimited\"")
        XCTAssertTrue(ready(), "\(String(describing: state()))")
        // The user quotes the number: the same edit would now break the JSON.
        setText("{\"limit\": \"10\"}\n")
        model.applyCard(entry: id, card: 0)
        XCTAssertEqual(editor.textView.text, "{\"limit\": \"10\"}\n")
        XCTAssertFalse(ready())
        model.refreshCards()
        XCTAssertFalse(ready())

        // Made in Plain Text, then the language is JSON.
        setText("{\"limit\": 10}\n")
        editor.setLanguage(.plain)
        id = try card("10", "10,")
        XCTAssertTrue(ready())
        editor.setLanguage(.json)
        model.applyCard(entry: id, card: 0)
        XCTAssertEqual(editor.textView.text, "{\"limit\": 10}\n")
        // Still fine: applied.
        id = try card("10", "20")
        model.applyCard(entry: id, card: 0)
        XCTAssertEqual(editor.textView.text, "{\"limit\": 20}\n")
    }

    /// Apply Anyway… (cedric-use-09): asks once, one Undo, and never past a changed text or a read-only document.
    func testApplyAnywayAsksOnceAndIsOneUndo() throws {
        let text = "{\"limit\": 10}\n", broken = "{\"limit\": 10,,}\n"
        let editor = editor(text)
        editor.setLanguage(.json)
        editor.askCedric()
        let model = try XCTUnwrap(editor.askModel)
        let s = OwlDocumentSnapshot(text: text, generation: editor.generation, fileName: "main.swift", language: "json")
        func card() throws -> UUID {
            var p = try OwlEditProposal.anchored(find: "10", replace: "10,,", in: s).get()
            p.validate(in: s, script: nil)
            let entry = AskCedricModel.Entry(role: .owl, text: "", cards: [.init(id: 0, proposal: p, needsShowAll: false, firstLine: 1, lastLine: 1)])
            model.entries = [entry]
            model.refreshCards()
            return entry.id
        }
        func refused() -> Bool { if case .failsValidation = model.entries.first?.cards.first?.state { true } else { false } }

        var id = try card()
        XCTAssertTrue(refused(), "\(String(describing: model.entries.first?.cards.first?.state))")
        model.applyCard(entry: id, card: 0)
        XCTAssertEqual(editor.textView.text, text, "Apply stays off")
        model.askApplyAnyway(entry: id, card: 0)
        XCTAssertEqual(editor.textView.text, text, "nothing before the answer")
        XCTAssertNotNil(model.anywayQuestion)
        model.answerApplyAnyway(false)
        XCTAssertNil(model.anywayQuestion)
        XCTAssertEqual(editor.textView.text, text, "Cancel changes nothing")
        XCTAssertTrue(refused(), "and the card stays")
        model.askApplyAnyway(entry: id, card: 0)
        model.answerApplyAnyway(true)
        XCTAssertEqual(editor.textView.text, broken)
        XCTAssertNil(model.anywayQuestion, "asked once")
        XCTAssertEqual(model.entries.first?.cards.count, 0)
        editor.textView.undoManager?.undo()
        XCTAssertEqual(editor.textView.text, text, "one Undo")

        // The text changes while it asks, then before it is pressed.
        id = try card()
        model.askApplyAnyway(entry: id, card: 0)
        editor.textView.selectedRange = NSRange(location: 11, length: 0)
        editor.textView.insertText("5")
        let typed = "{\"limit\": 150}\n"
        XCTAssertEqual(editor.textView.text, typed)
        model.answerApplyAnyway(true)
        XCTAssertEqual(editor.textView.text, typed, "never over a changed text")
        model.askApplyAnyway(entry: id, card: 0)
        XCTAssertNil(model.anywayQuestion)
        XCTAssertFalse(refused(), "no Apply Anyway… on a stale card")

        // Read-only.
        editor.textView.undoManager?.undo()
        XCTAssertEqual(editor.textView.text, text)
        id = try card()
        let writable = model.documentNow
        model.documentNow = { var n = writable(); n.readOnly = true; return n }
        model.askApplyAnyway(entry: id, card: 0)
        XCTAssertNil(model.anywayQuestion)
        XCTAssertEqual(model.entries.first?.cards.first?.state, .readOnly)
    }

    /// Cedric's edit over several lines, right after typing: one Undo takes back his edit and nothing
    /// that was typed, and Redo brings it back.
    func testOneUndoTakesBackCedricsEditAndKeepsWhatWasTyped() throws {
        let editor = editor("one\ntwo\nthree\n")
        editor.textView.selectedRange = NSRange(location: 0, length: 0)
        for c in "my " { editor.textView.insertText(String(c)) }
        let typed = "my one\ntwo\nthree\n"
        XCTAssertEqual(editor.textView.text, typed)
        editor.askCedric()
        let model = try XCTUnwrap(editor.askModel)
        let original = "one\ntwo\n"
        let proposal = OwlEditProposal(range: (typed as NSString).range(of: original), original: original,
                                       replacement: "1\n2\n2b\n", reason: "test", firstLine: 1, lastLine: 2,
                                       generation: editor.generation, anchor: .text)
        XCTAssertEqual(model.apply(proposal), .applied)
        let applied = "my 1\n2\n2b\nthree\n"
        XCTAssertEqual(editor.textView.text, applied)
        let undo = try XCTUnwrap(editor.textView.undoManager)
        XCTAssertEqual(undo.undoActionName, String(localized: "Cedric’s Edit"))
        undo.undo()
        XCTAssertEqual(editor.textView.text, typed)
        undo.redo()
        XCTAssertEqual(editor.textView.text, applied)
        undo.undo()
        undo.undo()
        XCTAssertFalse(editor.textView.text.hasPrefix("my "), "the typing is a step of its own")
    }

    func testApplyingOneCurlyQuoteReplacesItAndUndoesInOneStep() {
        check("let s = \u{201C}hello\n", original: "\u{201C}", replacement: "\"", expected: "let s = \"hello\n")
    }

    func testApplyingOneStraightQuoteForAnotherReplacesItAndUndoesInOneStep() {
        check("let s = 'hello\n", original: "'", replacement: "\"", expected: "let s = \"hello\n")
    }
}
