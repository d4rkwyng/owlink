import XCTest
import UIKit
import CedricCore
import Darwin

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
        let named = typing("Intro\nSee [[Be")
        XCTAssertEqual(named?.start, 12)
        XCTAssertEqual(named?.query, "Be")
        let bare = typing("Intro\nSee [[")
        XCTAssertEqual(bare?.start, 12)
        XCTAssertEqual(bare?.query, "")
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
        // Nor when that is what was granted: the grant itself is held to the same rule.
        XCTAssertNil(NoteLinksModel.completionRoot(g, document: g.appendingPathComponent("x.md"), granted: g, home: g))
        XCTAssertNil(NoteLinksModel.completionRoot(above, document: above.appendingPathComponent("x.md"), granted: above, home: g))
        XCTAssertNil(NoteLinksModel.completionRoot(URL(fileURLWithPath: "/"), document: URL(fileURLWithPath: "/x.md"),
                                                   granted: URL(fileURLWithPath: "/")))
        // A folder inside a granted home folder is still a vault's.
        XCTAssertEqual(NoteLinksModel.completionRoot(vault, document: doc, granted: g, home: g), vault)
    }

    func testListedNotesFollowTheVaultListing() throws {
        let d = try vault()
        let doc = d.appendingPathComponent("Alpha.md")
        let listed = try XCTUnwrap(NoteLinksModel.listedNotes(root: d, document: doc))
        XCTAssertEqual(listed.index.paths, ["Alpha.md", "Beta.md", "sub/Gamma.txt"], "no hidden notes")
        XCTAssertNotNil(listed.rootID)
        XCTAssertEqual(listed.rootID, Beneath.FileID(path: d.path, followLast: false))
        // A root that is a symbolic link is not listed.
        let link = try folder().appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: d)
        XCTAssertNil(NoteLinksModel.listedNotes(root: link, document: link.appendingPathComponent("Alpha.md")))
        XCTAssertNil(NoteLinksModel.listedNotes(root: d, document: doc, cancelled: { true }))
        // The same notes the Backlinks listing finds by path.
        XCTAssertEqual(listed.index.paths, NoteLinksModel.notes(under: d).paths.sorted())
        // A link to a folder of notes inside the root is not walked into.
        let o = try folder()
        try Data("# Thief\n".utf8).write(to: o.appendingPathComponent("Thief.md"))
        try FileManager.default.createSymbolicLink(at: d.appendingPathComponent("out"), withDestinationURL: o)
        try FileManager.default.createSymbolicLink(at: d.appendingPathComponent("Linked.md"), withDestinationURL: o.appendingPathComponent("Thief.md"))
        XCTAssertEqual(NoteLinksModel.listedNotes(root: d, document: doc)?.index.paths, ["Alpha.md", "Beta.md", "sub/Gamma.txt"])
    }

    /// Review round 1, must-fix 1: the grant is `alias/Vault` and `alias`
    /// is pointed at another folder that has a `Vault` too. The names are
    /// the granted folder's (listed from its descriptor), never the ones
    /// the path leads to now.
    func testListingStaysInTheGrantWhenAFolderAboveItIsRetargeted() throws {
        let a = try folder(), b = try folder()
        for (f, name) in [(a, "Mine"), (b, "Thief")] {
            try FileManager.default.createDirectory(at: f.appendingPathComponent("Vault"), withIntermediateDirectories: true)
            try Data("# \(name)\n".utf8).write(to: f.appendingPathComponent("Vault/\(name).md"))
        }
        let alias = try folder().appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: a)
        let granted = alias.appendingPathComponent("Vault").standardizedFileURL
        let path = PreviewGrantSet.resolvedPath(granted)
        let grant = PreviewFolderGrants.Grant(url: granted, resolved: URL(fileURLWithPath: path, isDirectory: true),
                                              id: Beneath.FileID(path: path, followLast: false))
        let document = granted.appendingPathComponent("Mine.md")
        XCTAssertEqual(NoteLinksModel.listedNotes(root: granted, document: document, anchor: grant)?.index.paths,
                       ["Mine.md"], "the control")
        try FileManager.default.removeItem(at: alias)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: b)
        XCTAssertEqual(NoteLinksModel.notes(under: granted).paths, ["Thief.md"], "the path leads to the other folder now")
        let dir = NoteLinksModel.openRoot(granted, expected: nil, anchor: grant)
        XCTAssertGreaterThanOrEqual(dir, 0)
        guard dir >= 0 else { return }
        defer { close(dir) }
        let paths = NoteLinksModel.notes(beneath: dir).paths
        XCTAssertEqual(paths, ["Mine.md"])
        XCTAssertFalse(paths.contains("Thief.md"))
        XCTAssertNil(NoteLinksModel.listedNotes(root: granted, document: document, anchor: grant))
    }

    func testRetargetedAliasCannotListTheRecordedHomeFolder() throws {
        let original = try folder(), replacement = try folder()
        let home = original.appendingPathComponent("Vault", isDirectory: true)
        let ordinary = replacement.appendingPathComponent("Vault", isDirectory: true)
        for directory in [home, ordinary] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data("# Current\n".utf8).write(to: directory.appendingPathComponent("Current.md"))
        }
        try Data("# Private\n".utf8).write(to: home.appendingPathComponent("Private.md"))
        let alias = try folder().appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: original)
        let granted = alias.appendingPathComponent("Vault", isDirectory: true)
        let document = granted.appendingPathComponent("Current.md")
        let path = PreviewGrantSet.resolvedPath(granted)
        let grant = PreviewFolderGrants.Grant(url: granted, resolved: URL(fileURLWithPath: path, isDirectory: true),
                                              id: Beneath.FileID(path: path, followLast: false))
        XCTAssertEqual(NoteLinksModel.listedNotes(root: granted, document: document, anchor: grant)?.index.paths,
                       ["Current.md", "Private.md"], "the recorded folder is readable")
        XCTAssertNil(NoteLinksModel.listedNotes(root: granted, document: document, anchor: grant, home: home))

        try FileManager.default.removeItem(at: alias)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: replacement)
        XCTAssertEqual(NoteLinksModel.completionRoot(granted, document: document, granted: granted, home: home),
                       granted, "the live URL alone passes the bound")
        XCTAssertNil(NoteLinksModel.listedNotes(root: granted, document: document, anchor: grant, home: home),
                     "the opened folder is home and must yield no notes")
    }

    /// Review round 1, must-fix 4: a bare name opens the note beside this
    /// one first (`WikiVault.resolve`), so the root's note of that name is
    /// put in by its path from the root.
    func testLinkTextOpensThePickedNote() throws {
        let paths = ["Plan.md", "Sub/Current.md", "Sub/Plan.md", "Solo.md", "notes/Gamma.txt"]
        let index = NoteIndex(paths: paths)
        let plans = index.suggestions("Plan", limit: 10).filter { $0.name == "Plan" }
        let top = try XCTUnwrap(plans.first { $0.path == "Plan.md" })
        let sub = try XCTUnwrap(plans.first { $0.path == "Sub/Plan.md" })
        XCTAssertEqual(top.insert, "Plan", "what the shared index gives")
        // From Sub/, [[Plan]] is Sub/Plan.md: the root's note goes in as /Plan.
        XCTAssertEqual(WikiCompletionIOS.opened("Plan", from: "Sub", paths: index.paths), "Sub/Plan.md")
        XCTAssertEqual(WikiCompletionIOS.linkText(for: top, from: "Sub", paths: index.paths), "/Plan")
        XCTAssertEqual(WikiCompletionIOS.opened("/Plan", from: "Sub", paths: index.paths), "Plan.md")
        // The other row, and either from the root, keep the index's text.
        let subText = WikiCompletionIOS.linkText(for: sub, from: "Sub", paths: index.paths)
        XCTAssertEqual(subText, sub.insert)
        XCTAssertEqual(WikiCompletionIOS.opened(subText, from: "Sub", paths: index.paths), "Sub/Plan.md")
        XCTAssertEqual(WikiCompletionIOS.linkText(for: top, from: "", paths: index.paths), "Plan")
        XCTAssertEqual(WikiCompletionIOS.opened(sub.insert, from: "", paths: index.paths), "Sub/Plan.md")
        // A name with no twin is the name, from anywhere.
        let solo = try XCTUnwrap(index.suggestions("Solo", limit: 10).first)
        XCTAssertEqual(WikiCompletionIOS.linkText(for: solo, from: "Sub", paths: index.paths), "Solo")
        XCTAssertEqual(WikiCompletionIOS.opened("Solo", from: "Sub", paths: index.paths), "Solo.md")
        // Never out of the root.
        XCTAssertNil(WikiCompletionIOS.opened("../Plan", from: "Sub", paths: index.paths))
        XCTAssertNil(WikiCompletionIOS.opened("/Missing", from: "Sub", paths: index.paths))
    }

    /// Review round 1, must-fix 6: the list is never put under the keyboard.
    func testListFitsBetweenTheTopAndTheKeyboard() throws {
        let h: CGFloat = 36
        func frame(caretY: CGFloat, top: CGFloat = 0, bottom: CGFloat, rows: Int = 6) -> CGRect? {
            WikiCompletionIOS.frame(caret: CGRect(x: 40, y: caretY, width: 2, height: 20), top: top, bottom: bottom,
                                    hostWidth: 402, rows: rows, rowHeight: h)
        }
        // Room below: under the caret, all six rows.
        let under = try XCTUnwrap(frame(caretY: 100, bottom: 800))
        XCTAssertEqual(under.minY, 124)
        XCTAssertEqual(under.height, 6 * h + 8)
        // No room below, room above: above the caret.
        let over = try XCTUnwrap(frame(caretY: 500, bottom: 560))
        XCTAssertEqual(over.maxY, 496)
        XCTAssertEqual(over.height, 6 * h + 8)
        // Landscape with the keyboard up: neither side holds six rows. The
        // side with more room, shortened to whole rows, clear of both ends.
        let short = try XCTUnwrap(frame(caretY: 130, top: 40, bottom: 160))
        XCTAssertGreaterThanOrEqual(short.minY, 40)
        XCTAssertLessThanOrEqual(short.maxY, 130)
        XCTAssertEqual(short.height, 2 * h + 8)
        let low = try XCTUnwrap(frame(caretY: 50, top: 40, bottom: 170))
        XCTAssertEqual(low.minY, 74)
        XCTAssertLessThanOrEqual(low.maxY, 170)
        XCTAssertEqual(low.height, 2 * h + 8)
        // Not one row fits on either side: no list rather than one under the keyboard.
        XCTAssertNil(frame(caretY: 60, top: 40, bottom: 100))
        // Fewer rows need less.
        XCTAssertEqual(frame(caretY: 100, bottom: 800, rows: 2)?.height, 2 * h + 8)
        XCTAssertEqual(frame(caretY: 100, bottom: 800, rows: 0)?.height, h + 8)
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

    /// Waits for the listing and the latest ranking. The list is made as
    /// the `[[` is typed, so with none there is nothing to wait for.
    private func settle(_ e: EditorViewController) async {
        guard e.wikiCompletion != nil else {
            await Task.yield()
            return
        }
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
            // A clean document here: only the pick can mark it edited.
            e.document.updateChangeCount(.cleared)
            XCTAssertFalse(e.document.hasUnsavedChanges, "autoClose \(autoClose): clean before the pick")
            c.activate(0)
            XCTAssertEqual(e.textView.text, "Go to [[Beta]]\n", "autoClose \(autoClose): `]]` once")
            XCTAssertEqual(e.textView.selectedRange, NSRange(location: 14, length: 0))
            XCTAssertFalse(c.isActive)
            XCTAssertTrue(e.document.hasUnsavedChanges, "autoClose \(autoClose): the pick marks the document edited")
            // One undo step takes the pick back, leaving what was typed.
            e.textView.undoManager?.undo()
            XCTAssertEqual(e.textView.text, before)
        }
    }

    func testOpenPopupRepositionsWhenTheKeyboardFrameChangesWithoutScrolling() async throws {
        AppSettings.autoCloseBrackets = false
        let d = try vault()
        let e = try editor(d.appendingPathComponent("Links.md"), text: "Go to \n")
        e.textView.selectedRange = NSRange(location: 6, length: 0)
        e.textView.insertText("[[")
        await settle(e)
        let c = try XCTUnwrap(e.wikiCompletion)
        XCTAssertTrue(c.isShown)
        let initial = c.box.frame
        let offset = e.textView.contentOffset
        let window = try XCTUnwrap(e.view.window)
        let top = initial.midY
        let keyboard = CGRect(x: 0, y: top, width: e.view.bounds.width, height: e.view.bounds.maxY - top)
        XCTAssertTrue(initial.intersects(keyboard))
        let screenFrame = window.convert(e.view.convert(keyboard, to: window), to: window.screen.coordinateSpace)

        NotificationCenter.default.post(name: UIResponder.keyboardWillChangeFrameNotification, object: window.screen,
                                        userInfo: [UIResponder.keyboardFrameEndUserInfoKey: NSValue(cgRect: screenFrame),
                                                   UIResponder.keyboardAnimationDurationUserInfoKey: 0.0])

        XCTAssertEqual(e.textView.contentOffset, offset)
        XCTAssertTrue(c.isActive)
        if c.isShown {
            XCTAssertNotEqual(c.box.frame, initial)
            XCTAssertLessThanOrEqual(c.box.frame.maxY, top)
        }
    }

    func testOpenPopupKeepsShiftTabMappedToMarkdownOutdent() async throws {
        AppSettings.autoCloseBrackets = false
        let d = try vault()
        let text = "- Parent\n    - Child "
        let e = try editor(d.appendingPathComponent("Links.md"), text: text)
        e.textView.selectedRange = NSRange(location: text.utf16.count, length: 0)
        e.textView.insertText("[[")
        await settle(e)
        let c = try XCTUnwrap(e.wikiCompletion)
        XCTAssertTrue(c.wantsKeys)

        let commands = try XCTUnwrap(e.textView.keyCommands)
        let backtab = try XCTUnwrap(commands.first { $0.input == "\t" && $0.modifierFlags == .shift })
        XCTAssertEqual(NSStringFromSelector(try XCTUnwrap(backtab.action)), "backtab:")
        XCTAssertTrue(backtab.wantsPriorityOverSystemBehavior)
        let tab = try XCTUnwrap(commands.first { $0.input == "\t" && $0.modifierFlags.isEmpty })
        XCTAssertEqual(NSStringFromSelector(try XCTUnwrap(tab.action)), "completionTab")
    }

    /// astra-352: with "No matching notes" up, Esc put the keyboard away and left the list.
    func testEscapeClosesTheListWhenNoNoteMatches() async throws {
        let d = try vault()
        let e = try editor(d.appendingPathComponent("Links.md"), text: "Go to ")
        e.textView.selectedRange = NSRange(location: 6, length: 0)
        e.textView.insertText("[[")
        await settle(e)
        e.textView.insertText("zzqx")
        await settle(e)
        let c = try XCTUnwrap(e.wikiCompletion)
        XCTAssertTrue(c.isShown)
        XCTAssertTrue(c.shownNames.isEmpty)
        let commands = try XCTUnwrap(e.textView.keyCommands)
        let esc = try XCTUnwrap(commands.first { $0.input == UIKeyCommand.inputEscape })
        XCTAssertEqual(NSStringFromSelector(try XCTUnwrap(esc.action)), "completionDismiss")
        XCTAssertFalse(commands.contains { $0.input == "\r" }, "Return is the text's")
        c.key(.dismiss)
        XCTAssertFalse(c.isShown)
        XCTAssertFalse(e.textView.keyCommands?.contains { $0.input == UIKeyCommand.inputEscape } ?? false)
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

    /// Review round 1, must-fix 5: keys pressed before the list for what
    /// was just typed is in are kept for it. Return with no note to pick
    /// is the text's (a new line); ↓ then Return picks the second row.
    func testKeysPressedWhileRankingAreKept() async throws {
        AppSettings.autoCloseBrackets = false
        let d = try vault()
        let e = try editor(d.appendingPathComponent("Links.md"), text: "Go to \n")
        e.textView.selectedRange = NSRange(location: 6, length: 0)
        e.textView.insertText("[[")
        await settle(e)
        let c = try XCTUnwrap(e.wikiCompletion)
        XCTAssertTrue(c.isActive)
        e.textView.insertText("zzz")
        XCTAssertTrue(c.ranking, "the list for zzz is on its way")
        XCTAssertTrue(c.wantsKeys)
        c.key(.enter)
        XCTAssertEqual(e.textView.text, "Go to [[zzz\n", "held until the list is in")
        await settle(e)
        XCTAssertEqual(e.textView.text, "Go to [[zzz\n\n", "no note matched: Return made its new line")
        XCTAssertEqual(e.textView.selectedRange, NSRange(location: 12, length: 0))
        XCTAssertFalse(c.isActive)

        let f = try editor(d.appendingPathComponent("More.md"), text: "Go to \n")
        f.textView.selectedRange = NSRange(location: 6, length: 0)
        f.textView.insertText("[[")
        await settle(f)
        let l = try XCTUnwrap(f.wikiCompletion)
        let index = try XCTUnwrap(NoteLinksModel.listedNotes(root: d, document: f.document.fileURL)).index
        let expected = index.suggestions("a", limit: WikiCompletionIOS.maxRows)
        XCTAssertGreaterThan(expected.count, 1)
        f.textView.insertText("a")
        XCTAssertTrue(l.ranking)
        l.key(.down)
        l.key(.enter)
        XCTAssertEqual(f.textView.text, "Go to [[a\n", "held until the list is in")
        await settle(f)
        let second = expected[1]
        let target = second.path == "sub/Gamma.txt" ? "/sub/Gamma.txt" : second.insert
        XCTAssertEqual(f.textView.text, "Go to [[\(target)]]\n", "the second row: ↓ was kept")
        let link = try XCTUnwrap(f.wikiLink(at: 9))
        XCTAssertEqual(f.wikiNote(link)?.url.resolvingSymlinksInPath().path,
                       d.appendingPathComponent(second.path).resolvingSymlinksInPath().path)
        XCTAssertFalse(l.isActive)
    }

    /// Review round 1, must-fix 4, in the editor: from Sub/, the root's
    /// Plan goes in as the link that opens it, not the Plan beside this note.
    func testPickedRootNoteIsNotTheSameNameBesideThisOne() async throws {
        AppSettings.autoCloseBrackets = false
        let d = try folder()
        try FileManager.default.createDirectory(at: d.appendingPathComponent("Sub"), withIntermediateDirectories: true)
        try Data("# Plan\n".utf8).write(to: d.appendingPathComponent("Plan.md"))
        try Data("# Sub plan\n".utf8).write(to: d.appendingPathComponent("Sub/Plan.md"))
        let grants = try testGrants()
        XCTAssertTrue(grants.add(d))
        let e = try editor(d.appendingPathComponent("Sub/Current.md"), text: "Go to \n")
        e.folderGrants = grants
        e.textView.selectedRange = NSRange(location: 6, length: 0)
        e.textView.insertText("[[")
        await settle(e)
        e.textView.insertText("Plan")
        await settle(e)
        let c = try XCTUnwrap(e.wikiCompletion)
        XCTAssertEqual(c.folder, "Sub")
        let row = try XCTUnwrap(c.rows.firstIndex { $0.path == "Plan.md" }, "\(c.rows.map(\.path))")
        c.activate(row)
        XCTAssertEqual(e.textView.text, "Go to [[/Plan]]\n")
        let link = try XCTUnwrap(e.wikiLink(at: 9))
        XCTAssertEqual(e.wikiNote(link)?.url.resolvingSymlinksInPath().path,
                       d.appendingPathComponent("Plan.md").resolvingSymlinksInPath().path, "Open “Note” takes it to the picked note")
    }

    func testPickedPlainTextNoteOpensTheExactFile() async throws {
        AppSettings.autoCloseBrackets = false
        let d = try vault()
        let gamma = d.appendingPathComponent("sub/Gamma.txt")
        let e = try editor(d.appendingPathComponent("Links.md"), text: "Go to \n")
        e.textView.selectedRange = NSRange(location: 6, length: 0)
        e.textView.insertText("[[")
        e.textView.insertText("Gam")
        await settle(e)
        let c = try XCTUnwrap(e.wikiCompletion)
        let row = try XCTUnwrap(c.rows.firstIndex { $0.path == "sub/Gamma.txt" })
        c.activate(row)
        XCTAssertEqual(e.textView.text, "Go to [[/sub/Gamma.txt]]\n")
        let link = try XCTUnwrap(e.wikiLink(at: 9))
        let note = try XCTUnwrap(e.wikiNote(link))
        XCTAssertEqual(note.url.resolvingSymlinksInPath().path, gamma.resolvingSymlinksInPath().path)
        XCTAssertEqual(note.id, Beneath.FileID(path: gamma.path, followLast: false))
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
