import Foundation
import Testing
@testable import CedricCore

private func e(_ name: String, dir: Bool = false, hidden: Bool = false) -> FolderEntry {
    FolderEntry(name: name, isDirectory: dir, isHidden: hidden)
}

private func makeTree(_ files: [String], dirs: [String] = []) throws -> URL {
    let root = tempDir()
    let fm = FileManager.default
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    for d in dirs { try fm.createDirectory(at: root.appendingPathComponent(d), withIntermediateDirectories: true) }
    for f in files {
        let u = root.appendingPathComponent(f)
        try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(f.utf8).write(to: u)
    }
    return root
}

@Suite struct FolderTreeTests {
    @Test func explorerCreateAndRenameNeverOverwrite() throws {
        let root = try makeTree(["existing.txt"])
        defer { try? FileManager.default.removeItem(at: root) }
        let created = try FolderActions.create(in: root, name: "new.txt", directory: false)
        #expect(FileManager.default.fileExists(atPath: created.path))
        #expect(throws: (any Error).self) { try FolderActions.create(in: root, name: "existing.txt", directory: false) }
        #expect(throws: (any Error).self) { try FolderActions.create(in: root, name: "existing.txt", directory: true) }
        #expect(throws: (any Error).self) { try FolderActions.rename(created, name: "existing.txt") }
        #expect(try String(contentsOf: root.appendingPathComponent("existing.txt"), encoding: .utf8) == "existing.txt")
        #expect(FileManager.default.fileExists(atPath: created.path))
        let folder = try FolderActions.create(in: root, name: "folder", directory: true)
        #expect(try FolderActions.rename(folder, name: "renamed").lastPathComponent == "renamed")
        for invalid in ["", ".", "..", "a/b", "a\0b"] {
            #expect(throws: (any Error).self) { try FolderActions.create(in: root, name: invalid, directory: false) }
        }
    }

    /// Astra review finding 4: a note made from a missing wiki link stays
    /// in the open folder even when its parent is a symbolic link out.
    @Test func aNewNoteNeverLandsOutsideTheOpenFolder() throws {
        let fm = FileManager.default
        let base = tempDir()
        let vault = base.appendingPathComponent("vault"), outside = base.appendingPathComponent("outside")
        try fm.createDirectory(at: vault.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        try fm.createSymbolicLink(at: vault.appendingPathComponent("out"), withDestinationURL: outside)
        try fm.createSymbolicLink(atPath: vault.appendingPathComponent("alias").path, withDestinationPath: "sub")
        #expect(throws: (any Error).self) {
            try FolderActions.createFile(named: "Escape.md", in: vault.appendingPathComponent("out"), within: vault)
        }
        #expect(((try? fm.contentsOfDirectory(atPath: outside.path)) ?? ["?"]).isEmpty, "the outside folder is untouched")
        // Inside: the root, a subfolder, and a link to a subfolder of the vault.
        let a = try FolderActions.createFile(named: "A.md", in: vault, within: vault)
        #expect(fm.fileExists(atPath: a.path))
        _ = try FolderActions.createFile(named: "B.md", in: vault.appendingPathComponent("sub"), within: vault)
        _ = try FolderActions.createFile(named: "C.md", in: vault.appendingPathComponent("alias"), within: vault)
        #expect(fm.fileExists(atPath: vault.appendingPathComponent("sub/B.md").path) && fm.fileExists(atPath: vault.appendingPathComponent("sub/C.md").path))
        // Never replaces, and a link of the note's name is not followed.
        try Data("keep".utf8).write(to: vault.appendingPathComponent("Keep.md"))
        #expect(throws: (any Error).self) { try FolderActions.createFile(named: "Keep.md", in: vault, within: vault) }
        #expect(fm.contents(atPath: vault.appendingPathComponent("Keep.md").path) == Data("keep".utf8))
        try fm.createSymbolicLink(at: vault.appendingPathComponent("Dangling.md"), withDestinationURL: outside.appendingPathComponent("made.md"))
        #expect(throws: (any Error).self) { try FolderActions.createFile(named: "Dangling.md", in: vault, within: vault) }
        #expect(!fm.fileExists(atPath: outside.appendingPathComponent("made.md").path), "a dangling link isn't followed")
        // Root given through a link (the sidebar's real root and its path may differ).
        let rootLink = base.appendingPathComponent("vault-link")
        try fm.createSymbolicLink(at: rootLink, withDestinationURL: vault)
        _ = try FolderActions.createFile(named: "D.md", in: rootLink, within: vault)
        #expect(fm.fileExists(atPath: vault.appendingPathComponent("D.md").path))
    }

