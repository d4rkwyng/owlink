import AppKit
import CedricCore

/// CEDRIC_CHECK=aliasreveal: a Finder alias in the folder sidebar, through
/// the real open path (AppDelegate.openFromFolder -> FolderAliasOpen ->
/// FolderSidebar.revealFolder -> FolderRevealWalk), on real alias files
/// (bookmark data written with .suitableForBookmarkFile; each is checked to
/// be an alias file before it is used). The Finder reveal and the dead-alias
/// alert are captured through FolderAliasSink (nil in the app).
///
///   (a) alias to a folder whose parent row is collapsed: the target row
///       ends selected, no Finder fallback;
///   (b) the same with a filter active that leaves the target out: the
///       filter is cleared, the target row is selected, no fallback;
///   (c) alias to a folder under a hidden ancestor (Show Hidden off): the
///       Finder fallback fires exactly once, no row is selected;
///   (d) alias to a file: the file opens (the tab's URL is the target);
///   (e) dead alias (target deleted): the dead-alias alert, nothing opened.
///
/// Snapshots go to CEDRIC_CHECK_OUT.
@MainActor
extension DevChecks {
    static func aliasRevealCheck(_ name: String, _ app: AppDelegate) -> Bool {
        guard name == "aliasreveal" else { return false }
        runAliasRevealCheck(app)
        return true
    }

    @MainActor
    private final class Seen {
        var reveals: [URL] = []
        var alerts: [String] = []
    }

