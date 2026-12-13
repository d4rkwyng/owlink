import Foundation
import Testing
@testable import CedricCore

@Suite struct WikiResolutionTests {
    private let paths = ["Plan.md", "sub/Plan.md", "sub/Source.md"]

    #if os(macOS)
    // GUARD: Preview links to the note beside the document even with an open root.
    @Test func previewLinksToLocalPlan() throws {
        let root = try makeTree(paths)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("sub")
        let vault = WikiVault(documentFolder: folder, openedRoot: root)
        let href = try #require(WikiVault.href(folder.appendingPathComponent("Plan.md")))
        let html = Markdown.render("[[Plan]]", options: .preview(vault: vault))
        #expect(html.contains("href=\"\(href)\""))
    }

    // GUARD on 6743f1d3, FIX for 6d3579ed: the cached root note cannot hide a new local note.
    @Test func newLocalNoteBeatsCachedRootNote() throws {
        let root = try makeTree(["Plan.md", "sub/Source.md"])
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("sub")
        let vault = WikiVault(documentFolder: folder, openedRoot: root)
        #expect(vault.resolve("Plan")?.path == root.appendingPathComponent("Plan.md").path)

        let local = folder.appendingPathComponent("Plan.md")
        try Data().write(to: local)
        try #require(vault.indexIsFresh)
        #expect(vault.resolve("Plan")?.path == local.path)
    }

    // FIX: The shorter indexed path wins at equal depth until a local note appears.
    @Test func equalDepthUsesShorterPathUntilLocalNoteAppears() throws {
        let root = try makeTree(["long/Plan.md", "z/Plan.md", "sub/Source.md"])
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("sub")
        let vault = WikiVault(documentFolder: folder, openedRoot: root)
        let shorter = root.appendingPathComponent("z/Plan.md")
        #expect(vault.resolve("Plan.md")?.path == shorter.path)
        #expect(vault.resolve("Plan")?.path == shorter.path)

        let local = folder.appendingPathComponent("Plan.md")
        try Data().write(to: local)
        try #require(vault.indexIsFresh)
        #expect(vault.resolve("Plan")?.path == local.path)
    }

    // FIX: Both candidates are outside the document folder, so spelling decides.
    @Test func exactCaseBeatsShorterPath() throws {
        let root = try makeTree(["plan.md", "sub/Plan.md", "notes/Source.md"])
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = WikiVault(documentFolder: root.appendingPathComponent("notes"), openedRoot: root)
        #expect(vault.resolve("Plan")?.path == root.appendingPathComponent("sub/Plan.md").path)
    }
    #endif

    // GUARD: Editor and Backlinks still use the shortest path.
    @Test func editorAndBacklinksChooseRootPlan() throws {
        let root = try makeTree(paths)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("[[Plan]]".utf8).write(to: root.appendingPathComponent("sub/Source.md"))
        let index = NoteIndex(paths: paths)
        #expect(index.resolve("Plan") == "Plan.md")
        var scan = BacklinkScan(root: root)
        scan.update(notes: index.paths, dirty: nil)
        #expect(scan.backlinks(to: "Plan.md", in: index).map(\.source) == ["sub/Source.md"])
        #expect(scan.backlinks(to: "sub/Plan.md", in: index).isEmpty)
    }

    // GUARD: Explicit paths and images keep their existing precedence.
    @Test func explicitPathsAndImagesKeepTheirPrecedence() throws {
        let root = try makeTree(paths + ["cover.png", "sub/cover.png"])
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("sub")
        let vault = WikiVault(documentFolder: folder, openedRoot: root)
        #expect(vault.resolve("./Plan")?.path == folder.appendingPathComponent("Plan.md").path)
        #expect(vault.resolve("/Plan")?.path == root.appendingPathComponent("Plan.md").path)
        #expect(vault.resolve("cover.png")?.path == folder.appendingPathComponent("cover.png").path)
    }

    // GUARD: An automatically discovered vault still prefers local notes.
    @Test func discoveredVaultStillPrefersLocalNote() throws {
        let root = try makeTree(paths + [".obsidian/app.json"])
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("sub")
        let vault = WikiVault(documentFolder: folder)
        #expect(vault.root.path == root.path)
        #expect(vault.resolve("Plan")?.path == folder.appendingPathComponent("Plan.md").path)
    }
}
