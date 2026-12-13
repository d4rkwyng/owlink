import Foundation
import Testing
@testable import CedricCore

@Suite struct WikiResolutionTests {
    private let paths = ["Plan.md", "sub/Plan.md", "sub/Source.md"]

    #if os(macOS)
    @Test func previewLinksToRootPlan() throws {
        let root = try makeTree(paths)
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = WikiVault(documentFolder: root.appendingPathComponent("sub"), openedRoot: root)
        let href = try #require(WikiVault.href(root.appendingPathComponent("Plan.md")))
        let html = Markdown.render("[[Plan]]", options: .preview(vault: vault))
        #expect(html.contains("href=\"\(href)\""))
    }

    @Test func equalDepthUsesShorterPath() throws {
        let root = try makeTree(["long/Plan.md", "z/Plan.md"])
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = WikiVault(documentFolder: root.appendingPathComponent("long"), openedRoot: root)
        #expect(vault.resolve("Plan.md")?.path == root.appendingPathComponent("z/Plan.md").path)
    }
    #endif

    @Test func exactCaseBeatsShorterPath() throws {
        let root = try makeTree(["plan.md", "sub/Plan.md"])
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = WikiVault(documentFolder: root.appendingPathComponent("sub"), openedRoot: root)
        #expect(vault.resolve("Plan")?.path == root.appendingPathComponent("sub/Plan.md").path)
    }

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

    @Test func explicitPathsAndImagesKeepTheirPrecedence() throws {
        let root = try makeTree(paths + ["cover.png", "sub/cover.png"])
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("sub")
        let vault = WikiVault(documentFolder: folder, openedRoot: root)
        #expect(vault.resolve("./Plan")?.path == folder.appendingPathComponent("Plan.md").path)
        #expect(vault.resolve("/Plan")?.path == root.appendingPathComponent("Plan.md").path)
        #expect(vault.resolve("cover.png")?.path == folder.appendingPathComponent("cover.png").path)
    }

    @Test func discoveredVaultStillPrefersLocalNote() throws {
        let root = try makeTree(paths + [".obsidian/app.json"])
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("sub")
        let vault = WikiVault(documentFolder: folder)
        #expect(vault.root.path == root.path)
        #expect(vault.resolve("Plan")?.path == folder.appendingPathComponent("Plan.md").path)
    }
}