    private static func runAliasRevealCheck(_ app: AppDelegate) {
        let fm = FileManager.default
        let base = dir.resolvingSymlinksInPath()
        let proj = base.appendingPathComponent("aliasproj", isDirectory: true)
        let seen = Seen()
        func real(_ u: URL) -> String { u.resolvingSymlinksInPath().path }
        func mkdir(_ rel: String) -> URL {
            let u = proj.appendingPathComponent(rel, isDirectory: true)
            try? fm.createDirectory(at: u, withIntermediateDirectories: true)
            return u
        }
        func makeAlias(_ name: String, to target: URL) -> URL {
            let at = proj.appendingPathComponent(name)
            do {
                let data = try target.bookmarkData(options: .suitableForBookmarkFile, includingResourceValuesForKeys: nil, relativeTo: nil)
                try URL.writeBookmarkData(data, to: at)
            } catch { expect(false, "make alias \(name)", "\(error)") }
            let isAlias = (try? at.resourceValues(forKeys: [.isAliasFileKey]))?.isAliasFile
            expect(isAlias == true, "\(name) is a real Finder alias file", "\(String(describing: isAlias))")
            return at
        }

        _ = write("aliasproj/pa/note-a.txt", "keeps pa a folder with two children\n")
        let targetA = mkdir("pa/dest-a")
        _ = write("aliasproj/pa/dest-a/inside.txt", "inside a\n")
        _ = write("aliasproj/pb/note-b.txt", "keeps pb a folder with two children\n")
        let targetB = mkdir("pb/dest-b")
        _ = write("aliasproj/pb/dest-b/inside.txt", "inside b\n")
        let targetC = mkdir(".hid/dest-c")
        _ = write("aliasproj/.hid/dest-c/inside.txt", "inside c\n")
        _ = write("aliasproj/.hid/other.txt", "other\n")
        let targetD = write("aliasproj/files/target-d.txt", "the target file's bytes\n")
        _ = write("aliasproj/files/other-d.txt", "another\n")
        let targetE = write("aliasproj/files/target-e.txt", "about to be deleted\n")
        let aliasA = makeAlias("ali-a", to: targetA)
        let aliasB = makeAlias("ali-b", to: targetB)
        let aliasC = makeAlias("ali-c", to: targetC)
        let aliasD = makeAlias("ali-d", to: targetD)
        let aliasE = makeAlias("ali-e", to: targetE)
        try? fm.removeItem(at: targetE)

        var s: FolderSidebar { FolderSidebar.shared! }
        func node(_ rel: String) -> FolderNode? { FolderSidebar.shared?.shownRoot.descendant(rel) }
        func selectedPath() -> String { s.selectedNode.map { real($0.url) } ?? "-" }
        func pause(_ seconds: Double) -> Step { { next in DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { next() } } }
        func tabCount() -> Int { app.tabs.count }
        var outsideTab: EditorWindowController? { app.tabs.first { $0.doc.fileURL.map(real) == real(outsideURL) } }
        func resetState() -> Step {
            let stepSync: Step = sync {
                s.filterField.stringValue = ""
                s.filterChanged(nil)
                for t in app.tabs where t.doc.fileURL.map(real) != real(outsideURL) { t.window?.close() }
                s.outline.deselectAll(nil)
            }
            return { next in stepSync { next() } }
        }
        var tabsBefore = 0
        func begin() {
            seen.reveals = []
            seen.alerts = []
            s.outline.deselectAll(nil)
            tabsBefore = tabCount()
        }
        func openAlias(_ rel: String, _ caseName: String) {
            guard let n = node(rel) else { expect(false, "\(caseName) the alias row \(rel) is listed"); return }
            expect(n.entry.isAlias, "\(caseName) the sidebar row is flagged as an alias", rel)
            app.openFromFolder(n)
        }

        let outsideURL = write("outside.txt", "a single file\n")
        let outside = app.open(outsideURL)
        sized(outside)
        var openedD: EditorWindowController?

        run([
            sync {
                FolderAliasSink.finderReveal = { seen.reveals.append($0) }
                FolderAliasSink.deadAlert = { seen.alerts.append($0) }
                app.openFolder(proj)
            },
            waitFor("the folder is listed") { FolderSidebar.shared?.root.isLoaded == true && s.outline.numberOfRows >= 5 },
            sync {
                expect(!s.showHidden, "Show Hidden is off")
                expect(node(".hid") == nil, "the hidden folder is not listed")
                expect(node("pa").map { !s.outline.isItemExpanded($0.compactHead) } == true, "(a) the parent row pa is collapsed")
                begin()
                openAlias("ali-a", "(a)")
            },
            waitFor("(a) the target row is selected", 10) { selectedPath() == real(targetA) },
            pause(1),
            sync {
                expect(selectedPath() == real(targetA), "(a) the target row ends selected", selectedPath())
                expect(node("pa").map { s.outline.isItemExpanded($0.compactHead) } == true, "(a) the collapsed parent was expanded")
                expect(seen.reveals.isEmpty, "(a) no Finder fallback", "\(seen.reveals)")
                expect(seen.alerts.isEmpty, "(a) no alert", "\(seen.alerts)")
                expect(tabCount() == tabsBefore, "(a) nothing was opened", "\(tabsBefore) -> \(tabCount())")
            },
            snapshot("aliasreveal-a.png"),

            resetState(),
            waitFor("reset: filter cleared, only the outside tab left", 10) { s.filterResult == nil && app.tabs.count == 1 },
            pause(1),
            // (b) a filter that leaves the target out.
            sync {
                s.filterField.stringValue = "ali-b"
                s.filterChanged(nil)
            },
            waitFor("(b) the filter shows the alias only") { s.filterResult != nil && s.shownRoot.descendant("ali-b") != nil },
            sync {
                expect(s.filterResult != nil && s.filterQuery == "ali-b", "(b) a filter is active", "\(s.filterQuery ?? "-")")
                expect(s.shownRoot.descendant("pb/dest-b") == nil, "(b) the target is filtered out")
                begin()
                openAlias("ali-b", "(b)")
            },
            waitFor("(b) the target row is selected", 10) { s.filterResult == nil && selectedPath() == real(targetB) },
            pause(1),
            sync {
                expect(s.filterResult == nil && s.filterQuery == nil, "(b) the filter is cleared", "\(s.filterQuery ?? "-")")
                expect(selectedPath() == real(targetB), "(b) the target row ends selected", selectedPath())
                expect(seen.reveals.isEmpty, "(b) no Finder fallback", "\(seen.reveals)")
                expect(seen.alerts.isEmpty, "(b) no alert", "\(seen.alerts)")
                expect(tabCount() == tabsBefore, "(b) nothing was opened", "\(tabsBefore) -> \(tabCount())")
            },
            snapshot("aliasreveal-b.png"),

            resetState(),
            waitFor("reset: filter cleared, only the outside tab left", 10) { s.filterResult == nil && app.tabs.count == 1 },
            pause(1),
            // (c) a hidden ancestor: the tree cannot show it, the Finder does.
            sync {
                begin()
                expect(!s.showHidden && node(".hid") == nil, "(c) .hid is not listed (Show Hidden off)")
                openAlias("ali-c", "(c)")
            },
            waitFor("(c) the Finder fallback fires", 10) { !seen.reveals.isEmpty },
            pause(1.5),
            sync {
                expect(seen.reveals.count == 1, "(c) the Finder fallback fires exactly once", "\(seen.reveals.count)")
                expect(seen.reveals.first.map(real) == real(targetC), "(c) it reveals the alias's target", seen.reveals.first?.path ?? "-")
                expect(s.outline.selectedRow == -1, "(c) no row is selected", "\(s.outline.selectedRow)")
                expect(seen.alerts.isEmpty, "(c) no alert", "\(seen.alerts)")
                expect(tabCount() == tabsBefore, "(c) nothing was opened", "\(tabsBefore) -> \(tabCount())")
            },
            snapshot("aliasreveal-c.png"),

            resetState(),
            waitFor("reset: filter cleared, only the outside tab left", 10) { s.filterResult == nil && app.tabs.count == 1 },
            pause(1),
            // (d) an alias to a file opens the file.
            sync {
                begin()
                openAlias("ali-d", "(d)")
            },
            waitFor("(d) a tab opens on the target file", 10) {
                app.tabs.contains { $0.doc.fileURL.map(real) == real(targetD) }
            },
            sync {
                openedD = app.tabs.first { $0.doc.fileURL.map(real) == real(targetD) }
                expect(openedD != nil, "(d) the opened document's URL is the target", app.tabs.map { $0.doc.fileURL?.path ?? "-" }.joined(separator: ", "))
                expect(!app.tabs.contains { $0.doc.fileURL.map(real) == real(aliasD) }, "(d) the alias file itself is not opened")
                expect(openedD?.textView.string == "the target file's bytes\n", "(d) the tab shows the target's text, not the bookmark bytes", openedD?.textView.string ?? "-")
                expect(seen.reveals.isEmpty, "(d) no Finder fallback", "\(seen.reveals)")
                expect(seen.alerts.isEmpty, "(d) no alert", "\(seen.alerts)")
            },
            snapshot("aliasreveal-d.png"),

            resetState(),
            waitFor("reset: filter cleared, only the outside tab left", 10) { s.filterResult == nil && app.tabs.count == 1 },
            pause(1),
            // (e) a dead alias: the alert, nothing opened.
            sync {
                begin()
                expect(!fm.fileExists(atPath: targetE.path), "(e) the target is gone")
                expect(fm.fileExists(atPath: aliasE.path), "(e) the alias file is still there")
                openAlias("ali-e", "(e)")
            },
            waitFor("(e) the dead-alias alert is shown", 10) { !seen.alerts.isEmpty },
            pause(1),
            sync {
                expect(seen.alerts.count == 1, "(e) exactly one alert", "\(seen.alerts)")
                expect(seen.alerts.first?.contains("“ali-e”") == true, "(e) the alert names the alias", seen.alerts.first ?? "-")
                expect(tabCount() == tabsBefore, "(e) nothing was opened", "\(tabsBefore) -> \(tabCount())")
                expect(seen.reveals.isEmpty, "(e) no Finder fallback", "\(seen.reveals)")
            },

            resetState(),
            waitFor("reset: filter cleared, only the outside tab left", 10) { s.filterResult == nil && app.tabs.count == 1 },
            // (f) the same alias to a file, through Open Quickly.
            sync {
                begin()
                if let tab = outsideTab { focus(tab) }
                key("o", [.command, .option])
            },
            waitFor("(f) Open Quickly lists the folder's files", 10) { s.quickOpenFiles.matcher != nil },
            sync {
                guard let palette = CommandPalette.shared, palette.isOpen else { expect(false, "(f) the palette is open"); return }
                for (c, code) in [("a", 0), ("l", 37), ("i", 34), ("-", 27), ("d", 2)] as [(String, UInt16)] { TypingCheck.key(palette.panel, c, keyCode: code) }
                expect(palette.shownTitles.first == "ali-d", "(f) the alias is the first match", "\(palette.shownTitles)")
                TypingCheck.key(palette.panel, "\r", keyCode: 36)
            },
            waitFor("(f) a tab opens on the target file", 10) { app.tabs.contains { $0.doc.fileURL.map(real) == real(targetD) } },
            sync {
                expect(!app.tabs.contains { $0.doc.fileURL.map(real) == real(aliasD) }, "(f) the alias file itself is not opened")
                expect(seen.reveals.isEmpty && seen.alerts.isEmpty, "(f) no Finder fallback and no alert")
                FolderAliasSink.finderReveal = nil
                FolderAliasSink.deadAlert = nil
            },
        ])
    }
}
