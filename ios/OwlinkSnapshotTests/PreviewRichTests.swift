import XCTest
import UIKit
import WebKit
import CedricCore

/// Mermaid and math in the preview (Mac 0.6.0), only with Draw Diagrams and
/// Math on: bundled, served by the app's handler, nothing fetched, the
/// page's own scripts still off. Off by default and for linked pages.
@MainActor
final class PreviewRichTests: XCTestCase {
    private var windows: [UIWindow] = []
    private var temps: [URL] = []

    override func tearDown() async throws {
        for w in windows { w.isHidden = true; w.rootViewController = nil }
        windows = []
        for t in temps { try? FileManager.default.removeItem(at: t) }
        temps = []
    }

    private let markdown = "# Home\n\nPrice $5 and $x^2$ here.\n\n$$\n\\frac{a}{b}\n$$\n\n```mermaid\ngraph TD\n  A-->B\n```\n\n[other](other.md)\n"

    private func setUp(_ text: String? = nil) throws -> (PreviewController, URL) {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("rich-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        temps.append(temp)
        let doc = temp.appendingPathComponent("doc.md")
        try (text ?? markdown).write(to: doc, atomically: true, encoding: .utf8)
        try "# Other\n\n```mermaid\ngraph TD\n  X-->Y\n```\n".write(to: temp.appendingPathComponent("other.md"), atomically: true, encoding: .utf8)
        let preview = PreviewController()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        window.rootViewController = preview
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        windows.append(window)
        preview.documentURL = doc
        return (preview, doc)
    }

    private func waitFor(_ what: String, timeout: TimeInterval = 15, _ done: () -> Bool) async throws {
        let end = Date().addingTimeInterval(timeout)
        while !done(), Date() < end { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertTrue(done(), "timed out: \(what)")
    }

    private func loaded(_ p: PreviewController) -> Bool {
        p.web.url != nil && p.web.url == p.pageURL && !p.web.isLoading
    }

    private func richState(_ p: PreviewController) async throws -> String? {
        try await p.web.callAsyncJavaScript("return document.documentElement.getAttribute('data-owlink-rich')",
                                            arguments: [:], in: nil, contentWorld: .defaultClient) as? String
    }

    func testBundledFilesAreInTheApp() {
        XCTAssertTrue(PreviewRichAssets.available, "Resources/Preview is in Owlink.app/Preview")
    }

    func testOffByDefaultKeepsTheStrictPage() async throws {
        let (p, _) = try setUp()
        XCTAssertFalse(p.drawDiagramsAndMath)
        p.show(markdown: markdown, palette: EditorPalettes.light)
        try await waitFor("loaded") { loaded(p) }
        let page = try XCTUnwrap(p.servedPageHTML)
        XCTAssertTrue(page.contains("script-src 'none'"))
        // r1213-02: a policy of its own with scripts and network off, for Markdown and HTML files.
        XCTAssertTrue(page.contains("connect-src 'none'"))
        XCTAssertTrue(page.contains(PreviewController.csp))
        XCTAssertTrue(PreviewController.htmlPage("<p>x</p>").contains(PreviewController.csp))
        XCTAssertFalse(page.contains(PreviewRich.scheme))
        XCTAssertFalse(page.contains("math math-"), "no math markup without the switch")
        XCTAssertEqual(p.pageNeeds, [])
        XCTAssertFalse(p.richAssets.scriptOn)
        let state = try await richState(p)
        XCTAssertNil(state)
    }

    func testOnDrawsDiagramsAndMathFromTheBundle() async throws {
        let (p, _) = try setUp()
        p.show(markdown: markdown, palette: EditorPalettes.light)
        try await waitFor("loaded") { loaded(p) }
        p.drawDiagramsAndMath = true
        try await waitFor("rich page") { p.pageNeeds == [.mermaid, .math] && loaded(p) }
        let page = try XCTUnwrap(p.servedPageHTML)
        let csp = PreviewController.richCSP([.mermaid, .math])
        XCTAssertTrue(page.contains(csp))
        XCTAssertFalse(csp.contains("script-src 'unsafe-inline'"), "page scripts stay off")
        XCTAssertTrue(csp.contains("connect-src 'none'"))
        XCTAssertFalse(csp.contains("http"))
        var state: String?
        let end = Date().addingTimeInterval(20)
        while state != "done", Date() < end {
            state = try? await richState(p)
            if state != "done" { try await Task.sleep(nanoseconds: 100_000_000) }
        }
        XCTAssertEqual(state, "done", "Mermaid and KaTeX finished")
        let drawn = try await p.web.callAsyncJavaScript(
            "return [document.querySelectorAll('.mermaid-diagram svg').length, document.querySelectorAll('.katex').length]",
            arguments: [:], in: nil, contentWorld: .defaultClient) as? [Int]
        XCTAssertEqual(drawn?.first, 1)
        XCTAssertGreaterThanOrEqual(drawn?.last ?? 0, 2)
        XCTAssertTrue(p.richAssets.served.contains(PreviewRich.mermaidScript))
        XCTAssertTrue(p.richAssets.served.contains(PreviewRich.katexScript))
        // Off again: the strict page, and the handler refuses.
        p.drawDiagramsAndMath = false
        try await waitFor("strict again") { p.pageNeeds == [] && loaded(p) }
        XCTAssertFalse(p.richAssets.scriptOn)
        XCTAssertTrue(try XCTUnwrap(p.servedPageHTML).contains("script-src 'none'"))
    }

    func testPlainDocumentGetsNoScriptsAndAnotherDocumentResets() async throws {
        let (p, doc) = try setUp("# Plain\n\nNo diagrams.\n")
        p.drawDiagramsAndMath = true
        p.show(markdown: "# Plain\n\nNo diagrams.\n", palette: EditorPalettes.light)
        try await waitFor("loaded") { loaded(p) && p.servedPageHTML?.contains("Plain") == true }
        XCTAssertEqual(p.pageNeeds, [], "nothing to draw: the strict page")
        XCTAssertTrue(try XCTUnwrap(p.servedPageHTML).contains("script-src 'none'"))
        p.documentURL = doc.deletingLastPathComponent().appendingPathComponent("other.md")
        XCTAssertFalse(p.drawDiagramsAndMath, "another document starts off")
    }

    func testRichCSPAndPage() {
        XCTAssertEqual(PreviewController.richCSP([]), PreviewController.csp)
        let mermaid = PreviewController.richCSP([.mermaid])
        XCTAssertTrue(mermaid.contains("script-src cedric-asset://vendor/mermaid/mermaid.min.js cedric-asset://vendor/owlink-rich.js;"))
        XCTAssertFalse(mermaid.contains("katex"))
        let page = PreviewController.richPage("<html><head></head><body>x</body></html>", needs: [.math], dark: true)
        XCTAssertTrue(page.contains("katex.min.css\">\n</head>"))
        XCTAssertTrue(page.contains("data-dark=\"1\"></script>\n</body>"))
    }

    /// Folder grants past the kept twenty: adding the 21st through the
    /// registry drops the oldest (its folder let go) without touching the
    /// grant set while it is being changed (Sol round 2, must-fix 1).
    func testTwentyFirstFolderGrantDropsTheOldest() throws {
        let suite = "cedric-tests-grants-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let grants = PreviewFolderGrants(defaults: defaults)
        var folders: [URL] = []
        for k in 0...PreviewFolderGrants.maxKept {
            let f = FileManager.default.temporaryDirectory.appendingPathComponent("grant-\(k)-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
            temps.append(f)
            folders.append(f)
        }
        for f in folders.prefix(PreviewFolderGrants.maxKept) { XCTAssertTrue(grants.add(f)) }
        XCTAssertNotNil(grants.root(for: folders[0]))
        XCTAssertEqual((defaults.array(forKey: "previewFolderGrants") as? [Data])?.count, PreviewFolderGrants.maxKept)
        // The 21st: kept, and the oldest goes.
        XCTAssertTrue(grants.add(folders[PreviewFolderGrants.maxKept]))
        XCTAssertNotNil(grants.root(for: folders[PreviewFolderGrants.maxKept]))
        XCTAssertNil(grants.root(for: folders[0]), "the oldest grant is let go")
        XCTAssertNotNil(grants.root(for: folders[1]))
        XCTAssertEqual((defaults.array(forKey: "previewFolderGrants") as? [Data])?.count, PreviewFolderGrants.maxKept)
        // A fresh registry over the same bookmarks has the newest twenty.
        let reloaded = PreviewFolderGrants(defaults: defaults)
        XCTAssertNil(reloaded.root(for: folders[0]))
        XCTAssertNotNil(reloaded.root(for: folders[PreviewFolderGrants.maxKept]))
    }

    /// astra-425: a folder renamed and granted again has two bookmarks that lead to it. When the older one falls out
    /// of the list, the folder keeps its grant.
    func testARenamedFoldersOldBookmarkDoesNotEndItsNewGrant() throws {
        let fm = FileManager.default
        let suite = "cedric-tests-grants-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func folder(_ name: String) throws -> URL {
            let f = fm.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: f, withIntermediateDirectories: true)
            temps.append(f)
            return f
        }
        let grants = PreviewFolderGrants(defaults: defaults)
        let notes = try folder("notes")
        XCTAssertTrue(grants.add(notes))
        let research = fm.temporaryDirectory.appendingPathComponent("research-\(UUID().uuidString)", isDirectory: true)
        try fm.moveItem(at: notes, to: research)
        temps.append(research)
        XCTAssertTrue(grants.add(research))
        for k in 2..<PreviewFolderGrants.maxKept { XCTAssertTrue(grants.add(try folder("other-\(k)"))) }
        XCTAssertEqual((defaults.array(forKey: "previewFolderGrants") as? [Data])?.count, PreviewFolderGrants.maxKept)
        XCTAssertTrue(grants.add(try folder("last")), "the bookmark made before the rename falls out")
        XCTAssertNotNil(grants.root(for: research), "its own bookmark is still kept")
        // GUARD: when that one falls out too, the folder is let go.
        XCTAssertTrue(grants.add(try folder("one more")))
        XCTAssertNil(grants.root(for: research))
    }

    /// astra-224: a granted folder that was away when Owlink started (a drive, a Files provider) stayed
    /// without its grant until the next launch.
    func testAGrantThatWasAwayIsTriedAgain() throws {
        let fm = FileManager.default
        let suite = "cedric-tests-grants-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let away = fm.temporaryDirectory.appendingPathComponent("grant-away-\(UUID().uuidString)", isDirectory: true)
        let here = fm.temporaryDirectory.appendingPathComponent("grant-here-\(UUID().uuidString)", isDirectory: true)
        for f in [away, here] {
            try fm.createDirectory(at: f, withIntermediateDirectories: true)
            temps.append(f)
        }
        let first = PreviewFolderGrants(defaults: defaults)
        XCTAssertTrue(first.add(away))
        XCTAssertTrue(first.add(here))
        try fm.removeItem(at: away)

        let grants = PreviewFolderGrants(defaults: defaults)
        var now: TimeInterval = 1000
        grants.uptime = { now }
        XCTAssertNotNil(grants.root(for: here))
        XCTAssertNil(grants.root(for: away), "it is away")
        try fm.createDirectory(at: away, withIntermediateDirectories: true)
        now += PreviewFolderGrants.retryAfter - 1
        XCTAssertNil(grants.root(for: away), "not tried at every question")
        now += 1
        XCTAssertNotNil(grants.root(for: away), "tried again once it is back")
        XCTAssertNotNil(grants.root(for: here))
        XCTAssertEqual(grants.keptForTests.open.count, 2)
        XCTAssertEqual((defaults.array(forKey: "previewFolderGrants") as? [Data])?.count, 2, "no bookmark lost or doubled")
    }

    /// astra-147: a granted folder deleted and made again kept the old one's identity, even when it was chosen again.
    func testAFolderMadeAgainAndChosenAgainIsTheNewOne() throws {
        let fm = FileManager.default
        let suite = "cedric-tests-grants-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let folder = fm.temporaryDirectory.appendingPathComponent("grant-again-\(UUID().uuidString)", isDirectory: true)
        let old = folder.appendingPathExtension("old")
        temps += [folder, old]
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let path = PreviewGrantSet.resolvedPath(folder)
        let grants = PreviewFolderGrants(defaults: defaults)
        XCTAssertTrue(grants.add(folder))
        let before = try XCTUnwrap(grants.grant(for: folder)?.id)
        // The old one is only moved, so the new one can't get its number.
        try fm.moveItem(at: folder, to: old)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        XCTAssertEqual(grants.grant(for: folder)?.id, before, "a folder swapped in is not trusted until it is chosen")
        XCTAssertTrue(grants.add(folder))
        XCTAssertEqual(grants.grant(for: folder)?.id, Beneath.FileID(path: path, followLast: false))
        XCTAssertNotEqual(grants.grant(for: folder)?.id, before)
        XCTAssertEqual(grants.keptForTests.open.count, 1)
        XCTAssertTrue(grants.add(folder))
        XCTAssertEqual(PreviewFolderGrants(defaults: defaults).grant(for: folder)?.id, grants.grant(for: folder)?.id, "after a relaunch too")
    }

    /// Sol round 4, should-fix 2: a grant whose alias now leads elsewhere
    /// than when it was granted is let go from the kept URLs and from the
    /// recorded grants together, whichever of its two paths is forgotten.
    func testForgettingARetargetedGrantDropsItFromBothLists() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("grant-alias-\(UUID().uuidString)", isDirectory: true)
        let x = base.appendingPathComponent("x", isDirectory: true), y = base.appendingPathComponent("y", isDirectory: true)
        let alias = base.appendingPathComponent("alias", isDirectory: true)
        try fm.createDirectory(at: x, withIntermediateDirectories: true)
        try fm.createDirectory(at: y, withIntermediateDirectories: true)
        temps.append(base)
        let atGrant = PreviewGrantSet.resolvedPath(x), now = PreviewGrantSet.resolvedPath(y)
        for (path, which) in [(atGrant, "where it led when granted"), (now, "where it leads now")] {
            try? fm.removeItem(at: alias)
            try fm.createSymbolicLink(at: alias, withDestinationURL: x)
            let suite = "cedric-tests-grants-\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let grants = PreviewFolderGrants(defaults: defaults)
            XCTAssertTrue(grants.add(alias))
            XCTAssertNotNil(grants.grant(for: alias))
            // Retargeted: the alias leads to y now.
            try fm.removeItem(at: alias)
            try fm.createSymbolicLink(at: alias, withDestinationURL: y)
            grants.forget(path)
            let kept = grants.keptForTests
            XCTAssertEqual(kept.open, [], "\(which): still kept \(kept.open)")
            XCTAssertEqual(kept.recorded, [], "\(which): still recorded \(kept.recorded)")
            XCTAssertNil(grants.root(for: alias), which)
            XCTAssertNil(grants.grant(for: alias), which)
        }
    }
}
