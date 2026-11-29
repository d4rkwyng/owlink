import XCTest
import UIKit
import CedricCore

/// `[[` completion on iOS (the Mac's WikiCompletion): what is being typed,
/// the edit a picked note makes, the root the names may come from, and
/// the list in a hosted editor over a folder of notes.
@MainActor
final class WikiCompletionTests: XCTestCase {
    private var windows: [UIWindow] = []
    private var dirs: [URL] = []
    private var previousAutoCloseBrackets: Any?

    override func setUp() async throws {
        previousAutoCloseBrackets = AppSettings.defaults.object(forKey: AppSettings.Key.autoCloseBrackets)
    }

    override func tearDown() async throws {
        for w in windows { w.isHidden = true; w.rootViewController = nil }
        windows = []
        for d in dirs { try? FileManager.default.removeItem(at: d) }
        dirs = []
        if let previousAutoCloseBrackets {
            AppSettings.defaults.set(previousAutoCloseBrackets, forKey: AppSettings.Key.autoCloseBrackets)
        } else {
            AppSettings.defaults.removeObject(forKey: AppSettings.Key.autoCloseBrackets)
        }
    }

    // MARK: The decisions

    private func typing(_ text: String, caret: Int? = nil, markdown: Bool = true, marked: Bool = false) -> WikiLinks.Typing? {
        let ns = text as NSString
        return WikiCompletionIOS.typing(in: ns, lines: LineIndex(ns), selection: NSRange(location: caret ?? ns.length, length: 0),
                                        markedText: marked, fences: markdown ? FenceIndex() : nil)
    }

    func testTypingIsFoundOnTheCaretsLine() {
        XCTAssertEqual(typing("Intro\nSee [[Be"), WikiLinks.Typing(start: 12, query: "Be"))
        XCTAssertEqual(typing("Intro\nSee [["), WikiLinks.Typing(start: 12, query: ""))
        // A `[[` on the line above doesn't count.
        XCTAssertNil(typing("See [[Be\nnext"))
        // Closed, an alias, a heading, or a code span.
        XCTAssertNil(typing("[[Beta]] and"))
        XCTAssertNil(typing("[[Beta|al"))
        XCTAssertNil(typing("[[Beta#Pa"))
        XCTAssertNil(typing("`[[Be"))
        // A selection, or marked (IME) text.
        let ns = "See [[Be" as NSString
        XCTAssertNil(WikiCompletionIOS.typing(in: ns, lines: LineIndex(ns), selection: NSRange(location: 6, length: 2),
                                              markedText: false, fences: nil))
        XCTAssertNil(typing("See [[Be", marked: true))
        // A line index for other text is not trusted.
        XCTAssertNil(WikiCompletionIOS.typing(in: ns, lines: LineIndex("other" as NSString), selection: NSRange(location: 8, length: 0),
                                              markedText: false, fences: nil))
        // Past the longest column looked at.
        let long = String(repeating: "x", count: WikiLinks.maxTypingColumn) + "[[Be"
        XCTAssertNil(typing(long))
    }

    func testNotInFencedCodeInMarkdown() {
        let fenced = "```\n[[Be"
        XCTAssertNil(typing(fenced))
        XCTAssertNil(typing("~~~\nx\n[[Be"))
        // After the fence closes it is offered again.
        XCTAssertEqual(typing("```\ncode\n```\n[[Be")?.query, "Be")
        // Plain text has no fences.
        XCTAssertEqual(typing(fenced, markdown: false)?.query, "Be")
    }

    func testJustOpened() {
        XCTAssertTrue(WikiCompletionIOS.justOpened("See [[" as NSString, selection: NSRange(location: 6, length: 0)))
        XCTAssertFalse(WikiCompletionIOS.justOpened("See [[" as NSString, selection: NSRange(location: 5, length: 0)))
        XCTAssertFalse(WikiCompletionIOS.justOpened("See [[" as NSString, selection: NSRange(location: 6, length: 1)))
        XCTAssertFalse(WikiCompletionIOS.justOpened("[" as NSString, selection: NSRange(location: 1, length: 0)))
        // Auto-closed: `[[|]]`.
        XCTAssertTrue(WikiCompletionIOS.justOpened("[[]]" as NSString, selection: NSRange(location: 2, length: 0)))
    }