    /// The open folder replaced at its path between opening it and
    /// confirming a new note: the note goes in the folder that was opened,
    /// and its URL (now another folder's) is refused, not opened.
    @Test func aNewNoteGoesInTheFolderThatWasOpenedEvenIfItsPathIsReplaced() throws {
        let fm = FileManager.default
        let base = tempDir()
        let vault = base.appendingPathComponent("vault"), moved = base.appendingPathComponent("vault-moved")
        try fm.createDirectory(at: vault.appendingPathComponent("sub"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        let pinned = try FolderRoot(vault)
        let made = try pinned.createFile(["sub", "First.md"])
        #expect(made.path == vault.appendingPathComponent("sub/First.md").path && fm.fileExists(atPath: made.path))
        // Replaced: the old folder moved away, a new one (with the same subfolder) at its path.
        try fm.moveItem(at: vault, to: moved)
        try fm.createDirectory(at: vault.appendingPathComponent("sub"), withIntermediateDirectories: true)
        #expect(throws: (any Error).self) { try pinned.createFile(["sub", "Second.md"]) }
        #expect(fm.fileExists(atPath: moved.appendingPathComponent("sub/Second.md").path), "made in the folder that was opened")
        #expect(((try? fm.contentsOfDirectory(atPath: vault.appendingPathComponent("sub").path)) ?? ["?"]).isEmpty,
                "nothing made in the folder now at the path")
        // A link swapped in for the root's path leads nowhere new either.
        try fm.removeItem(at: vault)
        try fm.createSymbolicLink(at: vault, withDestinationURL: base.appendingPathComponent("elsewhere"))
        #expect(throws: (any Error).self) { try pinned.createFile(["Third.md"]) }
        #expect(!fm.fileExists(atPath: base.appendingPathComponent("elsewhere").path))
    }

    /// Where the kernel can't keep a lookup beneath a folder, a note in a
    /// subfolder is refused (Astra batch 3, must-fix 2), and so is any path
    /// through a symbolic link to a folder, even one inside (fails closed).
    @Test func theComponentWalkRefusesEveryFolderLink() throws {
        let fm = FileManager.default
        let base = tempDir()
        let vault = base.appendingPathComponent("vault"), outside = base.appendingPathComponent("outside")
        try fm.createDirectory(at: vault.appendingPathComponent("sub/deeper"), withIntermediateDirectories: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        try fm.createSymbolicLink(at: vault.appendingPathComponent("out"), withDestinationURL: outside)
        try fm.createSymbolicLink(atPath: vault.appendingPathComponent("alias").path, withDestinationPath: "sub")
        let pinned = try FolderRoot(vault)
        #expect(throws: (any Error).self) { try pinned.createFile(["sub", "deeper", "A.md"], walk: true) }
        #expect(!fm.fileExists(atPath: vault.appendingPathComponent("sub/deeper/A.md").path), "no nested note without the kernel's check")
        #expect(throws: (any Error).self) { try pinned.createFile(["out", "B.md"], walk: true) }
        #expect(throws: (any Error).self) { try pinned.createFile(["alias", "C.md"], walk: true) }
        #expect(throws: (any Error).self) { try pinned.createFile(["sub", "deeper", "A.md"], walk: true) }
        for bad in [[], ["..", "D.md"], ["sub/deeper", "E.md"], [""], ["."]] as [[String]] {
            #expect(throws: (any Error).self, "\(bad)") { try pinned.createFile(bad, walk: true) }
            #expect(throws: (any Error).self, "\(bad)") { try pinned.createFile(bad, walk: false) }
        }
        #expect(((try? fm.contentsOfDirectory(atPath: outside.path)) ?? ["?"]).isEmpty, "the outside folder is untouched")
        #expect(!fm.fileExists(atPath: vault.appendingPathComponent("sub/C.md").path) && !fm.fileExists(atPath: base.appendingPathComponent("D.md").path))
        #expect(!fm.fileExists(atPath: vault.appendingPathComponent("sub/deeper/E.md").path), "a slash inside a name isn't a path")
    }

    /// Names are checked as the bytes the kernel sees (Astra batch 4 A,
    /// batch 5 must-fix 1): a slash followed by a combining mark is one
    /// Swift character, so a text search misses it, but Darwin still splits
    /// the name there.
    static let slashNames = ["a/\u{301}b", "sub/\u{301}N.md", "/\u{301}", "\u{301}/", "a/\u{301}", "/\u{301}a",
                             "a/\u{301}\u{302}b", "./\u{301}", "../\u{301}", "a\u{301}/b"]
    static let nulNames = ["a\0b", "a\0\u{301}b", "\0", "\0\u{301}", ".\0", "N.md\0"]
    static let dotNames = ["", ".", "..", "./", "../", "/.", "/..", "/"]

    @Test func aNameIsOneComponentByItsBytes() {
        for bad in Self.slashNames + Self.nulNames + Self.dotNames {
            #expect(!Beneath.isName(bad), "\(Array(bad.unicodeScalars))")
            #expect(throws: (any Error).self, "\(Array(bad.unicodeScalars))") {
                try FolderActions.destination(in: URL(fileURLWithPath: "/tmp"), name: bad)
            }
        }
        // Not `.` or `..` by their bytes: ordinary names.
        for good in ["N.md", ".\u{301}", "..\u{301}", "...", ".hidden", "\u{2024}", "\u{2025}", "a\u{301}b", "e\u{301}.md", "\u{FF0F}"] {
            #expect(Beneath.isName(good), "\(Array(good.unicodeScalars))")
            #expect(throws: Never.self, "\(Array(good.unicodeScalars))") {
                _ = try FolderActions.destination(in: URL(fileURLWithPath: "/tmp"), name: good)
            }
        }
    }

