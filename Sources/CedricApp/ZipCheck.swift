import AppKit
import CedricCore

/// `CEDRIC_CHECK=zip` (tools-check): a zip made with /usr/bin/zip opens in
/// a contents tab; Extract Selected and Extract All write to the chosen
/// folder and replace nothing; the zip stays as it was; a damaged one says
/// so and can be shown as hex.
@MainActor
extension DevChecks {
    /// A step that waits (up to 10 seconds) for `ready`.
    private static func when(_ ready: @escaping () -> Bool, _ then: @escaping () -> Void) -> Step {
        { next in
            @MainActor func poll(_ left: Int) {
                if ready() || left == 0 {
                    if left == 0 { expect(false, "the zip tab got ready in time") }
                    then()
                    next()
                } else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { MainActor.assumeIsolated { poll(left - 1) } }
                }
            }
            poll(200)
        }
    }

    static func zipCheck(_ app: AppDelegate) {
        let fm = FileManager.default
        let stuff = dir.appendingPathComponent("stuff"), out = dir.appendingPathComponent("out")
        try? fm.createDirectory(at: stuff.appendingPathComponent("docs"), withIntermediateDirectories: true)
        try? fm.createDirectory(at: out, withIntermediateDirectories: true)
        try? Data("read me\n".utf8).write(to: stuff.appendingPathComponent("README.md"))
        try? Data("deep\n".utf8).write(to: stuff.appendingPathComponent("docs/deep.txt"))
        try? Data("mine\n".utf8).write(to: out.appendingPathComponent("README.md"))
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        p.arguments = ["-q", "-r", "../stuff.zip", "README.md", "docs"]
        p.currentDirectoryURL = stuff
        try? p.run()
        p.waitUntilExit()
        let zip = dir.appendingPathComponent("stuff.zip"), before = try? Data(contentsOf: zip)
        let broken = dir.appendingPathComponent("broken.zip")
        try? before?.dropLast(30).write(to: broken)
        func read(_ path: String) -> String? { try? String(contentsOf: out.appendingPathComponent(path), encoding: .utf8) }
        var alerts: [String] = [], revealed: [URL] = []
        ZipTabController.folderOverride = { out }
        ZipTabController.alertOverride = { title, _ in alerts.append(title) }
        ZipTabController.revealOverride = { revealed = $0 }
        app.open(zip)
        let tab = app.zipTabs.first
        run([
            sync { expect(tab != nil && app.currentViewerTab === tab && app.currentTab == nil, "a zip opens in its own viewer tab") },
            when({ tab?.contents != nil }) {
                expect(tab?.contents?.roots.map(\.name) == ["docs", "README.md"], "its files and folders are listed", "\(tab?.contents?.roots.map(\.name) ?? [])")
                expect(tab?.extractSelectedButton.isEnabled == false && tab?.extractAllButton.isEnabled == true, "Extract Selected needs a selection")
                tab?.outline.selectRowIndexes([1], byExtendingSelection: false)
                expect(tab?.selectedNodes.map(\.name) == ["README.md"], "the selection is README.md")
            },
            snapshot("zip"),
            sync { tab?.extractSelected(nil) },
            when({ tab?.extraction == nil }) {
                expect(read("README.md") == "mine\n" && read("README 2.md") == "read me\n", "one file is extracted, beside the one already there")
                expect(revealed.map(\.lastPathComponent) == ["README 2.md"], "it is shown in Finder")
                tab?.extractAll(nil)
            },
            when({ tab?.extraction == nil }) {
                expect(read("stuff/docs/deep.txt") == "deep\n" && read("stuff/README.md") == "read me\n", "Extract All makes a folder named after the zip")
                expect(alerts.isEmpty, "no alert", alerts.joined(separator: ", "))
                expect((try? Data(contentsOf: zip)) == before, "the zip is unchanged")
                let left = (try? fm.contentsOfDirectory(atPath: out.path)) ?? []
                expect(!left.contains { $0.hasPrefix(".Owlink") }, "no working folder is left")
                expect(tab?.sessionTab.isViewer == true, "it comes back with the session")
                app.open(broken)
            },
            when({ app.zipTabs.last?.problem != nil }) {
                let bad = app.zipTabs.last
                expect(bad?.contents == nil && bad?.hexButton.isHidden == false && bad?.extractAllButton.isEnabled == false, "a damaged zip says so and offers hex")
                bad?.showAsHex(nil)
                expect(app.zipTabs.count == 1 && app.tabs.contains { $0.doc.fileURL?.lastPathComponent == "broken.zip" && $0.hexPane != nil }, "Show as Hex opens its bytes")
            },
            sync {
                tab?.window?.close()
                expect(app.zipTabs.isEmpty && app.closedTabs.last?.archive != nil, "a closed zip tab is remembered")
                app.reopenClosedTab(nil)
            },
            when({ app.zipTabs.last?.contents != nil }) {
                expect(app.zipTabs.last?.fileURL.lastPathComponent == "stuff.zip", "Reopen Closed Tab brings it back")
            },
        ])
    }
}