    func testInsertionReplacesTheQueryAndClosesTheLink() throws {
        let text = "Go to [[Be\nnext" as NSString
        let edit = try XCTUnwrap(WikiCompletionIOS.insertion("Beta", start: 8, caret: 10, in: text))
        XCTAssertEqual(edit.range, NSRange(location: 8, length: 2))
        XCTAssertEqual(edit.replacement, "Beta]]")
        XCTAssertEqual(edit.selection, NSRange(location: 14, length: 0))
        // `]]` already after the caret: not doubled, the caret goes past it.
        let closed = "Go to [[Be]] next" as NSString
        let past = try XCTUnwrap(WikiCompletionIOS.insertion("Beta", start: 8, caret: 10, in: closed))
        XCTAssertEqual(past.replacement, "Beta")
        XCTAssertEqual(past.selection, NSRange(location: 14, length: 0))
        // One `]` only is not a close.
        let half = try XCTUnwrap(WikiCompletionIOS.insertion("Beta", start: 8, caret: 10, in: "Go to [[Be]" as NSString))
        XCTAssertEqual(half.replacement, "Beta]]")
        // A folder path insert, at the end of the text.
        let end = try XCTUnwrap(WikiCompletionIOS.insertion("sub/Gamma", start: 2, caret: 2, in: "[[" as NSString))
        XCTAssertEqual(end.replacement, "sub/Gamma]]")
        XCTAssertEqual(end.selection, NSRange(location: 13, length: 0))
        // Nonsense ranges are refused.
        XCTAssertNil(WikiCompletionIOS.insertion("Beta", start: 11, caret: 10, in: text))
        XCTAssertNil(WikiCompletionIOS.insertion("Beta", start: 0, caret: 99, in: text))
    }