    /// A wiki note whose name holds a slash (even one followed by a
    /// combining mark), a NUL, or is `.` or `..` is refused as a bad name
    /// before anything is opened, on both lookup paths, and nothing is made.
    @Test func aWikiNoteNamedWithASeparatorIsRefusedBeforeAnyOpen() throws {
        let fm = FileManager.default
        let base = tempDir()
        let vault = base.appendingPathComponent("vault")
        // `a` and `sub` exist, so a name the kernel split would land in them.
        try fm.createDirectory(at: vault.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try fm.createDirectory(at: vault.appendingPathComponent("a"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        let before = listing(vault)
        let pinned = try FolderRoot(vault)
        var cases: [[String]] = []
        for name in Self.slashNames + Self.nulNames + Self.dotNames {
            cases += [[name], ["sub", name], [name, "N.md"]]
        }
        for walk in [true, false] {
            for components in cases {
                do {
                    _ = try pinned.createFile(components, walk: walk)
                    Issue.record("walk \(walk): \(components.map { Array($0.unicodeScalars) }) was created")
                } catch let error as NSError {
                    #expect(error.domain == NSCocoaErrorDomain && error.code == NSFileWriteInvalidFileNameError,
                            "walk \(walk): \(components.map { Array($0.unicodeScalars) }): \(error)")
                }
            }
            for name in Self.slashNames + Self.nulNames + Self.dotNames {
                #expect(throws: (any Error).self, "\(Array(name.unicodeScalars))") {
                    try FolderActions.createFile(named: name, in: vault, within: vault, walk: walk)
                }
            }
        }
        #expect(listing(vault) == before, "nothing made on disk")
        #expect(((try? fm.contentsOfDirectory(atPath: base.path)) ?? ["?"]) == ["vault"], "nothing made beside the folder")
    }

    /// Everything beneath `dir`, as relative paths (links not followed).
    private func listing(_ dir: URL) -> [String] {
        (FileManager.default.subpaths(atPath: dir.path) ?? ["?"]).sorted()
    }

    /// The fallback (forced here): a note directly in the open folder is
    /// made, one name, exclusively, never through a link.
    @Test func theFallbackMakesANoteDirectlyInTheOpenFolder() throws {
        let fm = FileManager.default
        let base = tempDir()
        let vault = base.appendingPathComponent("vault"), outside = base.appendingPathComponent("outside")
        try fm.createDirectory(at: vault, withIntermediateDirectories: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        try fm.createSymbolicLink(at: vault.appendingPathComponent("Link.md"), withDestinationURL: outside.appendingPathComponent("Link.md"))
        let pinned = try FolderRoot(vault)
        let made = try pinned.createFile(["Root.md"], walk: true)
        #expect(made.path == vault.appendingPathComponent("Root.md").path)
        #expect(((try? fm.attributesOfItem(atPath: made.path)[.size]) as? Int) == 0, "a new empty note")
        let viaPaths = try FolderActions.createFile(named: "Other.md", in: vault, within: vault, walk: true)
        #expect(viaPaths.path == vault.appendingPathComponent("Other.md").path && fm.fileExists(atPath: viaPaths.path))
        #expect(throws: (any Error).self) { try pinned.createFile(["Root.md"], walk: true) }
        #expect(throws: (any Error).self) { try pinned.createFile(["Link.md"], walk: true) }
        #expect(((try? fm.contentsOfDirectory(atPath: outside.path)) ?? ["?"]).isEmpty, "the link isn't followed")
    }

    /// The fallback (forced here) refuses a note in a subfolder before
    /// anything is made: no folder, no file, and the error says why.
    @Test func theFallbackRefusesANestedNoteBeforeMakingAnything() throws {
        let fm = FileManager.default
        let base = tempDir()
        let vault = base.appendingPathComponent("vault")
        try fm.createDirectory(at: vault.appendingPathComponent("sub/deeper"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        let before = listing(vault)
        let pinned = try FolderRoot(vault)
        for components in [["sub", "N.md"], ["sub", "deeper", "N.md"], ["missing", "N.md"], ["missing", "more", "N.md"]] {
            do {
                _ = try pinned.createFile(components, walk: true)
                Issue.record("\(components) was created")
            } catch let error as NSError {
                #expect(error.domain == NSCocoaErrorDomain && error.code == NSFeatureUnsupportedError, "\(components): \(error)")
                #expect(error.localizedDescription.contains("subfolder"), "\(error.localizedDescription)")
            }
        }
        #expect(throws: (any Error).self) {
            try FolderActions.createFile(named: "P.md", in: vault.appendingPathComponent("sub"), within: vault, walk: true)
        }
        #expect(listing(vault) == before, "nothing made on disk")
    }

    /// Where the kernel enforces beneath lookups, nested notes are made as
    /// before: a link that stays inside is followed, one that leads out fails.
    @Test(.enabled(if: Beneath.kernelEnforced)) func theKernelPathStillMakesNestedNotes() throws {
        let fm = FileManager.default
        let base = tempDir()
        let vault = base.appendingPathComponent("vault"), outside = base.appendingPathComponent("outside")
        try fm.createDirectory(at: vault.appendingPathComponent("sub/deeper"), withIntermediateDirectories: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        try fm.createSymbolicLink(at: vault.appendingPathComponent("out"), withDestinationURL: outside)
        try fm.createSymbolicLink(atPath: vault.appendingPathComponent("alias").path, withDestinationPath: "sub")
        let pinned = try FolderRoot(vault)
        let a = try pinned.createFile(["sub", "deeper", "A.md"], walk: false)
        #expect(a.path == vault.appendingPathComponent("sub/deeper/A.md").path && fm.fileExists(atPath: a.path))
        _ = try pinned.createFile(["sub", "B.md"])
        #expect(fm.fileExists(atPath: vault.appendingPathComponent("sub/B.md").path), "the default here is the kernel path")
        _ = try pinned.createFile(["alias", "C.md"], walk: false)
        #expect(fm.fileExists(atPath: vault.appendingPathComponent("sub/C.md").path), "a link that stays inside is followed")
        #expect(throws: (any Error).self) { try pinned.createFile(["out", "D.md"], walk: false) }
        #expect(((try? fm.contentsOfDirectory(atPath: outside.path)) ?? ["?"]).isEmpty, "the outside folder is untouched")
    }

    /// astra-222: after a case-only rename in Finder the tab has the old spelling and the sidebar the new one.
    @Test func aTabWithAnotherSpellingFollowsARename() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("owlink-case-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let sensitive = try dir.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames
        func at(_ p: String) -> URL { dir.appendingPathComponent(p) }
        let file = FolderActions.movedURL(at("notes.txt"), from: at("Notes.txt"), to: at("Plan.txt"), directory: false)
        let inside = FolderActions.movedURL(at("docs/a/Note.md"), from: at("Docs"), to: at("Texts"), directory: true)
        if sensitive == false {
            #expect(file == at("Plan.txt"))
            #expect(inside?.path == at("Texts/a/Note.md").path, "names below the folder keep their spelling")
        } else {
            #expect(file == nil && inside == nil, "two different files there")
        }
        // GUARD: another name is another file.
        #expect(FolderActions.movedURL(at("notes2.txt"), from: at("Notes.txt"), to: at("Plan.txt"), directory: false) == nil)
        #expect(FolderActions.movedURL(at("docs2/a.md"), from: at("Docs"), to: at("Texts"), directory: true) == nil)
    }

    @Test func explorerMovesOnlyTheRenamedPathAndDescendants() {
        let old = URL(fileURLWithPath: "/p/dir")
        let new = URL(fileURLWithPath: "/p/new")
        #expect(FolderActions.movedURL(old, from: old, to: new, directory: false) == new)
        #expect(FolderActions.movedURL(URL(fileURLWithPath: "/p/dir/a.txt"), from: old, to: new, directory: true)?.path == "/p/new/a.txt")
        #expect(FolderActions.movedURL(URL(fileURLWithPath: "/p/dir/a.txt"), from: old, to: new, directory: false) == nil)
        #expect(FolderActions.movedURL(URL(fileURLWithPath: "/p/dir2/a.txt"), from: old, to: new, directory: true) == nil)
    }

    @Test func renameSelectionExcludesOnlyTheLastFileExtension() {
        func length(_ name: String, _ directory: Bool = false) -> Int {
            FolderActions.renameSelection(name: name, isDirectory: directory).length
        }
        #expect(length("file.txt") == 4)
        #expect(length("file.tar.gz") == 8)
        #expect(length("folder.txt", true) == 10)
        #expect(length("file") == 4)
        #expect(length(".gitignore") == 10)
        #expect(length(".env") == 4)
        #expect(length(".env.local") == 4)
        #expect(length("café.md") == 4)
        #expect(length("") == 0)
    }

    @Test func textNamedPDFKeepsItsSessionKind() throws {
        let tab = SessionTab(path: "/p/empty.pdf", explicitText: true)
        let saved = try JSONEncoder().encode(tab)
        #expect(try JSONDecoder().decode(SessionTab.self, from: saved).explicitText == true)
        let old = try JSONEncoder().encode(SessionTab(path: "/p/old.pdf"))
        #expect(try JSONDecoder().decode(SessionTab.self, from: old).explicitText == nil)
    }

    /// Before 0.7.6 a .3mf opened as a binary in a text tab. Restored as
    /// that, the tab kept its file out of the 3D viewer for good.
    @Test func binaryTabsFromBeforeAViewerMoveToIt() throws {
        let old = SessionTab(path: "/p/stand.3mf")
        let moved = try #require(old.movedToViewer(looksBinary: true, kind: { .model }))
        #expect(moved.model != nil && moved.isViewer && moved.id == old.id && moved.path == old.path)
        #expect(old.movedToViewer(looksBinary: true, kind: { .archive })?.archive != nil)
        #expect(old.movedToViewer(looksBinary: true, kind: { .media })?.media != nil)
        // Left alone: a binary with no viewer, a text STL opened as text,
        // unsaved text, and a tab that is text on purpose.
        #expect(old.movedToViewer(looksBinary: true, kind: { .text }) == nil)
        #expect(old.movedToViewer(looksBinary: false, kind: { .model }) == nil)
        #expect(SessionTab(path: "/p/stand.3mf", hasBuffer: true).movedToViewer(looksBinary: true, kind: { .model }) == nil)
        #expect(SessionTab(path: "/p/stand.3mf", explicitText: true).movedToViewer(looksBinary: true, kind: { .model }) == nil)
    }

    @Test func foldersFirstThenFinderOrder() {
        let sorted = FolderTree.sorted([e("b.txt"), e("file10.txt"), e("Zed", dir: true), e("file2.txt"), e("alpha", dir: true), e("A.txt")])
        #expect(sorted.map(\.name) == ["alpha", "Zed", "A.txt", "b.txt", "file2.txt", "file10.txt"])
    }

    @Test func hiddenFilter() {
        let all = [e(".git", dir: true, hidden: true), e(".DS_Store", hidden: true), e(".env", hidden: true), e(".other", hidden: true), e("src", dir: true), e("a.txt")]
        #expect(FolderTree.filter(all, showHidden: false).map(\.name) == ["src", "a.txt"])
        // .git and .DS_Store never show, hidden files on or off.
        #expect(FolderTree.filter(all, showHidden: true).map(\.name) == [".env", ".other", "src", "a.txt"])
        #expect(FolderTree.filter(all, showHidden: false, revealed: [".env", ".git"]).map(\.name) == [".env", "src", "a.txt"])
    }

    @Test func listsOneLevelFilteredAndSorted() throws {
        let root = try makeTree([".git/HEAD", ".DS_Store", ".env", ".hidden", "src/deep/x.swift", "b.md", "a10.txt", "a9.txt"], dirs: ["Thing.app/Contents"])
        defer { try? FileManager.default.removeItem(at: root) }
        let list = try FolderTree.list(root)
        #expect(list.map(\.name) == ["src", "a9.txt", "a10.txt", "b.md", "Thing.app"])
        #expect(list.allSatisfy { !$0.isAlias })
        // A package is a file; nothing below the first level is listed.
        #expect(list.first { $0.name == "Thing.app" }?.isDirectory == false)
        #expect(list.first { $0.name == "src" }?.isDirectory == true)
        let withRevealed = try FolderTree.list(root, revealed: [".env", ".git"])
        #expect(withRevealed.map(\.name) == ["src", ".env", "a9.txt", "a10.txt", "b.md", "Thing.app"])
        let withHidden = try FolderTree.list(root, showHidden: true)
        #expect(withHidden.map(\.name) == ["src", ".env", ".hidden", "a9.txt", "a10.txt", "b.md", "Thing.app"])
        #expect(withHidden.first { $0.name == ".hidden" }?.isHidden == true)
    }

    #if os(macOS)
    @Test func finderAliasResolvesOnlyWhileItsTargetExists() throws {
        let root = try makeTree(["note.txt"])
        defer { try? FileManager.default.removeItem(at: root) }
        let target = root.appendingPathComponent("note.txt")
        let alias = root.appendingPathComponent("Shortcut")
        try URL.writeBookmarkData(target.bookmarkData(options: .suitableForBookmarkFile), to: alias)

        let list = try FolderTree.list(root)
        let entry = try #require(list.first { $0.name == "Shortcut" })
        #expect(entry.isAlias)
        #expect(!entry.isSymlink && !entry.isDirectory)
        let resolved = try #require(FolderTree.resolveAlias(alias))
        #expect(resolved.resolvingSymlinksInPath().path == target.resolvingSymlinksInPath().path)

        try FileManager.default.removeItem(at: target)
        #expect(FolderTree.resolveAlias(alias) == nil)
        #expect(try FolderTree.list(root) == [entry])
    }

    @Test func aliasesToFoldersAndPackagesSortAsFiles() throws {
        let root = try makeTree(["shortcuts/note.txt"], dirs: ["src", "Thing.app/Contents", "shortcuts/Zed"])
        defer { try? FileManager.default.removeItem(at: root) }
        let shortcuts = root.appendingPathComponent("shortcuts")
        for (name, destination) in [("App", "Thing.app"), ("Source", "src")] {
            let data = try root.appendingPathComponent(destination).bookmarkData(options: .suitableForBookmarkFile)
            try URL.writeBookmarkData(data, to: shortcuts.appendingPathComponent(name))
        }
        #expect(try FolderTree.list(shortcuts) == [
            FolderEntry(name: "Zed", isDirectory: true),
            FolderEntry(name: "App", isDirectory: false, isAlias: true),
            FolderEntry(name: "note.txt", isDirectory: false),
            FolderEntry(name: "Source", isDirectory: false, isAlias: true)
        ])
    }
    #endif

    @Test func aliasFlagChangesTheRowButKeepsItsKey() {
        let file = e("note")
        let alias = FolderEntry(name: "note", isDirectory: false, isAlias: true)
        #expect(!file.isAlias)
        #expect(file.key == alias.key)
        #expect(FolderTree.diff(old: [file], new: [alias]) == FolderTree.Diff(removed: [], inserted: [], changed: [0]))
    }

    @Test func listingAMissingFolderThrows() {
        #expect(throws: (any Error).self) { try FolderTree.list(tempDir()) }
    }

    @Test func diffAddRemoveRename() {
        let old = [e("docs", dir: true), e("a.txt"), e("b.txt"), e("c.txt")]
        // b.txt removed, d.txt added, c.txt renamed to aa.txt.
        let new = FolderTree.sorted([e("docs", dir: true), e("a.txt"), e("aa.txt"), e("d.txt")])
        let d = FolderTree.diff(old: old, new: new)
        #expect(d.removed == [2, 3])
        #expect(d.inserted == [2, 3])
        #expect(FolderTree.diff(old: old, new: old).isEmpty)
        // A file replaced by a folder of the same name: a removal and an insertion.
        let swapped = FolderTree.diff(old: [e("x")], new: [e("x", dir: true)])
        #expect(swapped.removed == [0] && swapped.inserted == [0])
    }

    @Test func diffAppliedInOrderGivesTheNewList() {
        let old = FolderTree.sorted((0..<30).map { e("f\($0).txt") } + [e("d1", dir: true)])
        let new = FolderTree.sorted(old.filter { $0.name.hasSuffix("3.txt") == false } + [e("f100.txt"), e("d0", dir: true)])
        let d = FolderTree.diff(old: old, new: new)
        var rows = old
        for i in d.removed.reversed() { rows.remove(at: i) }
        for i in d.inserted { rows.insert(new[i], at: i) }
        #expect(rows == new)
    }

    /// astra-193: a volume can hold one accented name in both Unicode forms.
    /// Clicking one selected the other, and Move to Trash took that one.
    @Test func aNameFindsItsOwnBytesBeforeItsTwin() {
        let composed = "caf\u{E9}.txt", decomposed = "cafe\u{301}.txt"
        let root = FolderNode(root: URL(fileURLWithPath: "/p"))
        root.apply([e(composed), e(decomposed)])
        for name in [composed, decomposed] {
            #expect(root.child(named: name).map { Array($0.name.utf8) } == Array(name.utf8))
            #expect(root.descendant(name).map { Array($0.name.utf8) } == Array(name.utf8))
        }
        // Alone, the other form still finds it.
        root.apply([e(composed)])
        #expect(root.child(named: decomposed)?.name == composed)
    }

    /// Foundation refuses to list a URL that is itself a link ("Not a directory"), so a linked folder never opened.
    @Test func aLinkedFolderListsWhatItPointsTo() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("linked-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: base) }
        try fm.createDirectory(at: base.appendingPathComponent("real/sub"), withIntermediateDirectories: true)
        try fm.createDirectory(at: base.appendingPathComponent("proj"), withIntermediateDirectories: true)
        try Data().write(to: base.appendingPathComponent("real/one.txt"))
        try fm.createSymbolicLink(atPath: base.appendingPathComponent("real/again").path, withDestinationPath: "sub")
        try fm.createSymbolicLink(at: base.appendingPathComponent("proj/link"), withDestinationURL: base.appendingPathComponent("real"))
        try fm.createSymbolicLink(atPath: base.appendingPathComponent("proj/twice").path, withDestinationPath: "link")
        for name in ["link", "twice"] {
            for slash in [false, true] {
                let listed = try FolderTree.list(base.appendingPathComponent("proj/\(name)", isDirectory: slash))
                #expect(listed.map(\.name) == ["again", "sub", "one.txt"], "\(name) \(slash)")
                #expect(listed.first?.isDirectory == true && listed.first?.isSymlink == true)
            }
        }
        // One that points nowhere still says it can't be read.
        try fm.removeItem(at: base.appendingPathComponent("real"))
        #expect(throws: (any Error).self) { try FolderTree.list(base.appendingPathComponent("proj/link")) }
    }

    /// astra-185: the watcher covers the opened folder only, so these are listed again by hand.
    @Test func loadedLinkedFoldersAreTheLoadedOnesAtOrBelowALink() throws {
        let root = FolderNode(root: URL(fileURLWithPath: "/p"))
        root.apply([e("src", dir: true), FolderEntry(name: "link", isDirectory: true, isSymlink: true)])
        #expect(root.loadedLinkedFolders.isEmpty)
        try #require(root.descendant("src")).apply([FolderEntry(name: "deep", isDirectory: true, isSymlink: true)])
        try #require(root.descendant("src/deep")).apply([])
        try #require(root.descendant("link")).apply([e("sub", dir: true), e("closed", dir: true)])
        try #require(root.descendant("link/sub")).apply([e("a.txt")])
        #expect(Set(root.loadedLinkedFolders.map(\.url.path)) == ["/p/src/deep", "/p/link", "/p/link/sub"])
    }

    @Test func nodesLoadLazilyAndKeepTheirChildrenAcrossRelistings() {
        let root = FolderNode(root: URL(fileURLWithPath: "/p"))
        #expect(!root.isLoaded && root.children == nil)
        root.apply([e("src", dir: true), e("a.txt")])
        #expect(root.isLoaded)
        let src = root.child(named: "src")!
        #expect(!src.isLoaded && src.parent === root)
        #expect(src.url.path == "/p/src")
        src.apply([e("x.swift")])
        // Re-listing the root: src is the same node, still loaded.
        let d = root.apply([e("src", dir: true), e("b.txt")])
        #expect(d == FolderTree.Diff(removed: [1], inserted: [1]))
        #expect(root.child(named: "src") === src && src.isLoaded)
        #expect(root.descendant("src/x.swift")?.url.path == "/p/src/x.swift")
        #expect(root.descendant("nope/x") == nil)
        #expect(root.loadedFolders.map(\.name) == ["p", "src"])
        #expect(src.child(named: "x.swift")?.ancestors.map(\.name) == ["src", "p"])
        src.unload()
        #expect(root.loadedFolders.map(\.name) == ["p"])
    }

    @Test func symlinkLoopGuard() throws {
        let root = try makeTree(["src/a.swift"])
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        try fm.createSymbolicLink(atPath: root.appendingPathComponent("src/up").path, withDestinationPath: "..")
        try fm.createSymbolicLink(atPath: root.appendingPathComponent("src/self").path, withDestinationPath: ".")
        try fm.createSymbolicLink(atPath: root.appendingPathComponent("link-to-src").path, withDestinationPath: "src")
        let src = root.appendingPathComponent("src")
        let list = try FolderTree.list(src)
        #expect(list.filter(\.isSymlink).map(\.name) == ["self", "up"])
        #expect(list.filter(\.isSymlink).allSatisfy { $0.isDirectory && !$0.isAlias })
        #expect(FolderTree.wouldLoop(src.appendingPathComponent("up"), ancestors: [src, root]))
        #expect(FolderTree.wouldLoop(src.appendingPathComponent("self"), ancestors: [src, root]))
        // A link to a sibling folder is fine to expand.
        #expect(!FolderTree.wouldLoop(root.appendingPathComponent("link-to-src"), ancestors: [root]))
    }

    @Test func reListingReportsChangedFlags() {
        let root = FolderNode(root: URL(fileURLWithPath: "/p"))
        root.apply([e("build", dir: true), e("a.txt")])
        var ignored = e("build", dir: true)
        ignored.isIgnored = true
        let d = root.apply([ignored, e("a.txt")])
        #expect(d.removed.isEmpty && d.inserted.isEmpty && d.changed == [0])
        #expect(root.child(named: "build")?.entry.isIgnored == true)
        #expect(FolderTree.diff(old: [e("a")], new: [e("a")]).changed.isEmpty)
    }

    @Test func listingMarksGitIgnoredEntries() throws {
        let root = try makeTree([".gitignore", "a.swift", "a.log", "build/out.o", "src/.gitignore", "src/keep.swift", "src/gen.swift",
                                 "docs/x.log", "docs/important.log"], dirs: [".git/info"])
        defer { try? FileManager.default.removeItem(at: root) }
        try "*.log\nbuild/\n!docs/important.log\n".write(to: root.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
        try "gen.swift\n".write(to: root.appendingPathComponent("src/.gitignore"), atomically: true, encoding: .utf8)
        try "keep.swift\n".write(to: root.appendingPathComponent(".git/info/exclude"), atomically: true, encoding: .utf8)
        let ignore = FolderIgnore(root: root)
        func ignoredNames(_ rel: String) throws -> [String] {
            try FolderTree.list(rel.isEmpty ? root : root.appendingPathComponent(rel), showHidden: true, ignore: ignore).filter(\.isIgnored).map(\.name)
        }
        #expect(try ignoredNames("") == ["build", "a.log"])
        // Nested .gitignore and info/exclude.
        #expect(try ignoredNames("src") == ["gen.swift", "keep.swift"])
        #expect(try ignoredNames("docs") == ["x.log"])
        // Inside an ignored folder: everything.
        #expect(try ignoredNames("build") == ["out.o"])
        // Without a matcher nothing is marked.
        #expect(try FolderTree.list(root).allSatisfy { !$0.isIgnored })
        // A .gitignore changed on disk is read again after invalidate().
        try "*.swift\n".write(to: root.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
        #expect(try ignoredNames("") == ["build", "a.log"])
        ignore.invalidate()
        #expect(try ignoredNames("") == ["a.swift"])
    }

    @Test func directoryOnlyRuleIgnoresAnAppBundle() throws {
        let root = try makeTree(["note.txt"], dirs: [".git", "Foo.app"])
        defer { try? FileManager.default.removeItem(at: root) }
        try "*.app/\n".write(to: root.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)

        let entries = try FolderTree.list(root, ignore: FolderIgnore(root: root))
        let app = try #require(entries.first { $0.name == "Foo.app" })
        #expect(app.isIgnored)
        #expect(!app.isDirectory)
        #expect(entries.first { $0.name == "note.txt" }?.isIgnored == false)
    }

    @Test func directoryOnlyRulesDistinguishFoldersFromFilesAndSymlinks() throws {
        let root = try makeTree(["x.app"], dirs: [".git", "build"])
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("Foo.app").path, withDestinationPath: "build")
        try "*.app/\nbuild/\n".write(to: root.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)

        let entries = try FolderTree.list(root, ignore: FolderIgnore(root: root))
        #expect(entries.first { $0.name == "build" }?.isIgnored == true)
        #expect(entries.first { $0.name == "x.app" }?.isIgnored == false)
        #expect(entries.first { $0.name == "Foo.app" }?.isIgnored == false)
    }

    @Test func ignoreMatchesFromAFolderBelowTheRepository() throws {
        let repo = try makeTree([".gitignore", "sub/a.tmp", "sub/b.txt", "sub/deep/c.tmp"], dirs: [".git"])
        defer { try? FileManager.default.removeItem(at: repo) }
        try "sub/b.txt\n*.tmp\n".write(to: repo.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
        let sub = repo.appendingPathComponent("sub")
        let ignore = FolderIgnore(root: sub)
        #expect(try FolderTree.list(sub, ignore: ignore).filter(\.isIgnored).map(\.name) == ["a.tmp", "b.txt"])
        #expect(try FolderTree.list(sub.appendingPathComponent("deep"), ignore: ignore).filter(\.isIgnored).map(\.name) == ["c.tmp"])
        // A folder outside the sidebar's root is left alone.
        var entries = [e("x.tmp")]
        ignore.mark(&entries, in: repo)
        #expect(!entries[0].isIgnored)
    }

    @Test func relativePaths() {
        let root = URL(fileURLWithPath: "/a/b")
        #expect(FolderTree.relativePath(of: URL(fileURLWithPath: "/a/b"), in: root) == "")
        #expect(FolderTree.relativePath(of: URL(fileURLWithPath: "/a/b/c/d.txt"), in: root) == "c/d.txt")
        #expect(FolderTree.relativePath(of: URL(fileURLWithPath: "/a/bc/d.txt"), in: root) == nil)
        #expect(FolderTree.relativePath(of: URL(fileURLWithPath: "/x"), in: root) == nil)
    }

    /// Astra batch 7b: a folder whose name starts with a combining mark,
    /// first-level or nested, is inside the root (a text prefix test made
    /// "/a/b/" + mark one character and missed it), and the root's own name
    /// with a mark appended is a sibling, outside.
    @Test func relativePathsByBytesWithCombiningMarks() {
        let root = URL(fileURLWithPath: "/a/b")
        #expect(FolderTree.relativePath(of: URL(fileURLWithPath: "/a/b/\u{301}x/d.md"), in: root) == "\u{301}x/d.md")
        #expect(FolderTree.relativePath(of: URL(fileURLWithPath: "/a/b/\u{301}x"), in: root) == "\u{301}x")
        #expect(FolderTree.relativePath(of: URL(fileURLWithPath: "/a/b/c/\u{301}x/d.md"), in: root) == "c/\u{301}x/d.md")
        #expect(FolderTree.relativePath(of: URL(fileURLWithPath: "/a/b\u{301}/d.md"), in: root) == nil)
        #expect(FolderTree.relativePath(of: URL(fileURLWithPath: "/a/b\u{301}"), in: root) == nil)
        #expect(FolderTree.relativePath(of: URL(fileURLWithPath: "/a/b/"), in: URL(fileURLWithPath: "/a/b/")) == "")
        #expect(FolderTree.relativePath(of: URL(fileURLWithPath: "/\u{301}x/d.md"), in: URL(fileURLWithPath: "/")) == "\u{301}x/d.md")
        // Split at the slash bytes, so the mark stays at the start of its name.
        #expect(FolderTree.components("c/\u{301}x/d.md") == ["c", "\u{301}x", "d.md"])
        #expect(FolderTree.components("\u{301}x/d.md") == ["\u{301}x", "d.md"])
        #expect(FolderTree.components("") == [])
        #expect(FolderTree.components("a//b/") == ["a", "b"])
    }

    /// A note made by path in a combining-mark folder, first-level and
    /// nested, lands in that folder inside the vault, not at its top; a
    /// sibling folder named root + mark is outside and refused. On the
    /// fallback (no kernel-enforced beneath: macOS 14, or `walk` forced) a
    /// note in a subfolder is refused as unsupported, by its exact path,
    /// and nothing is made beside it or at the vault's top. Run with this
    /// kernel's default and with the fallback forced.
    @Test(arguments: [!Beneath.kernelEnforced, true])
    func aNewNoteInACombiningMarkFolderStaysInThatFolder(walk: Bool) throws {
        let fm = FileManager.default
        let base = tempDir()
        let vault = base.appendingPathComponent("vault")
        let first = vault.appendingPathComponent("\u{301}x"), nested = vault.appendingPathComponent("c/\u{301}y")
        let sibling = base.appendingPathComponent("vault\u{301}")
        for d in [first, nested, sibling] { try fm.createDirectory(at: d, withIntermediateDirectories: true) }
        defer { try? fm.removeItem(at: base) }
        for (folder, name, rel) in [(first, "A.md", "\u{301}x/A.md"), (nested, "B.md", "c/\u{301}y/B.md")] {
            let want = folder.appendingPathComponent(name)
            if walk {
                do {
                    _ = try FolderActions.createFile(named: name, in: folder, within: vault, walk: true)
                    Issue.record("\(rel): a note in a subfolder is refused on the fallback")
                } catch let e as NSError {
                    #expect(e.domain == NSCocoaErrorDomain && e.code == NSFeatureUnsupportedError, "\(rel): \(e)")
                    #expect((e.userInfo[NSFilePathErrorKey] as? String).map { Array($0.utf8) } == Array(want.path.utf8),
                            "\(rel): refused by its exact path")
                }
                #expect(!fm.fileExists(atPath: want.path), "\(rel): nothing beside it on the fallback")
            } else {
                let made = try FolderActions.createFile(named: name, in: folder, within: vault, walk: false)
                #expect(fm.fileExists(atPath: want.path))
                #expect(FolderTree.relativePath(of: made, in: vault) == rel)
            }
            #expect(!fm.fileExists(atPath: vault.appendingPathComponent(name).path), "\(rel): not at the vault's top")
        }
        #expect(throws: (any Error).self) { try FolderActions.createFile(named: "S.md", in: sibling, within: vault, walk: walk) }
        #expect(((try? fm.contentsOfDirectory(atPath: sibling.path)) ?? ["?"]).isEmpty, "the sibling folder is untouched")
    }

    @Test func enclosingFolderOfAFile() {
        #expect(FolderTree.enclosingFolder(of: URL(fileURLWithPath: "/a/b/c.md"))?.path == "/a/b")
        #expect(FolderTree.enclosingFolder(of: URL(fileURLWithPath: "/a/b/c.md"))?.hasDirectoryPath == true)
        // Standardized first: the real parent, not "..".
        #expect(FolderTree.enclosingFolder(of: URL(fileURLWithPath: "/a/x/../b/c.md"))?.path == "/a/b")
        #expect(FolderTree.enclosingFolder(of: URL(fileURLWithPath: "/c.md"))?.path == "/")
    }

    @Test func noEnclosingFolderForUntitledOrRoot() {
        #expect(FolderTree.enclosingFolder(of: nil) == nil)
        #expect(FolderTree.enclosingFolder(of: URL(string: "https://example.com/a/b.md")) == nil)
        #expect(FolderTree.enclosingFolder(of: URL(fileURLWithPath: "/")) == nil)
    }

    @Test func enclosingFolderContainsTheFile() {
        let file = URL(fileURLWithPath: "/Users/me/notes/todo.md")
        let dir = FolderTree.enclosingFolder(of: file)!
        #expect(FolderTree.relativePath(of: file, in: dir) == "todo.md")
    }

    /// Lists a folder of `count` empty files; the seconds `FolderTree.list` took.
    private func timeListing(_ count: Int) throws -> (seconds: Double, list: [FolderEntry]) {
        let root = tempDir()
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        for i in 0..<count { fm.createFile(atPath: root.appendingPathComponent("f\(i).txt").path, contents: nil) }
        // The best of three: one scheduling hiccup on a shared CI runner
        // is not the listing's cost.
        var best = Double.infinity
        var list: [FolderEntry] = []
        for _ in 0..<3 {
            let start = Date()
            list = try FolderTree.list(root)
            best = min(best, Date().timeIntervalSince(start))
        }
        return (best, list)
    }

    /// CI: how listing scales, not how fast the runner is. 20,000 entries
    /// are 10x the work of 2,000, so a linear listing takes about 10x as
    /// long; the bound is 40x (4x of headroom for cache and allocator
    /// effects on a noisy runner), which a quadratic listing (100x) still
    /// fails. The 2,000 time is floored at 1 ms so a very fast small run
    /// doesn't turn timer noise into a ratio. Both times come from the same
    /// run on the same machine, so a slow runner moves both.
    @Test(.offPool) func listingScalesLinearlyTo20kEntries() throws {
        let small = try timeListing(2_000)
        let large = try timeListing(20_000)
        #expect(small.list.count == 2_000)
        #expect(large.list.count == 20_000)
        #expect(large.list[1].name == "f1.txt" && large.list[2].name == "f2.txt")
        let base = max(small.seconds, 0.001)
        #expect(large.seconds <= base * 40,
                "2,000 entries took \(small.seconds) s, 20,000 took \(large.seconds) s (\(large.seconds / base)x, limit 40x)")
    }

    /// Local perf only (OWLINK_PERF=1): the absolute time for 20,000 entries.
    /// Not run on CI, where the runner's speed would make it flaky.
    @Test(.offPool, .enabled(if: ProcessInfo.processInfo.environment["OWLINK_PERF"] == "1"))
    func twentyThousandEntriesListQuickly() throws {
        let r = try timeListing(20_000)
        #expect(r.list.count == 20_000)
        #expect(r.list[1].name == "f1.txt" && r.list[2].name == "f2.txt")
        // Listed off the main thread in the app.
        #expect(r.seconds < 1, "20,000 entries took \(r.seconds) s")
    }
}

@Suite struct FolderSessionTests {
    @Test func sessionWithoutAFolderStillDecodes() throws {
        // A 0.1.x session.json: no "folder" key.
        let json = #"{"version": 1, "untitledCounter": 0, "windows": [{"selectedTab": 0, "tabs": [{"id": "7E1C9B3A-1F2D-4C5B-9A8E-0123456789AB", "path": "/tmp/a.txt", "hasBuffer": false, "encoding": "utf8", "lineEnding": "lf", "selectionLocation": 0, "selectionLength": 0, "topLine": 0}]}]}"#
        let s = try JSONDecoder().decode(Session.self, from: Data(json.utf8))
        #expect(s.folder == nil)
        #expect(s.allTabs.first?.path == "/tmp/a.txt")
    }

    @Test func folderRoundTrips() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SessionStore(directory: dir)
        let folder = SessionFolder(path: "/Users/x/proj", visible: true, width: 260, expanded: ["src", "src/util"], showHidden: true)
        try store.save(Session(windows: [SessionWindow(tabs: [SessionTab(path: "/tmp/a.txt")])], folder: folder))
        let back = try #require(SessionStore(directory: dir).load())
        #expect(back.folder == folder)
        // A hidden sidebar is kept too (shown again from the menu).
        try store.save(Session(windows: [], folder: SessionFolder(path: "/p", visible: false)))
        #expect(SessionStore(directory: dir).load()?.folder?.visible == false)
    }

    @Test func expandedFoldersAreCapped() {
        let f = SessionFolder(path: "/p", expanded: (0..<500).map { "d\($0)" })
        #expect(f.expanded?.count == SessionFolder.expandedLimit)
        #expect(f.expanded?.first == "d0")
    }
}
