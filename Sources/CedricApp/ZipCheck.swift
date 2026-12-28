import AppKit
import CedricCore

/// `CEDRIC_CHECK=zip` (tools-check): a zip made with /usr/bin/zip opens in
/// a contents tab; Extract Selected and Extract All write to the chosen
/// folder and replace nothing; the zip stays as it was; a damaged one says
/// so and can be shown as hex. A row dragged out writes its file where it
/// is dropped, and Open shows text (unsaved, never in the copy), a picture
/// (from a copy that goes with its tab) or says why it can't.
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
        let picture = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                       isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        try? picture?.representation(using: .png, properties: [:])?.write(to: stuff.appendingPathComponent("pic.png"))
        try? Data((0..<4096).map { UInt8(truncatingIfNeeded: $0 &* 7) }).write(to: stuff.appendingPathComponent("blob.bin"))
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        p.arguments = ["-q", "-r", "../stuff.zip", "README.md", "docs", "pic.png", "blob.bin"]
        p.currentDirectoryURL = stuff
        try? p.run()
        p.waitUntilExit()
        let zip = dir.appendingPathComponent("stuff.zip"), before = try? Data(contentsOf: zip)
        let broken = dir.appendingPathComponent("broken.zip")
        try? before?.dropLast(30).write(to: broken)
        func read(_ path: String) -> String? { try? String(contentsOf: out.appendingPathComponent(path), encoding: .utf8) }
        var alerts: [String] = [], revealed: [URL] = [], dropped: [(URL, String?)] = []
        let note: @MainActor @Sendable (URL, String?) -> Void = { dropped.append(($0, $1)) }
        let drop = dir.appendingPathComponent("drop")
        func copies() -> [String] { (try? fm.contentsOfDirectory(atPath: app.zipCopies.directory.path)) ?? [] }
        ZipTabController.folderOverride = { out }
        ZipTabController.alertOverride = { title, _ in alerts.append(title) }
        ZipTabController.revealOverride = { revealed = $0 }
        app.open(zip)
        let tab = app.zipTabs.first
        run([
            sync { expect(tab != nil && app.currentViewerTab === tab && app.currentTab == nil, "a zip opens in its own viewer tab") },
            when({ tab?.contents != nil }) {
                expect(tab?.contents?.roots.map(\.name) == ["blob.bin", "docs", "pic.png", "README.md"], "its files and folders are listed", "\(tab?.contents?.roots.map(\.name) ?? [])")
                expect(tab?.extractSelectedButton.isEnabled == false && tab?.extractAllButton.isEnabled == true, "Extract Selected needs a selection")
                tab?.outline.selectRowIndexes([3], byExtendingSelection: false)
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
                // Dragged out, as Finder takes it: README.md and the folder with its file selected too.
                guard let tab, let docs = tab.contents?.roots[1] else { return }
                try? fm.createDirectory(at: drop, withIntermediateDirectories: true)
                try? Data("mine\n".utf8).write(to: drop.appendingPathComponent("README.md"))
                tab.outline.expandItem(docs)
                tab.outline.selectRowIndexes([1, 2, 4], byExtendingSelection: false)
                let items = [1, 2, 4].compactMap { tab.outline.item(atRow: $0) }.compactMap { tab.outlineView(tab.outline, pasteboardWriterForItem: $0) }
                expect(items.count == 2, "a file in a dragged folder isn't dragged twice", "\(items.count)")
                let board = NSPasteboard.withUniqueName()
                board.writeObjects(items)
                let takers = board.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver] ?? []
                expect(takers.count == 2, "both are offered as files to come", "\(takers.count)")
                // The receiver takes files only during a real drag: ask as it does.
                for case let item as ZipPromiseProvider in items {
                    guard let promise = item.delegate as? ZipPromise else { continue }
                    let to = drop.appendingPathComponent(promise.filePromiseProvider(item, fileNameForType: item.fileType))
                    promise.operationQueue(for: item).addOperation {
                        promise.filePromiseProvider(item, writePromiseTo: to) { error in
                            let why = error.map { "\($0)" }
                            DispatchQueue.main.async { MainActor.assumeIsolated { note(to, why) } }
                        }
                    }
                }
            },
            when({ dropped.count == 2 && tab?.isBusy == false }) {
                func there(_ path: String) -> String? { try? String(contentsOf: drop.appendingPathComponent(path), encoding: .utf8) }
                let names = (try? fm.contentsOfDirectory(atPath: drop.path).sorted()) ?? []
                expect(dropped.allSatisfy { $0.1 == nil } && there("docs/deep.txt") == "deep\n", "a dragged folder is written where it is dropped", "\(names) \(dropped)")
                expect(there("README.md") == "mine\n" && there("README 2.md") == "read me\n", "a dragged file replaces nothing", "\(names)")
                expect(names.count == 3, "nothing else is left there", "\(names)")
                expect(alerts.isEmpty, "no alert after a drag", alerts.joined(separator: ", "))
                expect((try? Data(contentsOf: zip)) == before, "the zip is unchanged by a drag")
                // Open: text.
                tab?.outline.selectRowIndexes([4], byExtendingSelection: false)
                tab?.openClickedRow(nil)
            },
            when({ app.currentTab != nil && tab?.isBusy == false }) {
                let text = app.currentTab
                expect(text?.text == "read me\n" && text?.doc.untitledName == "README.md" && text?.doc.language == .markdown, "a text file opens with its name and language",
                       "\(text?.doc.untitledName ?? "-")")
                expect(text?.doc.fileURL == nil && text?.doc.isDirty == true, "it is unsaved, so Save asks where")
                expect(copies().isEmpty, "no copy of it is left", "\(copies())")
                let saved = dir.appendingPathComponent("saved.md")
                EditorWindowController.checkSaveAsURL = saved
                expect(text?.saveAs() == true && (try? String(contentsOf: saved, encoding: .utf8)) == "read me\n", "it can be saved")
                tab?.window?.makeKeyAndOrderFront(nil)
                tab?.openClickedRow(nil)
                expect(app.currentTab === text && app.tabs.filter { $0.doc.untitledName == "README.md" }.count == 1, "opened again, its tab comes to the front")
                text?.window?.close()
                tab?.window?.makeKeyAndOrderFront(nil)
                // A picture.
                tab?.outline.selectRowIndexes([3], byExtendingSelection: false)
                tab?.openClickedRow(nil)
            },
            when({ app.imageTabs.count == 1 && tab?.isBusy == false }) {
                let image = app.imageTabs.first, path = image?.fileURL.path ?? ""
                expect(image?.fileURL.lastPathComponent == "pic.png" && copies().count == 1, "a picture opens in its viewer", path)
                expect(!path.isEmpty && access(path, W_OK) != 0, "its copy can't be written to")
                expect(!NSDocumentController.shared.recentDocumentURLs.contains { $0.lastPathComponent == "pic.png" }, "the copy isn't in Open Recent")
                let closed = app.closedTabs.count
                image?.window?.close()
                expect(!fm.fileExists(atPath: path) && copies().isEmpty && app.closedTabs.count == closed, "the copy goes with its tab")
                tab?.window?.makeKeyAndOrderFront(nil)
                // Neither text nor for a viewer.
                tab?.outline.selectRowIndexes([0], byExtendingSelection: false)
                tab?.openClickedRow(nil)
            },
            when({ !alerts.isEmpty }) {
                expect(alerts.count == 1 && alerts[0].contains("blob.bin") && copies().isEmpty && tab?.isBusy == false, "a file Owlink can't show says so", alerts.joined(separator: ", "))
                alerts = []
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