    func testCompletionRootStaysWithinTheGrant() throws {
        let g = try folder()
        let vault = g.appendingPathComponent("vault")
        try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true)
        let doc = vault.appendingPathComponent("Note.md")
        let other = try folder()
        let link = g.appendingPathComponent("out")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: other)
        // The grant, and a folder inside it.
        XCTAssertEqual(NoteLinksModel.completionRoot(g, document: doc, granted: g), g)
        XCTAssertEqual(NoteLinksModel.completionRoot(vault, document: doc, granted: g), vault)
        // Above the grant, beside it, or out of it through a link.
        XCTAssertNil(NoteLinksModel.completionRoot(g.deletingLastPathComponent(), document: doc, granted: g))
        XCTAssertNil(NoteLinksModel.completionRoot(other, document: doc, granted: g))
        XCTAssertNil(NoteLinksModel.completionRoot(link, document: doc, granted: g))
        XCTAssertNil(NoteLinksModel.completionRoot(URL(fileURLWithPath: "/"), document: doc, granted: g))
        // A name that only looks like it is inside.
        XCTAssertNil(NoteLinksModel.completionRoot(URL(fileURLWithPath: g.path + "-x"), document: doc, granted: g))
        // No grant: the note's own folder only, never above it.
        XCTAssertEqual(NoteLinksModel.completionRoot(vault, document: doc, granted: nil), vault)
        XCTAssertNil(NoteLinksModel.completionRoot(g, document: doc, granted: nil))
        XCTAssertNil(NoteLinksModel.completionRoot(nil, document: doc, granted: nil))
        // Never the home folder or the disk's root, even as the note's folder.
        XCTAssertNil(NoteLinksModel.completionRoot(g, document: g.appendingPathComponent("x.md"), granted: nil, home: g))
        let above = g.deletingLastPathComponent()
        XCTAssertNil(NoteLinksModel.completionRoot(above, document: above.appendingPathComponent("x.md"), granted: nil, home: g))
        XCTAssertNil(NoteLinksModel.completionRoot(URL(fileURLWithPath: "/"), document: URL(fileURLWithPath: "/x.md"), granted: nil))
    }

    func testListedNotesFollowTheVaultListing() throws {
        let d = try vault()
        let listed = try XCTUnwrap(NoteLinksModel.listedNotes(root: d))
        XCTAssertEqual(listed.index.paths, ["Alpha.md", "Beta.md", "sub/Gamma.txt"], "no hidden notes")
        XCTAssertNotNil(listed.rootID)
        // A root that is a symbolic link is not listed.
        let link = try folder().appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: d)
        XCTAssertNil(NoteLinksModel.listedNotes(root: link))
        XCTAssertNil(NoteLinksModel.listedNotes(root: d, cancelled: { true }))
    }

    // MARK: In the editor

    private func folder() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        dirs.append(d)
        return d
    }

    private func vault() throws -> URL {
        let d = try folder()
        try FileManager.default.createDirectory(at: d.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: d.appendingPathComponent(".hidden"), withIntermediateDirectories: true)
        try Data("# Alpha\n".utf8).write(to: d.appendingPathComponent("Alpha.md"))
        try Data("# Beta\n".utf8).write(to: d.appendingPathComponent("Beta.md"))
        try Data("Gamma\n".utf8).write(to: d.appendingPathComponent("sub/Gamma.txt"))
        try Data("Secret\n".utf8).write(to: d.appendingPathComponent(".hidden/Secret.md"))
        return d
    }

    private func editor(_ url: URL, text: String) throws -> EditorViewController {
        try Data(text.utf8).write(to: url)
        let doc = TextDocument(fileURL: url)
        doc.text = text
        doc.language = .forFile(named: url.lastPathComponent, content: text)
        let editor = EditorViewController(document: doc, readModeOnOpen: false)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.rootViewController = UINavigationController(rootViewController: editor)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        windows.append(window)
        editor.textView.becomeFirstResponder()
        return editor
    }

    /// Waits for the listing and the latest ranking.
    private func settle(_ e: EditorViewController) async {
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            if let c = e.wikiCompletion, c.isSettled { return }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    func testTypingBracketsOffersTheFolderNotesAndInserts() async throws {
        for autoClose in [false, true] {
            AppSettings.autoCloseBrackets = autoClose
            let d = try vault()
            let e = try editor(d.appendingPathComponent("Links.md"), text: "Go to \n")
            e.textView.selectedRange = NSRange(location: 6, length: 0)
            e.textView.insertText("[")
            XCTAssertFalse(e.wikiCompletion?.isActive ?? false, "one [ opens nothing")
            e.textView.insertText("[")
            await settle(e)
            let c = try XCTUnwrap(e.wikiCompletion, "autoClose \(autoClose)")
            XCTAssertTrue(c.isActive)
            XCTAssertTrue(c.isShown, "the list is on screen")
            XCTAssertEqual(Set(c.shownNames), ["Alpha", "Beta", "Gamma", "Links"], "autoClose \(autoClose): not the hidden note")
            e.textView.insertText("Be")
            await settle(e)
            XCTAssertEqual(c.query, "Be")
            XCTAssertEqual(c.shownNames.first, "Beta")
            let before = e.textView.text
            c.activate(0)
            XCTAssertEqual(e.textView.text, "Go to [[Beta]]\n", "autoClose \(autoClose): `]]` once")
            XCTAssertEqual(e.textView.selectedRange, NSRange(location: 14, length: 0))
            XCTAssertFalse(c.isActive)
            XCTAssertTrue(e.document.hasUnsavedChanges)
            // One undo step takes the pick back, leaving what was typed.
            e.textView.undoManager?.undo()
            XCTAssertEqual(e.textView.text, before)
        }
    }

    func testListGoesWhenTheCaretLeavesAndEscCloses() async throws {
        AppSettings.autoCloseBrackets = false
        let d = try vault()
        let e = try editor(d.appendingPathComponent("Links.md"), text: "Top\nGo to \n")
        // Pasted with the name after it, as the Mac: only a `[[` just typed opens it.
        e.textView.selectedRange = NSRange(location: 10, length: 0)
        e.textView.insertText("[[Al")
        await settle(e)
        XCTAssertFalse(e.wikiCompletion?.isActive ?? false)
        // "Top\nGo to [[Al\n": a `[[` typed on the first line.
        e.textView.selectedRange = NSRange(location: 3, length: 0)
        e.textView.insertText("[[")
        await settle(e)
        let c = try XCTUnwrap(e.wikiCompletion)
        XCTAssertTrue(c.isActive)
        XCTAssertTrue(c.wantsKeys)
        e.textView.insertText("a")
        await settle(e)
        XCTAssertEqual(c.query, "a", "the list follows the typing")
        e.textView.selectedRange = NSRange(location: 1, length: 0)
        XCTAssertFalse(c.isActive, "the caret left the [[")
        XCTAssertFalse(c.isShown)
        e.textView.selectedRange = NSRange(location: 6, length: 0)
        e.textView.insertText("[[")
        await settle(e)
        XCTAssertTrue(c.isActive)
        XCTAssertGreaterThan(c.shownNames.count, 1)
        c.key(.down)
        XCTAssertEqual(c.selectedRow, 1)
        c.key(.up)
        XCTAssertEqual(c.selectedRow, 0)
        let text = e.textView.text
        c.key(.dismiss)
        XCTAssertFalse(c.isActive)
        XCTAssertFalse(c.wantsKeys)
        XCTAssertEqual(e.textView.text, text, "Esc changes nothing")
    }

    func testFencedCodeOffersNothing() async throws {
        AppSettings.autoCloseBrackets = false
        let d = try vault()
        let e = try editor(d.appendingPathComponent("Links.md"), text: "```\n\n```\n")
        e.textView.selectedRange = NSRange(location: 4, length: 0)
        e.textView.insertText("[[")
        await settle(e)
        XCTAssertFalse(e.wikiCompletion?.isActive ?? false)
        XCTAssertEqual(e.textView.text, "```\n[[\n```\n")
    }

    /// A registry of folder grants of its own (its bookmarks in a suite removed afterwards).
    private func testGrants() throws -> PreviewFolderGrants {
        let suite = "cedric-tests-grants-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return PreviewFolderGrants(defaults: defaults)
    }

    func testGrantedFolderIsListedAndASwappedOneIsNot() async throws {
        AppSettings.autoCloseBrackets = false
        for swapped in [false, true] {
            let d = try vault()
            let grants = try testGrants()
            XCTAssertTrue(grants.add(d))
            let e = try editor(d.appendingPathComponent("Links.md"), text: "Go to \n")
            e.folderGrants = grants
            if swapped {
                // The grant replaced by a link to another folder of notes.
                let o = try folder()
                try Data("# Thief\n".utf8).write(to: o.appendingPathComponent("Thief.md"))
                try Data("Go to \n".utf8).write(to: o.appendingPathComponent("Links.md"))
                let moved = d.deletingLastPathComponent().appendingPathComponent(d.lastPathComponent + "-moved")
                try FileManager.default.moveItem(at: d, to: moved)
                dirs.append(moved)
                try FileManager.default.createSymbolicLink(at: d, withDestinationURL: o)
            }
            e.textView.selectedRange = NSRange(location: 6, length: 0)
            e.textView.insertText("[[")
            await settle(e)
            let c = try XCTUnwrap(e.wikiCompletion)
            if swapped {
                XCTAssertFalse(c.shownNames.contains("Thief"))
                XCTAssertFalse(c.isActive, "no root: nothing offered")
            } else {
                XCTAssertEqual(Set(c.shownNames), ["Alpha", "Beta", "Gamma", "Links"])
            }
        }
    }
}
