import Foundation
import Testing
@testable import CedricCore

/// Drives FolderRevealWalk the way the sidebar does: listings land later,
/// off the walk's own call stack.
private final class WalkHarness {
    let root: FolderNode
    let showHidden: Bool
    var expanded: [String] = []
    var fallbackCalls = 0
    var selected: [String] = []
    var failListings = false
    var selectSucceeds = true
    private var pending: [FolderNode] = []
    var walk: FolderRevealWalk!

    init(rootURL: URL, path: String, showHidden: Bool = false) throws {
        root = FolderNode(root: rootURL)
        self.showHidden = showHidden
        root.apply(try FolderTree.list(rootURL, showHidden: showHidden))
        walk = FolderRevealWalk(root: root, path: path, hooks: .init(
            expand: { [unowned self] in expanded.append($0.name) },
            load: { [unowned self] in pending.append($0) },
            select: { [unowned self] in selected.append($0.name); return selectSucceeds },
            fallback: { [unowned self] in fallbackCalls += 1 }))
    }

    /// Runs the walk, landing each requested listing until nothing is left.
    func run() {
        walk.start()
        while !pending.isEmpty {
            let node = pending.removeFirst()
            if failListings {
                node.loadError = "denied"
                node.apply([])
            } else {
                node.apply((try? FolderTree.list(node.url, showHidden: showHidden)) ?? [])
            }
            walk.listingArrived()
        }
    }
}

@Suite struct FolderRevealWalkTests {
    private func hide(_ url: URL) throws {
        var values = URLResourceValues()
        values.isHidden = true
        var u = url
        try u.setResourceValues(values)
    }

    @Test func aliasUnderHiddenAncestorFallsBackToFinder() throws {
        // The ~/Library/Logs case: the root is "home", Library is hidden, Show Hidden is off.
        let home = try makeTree(["Library/Logs/app.log", "Documents/a.txt"])
        defer { try? FileManager.default.removeItem(at: home) }
        try hide(home.appendingPathComponent("Library"))
        let target = home.appendingPathComponent("Library/Logs", isDirectory: true)
        let request = try #require(FolderAliasOpen.revealRequest(target: target, root: home, filterActive: false))
        let h = try WalkHarness(rootURL: home, path: request.path)
        #expect(h.root.child(named: "Library") == nil)
        h.run()
        #expect(h.fallbackCalls == 1)
        #expect(h.selected.isEmpty)
        #expect(h.walk.result == .fellBack)
    }

    @Test func walkThatCannotCompleteFallsBackExactlyOnce() throws {
        let root = try makeTree(["src/docs/note.txt"])
        defer { try? FileManager.default.removeItem(at: root) }
        // An ancestor that no longer exists.
        let missing = try WalkHarness(rootURL: root, path: "gone/docs")
        missing.run()
        missing.walk.listingArrived()
        missing.walk.timeout()
        #expect(missing.fallbackCalls == 1)
        // A listing that fails: the folder reads empty, so the next row is missing.
        let failing = try WalkHarness(rootURL: root, path: "src/docs")
        failing.failListings = true
        failing.run()
        failing.walk.listingArrived()
        #expect(failing.fallbackCalls == 1)
        // A listing that never lands.
        let hung = try WalkHarness(rootURL: root, path: "src/docs")
        hung.walk.start()
        hung.walk.timeout()
        hung.walk.timeout()
        #expect(hung.fallbackCalls == 1)
        // A row that is missing at the end (the select hook reports false).
        let unselectable = try WalkHarness(rootURL: root, path: "src/docs")
        unselectable.selectSucceeds = false
        unselectable.run()
        #expect(unselectable.fallbackCalls == 1)
    }

    @Test func normalRevealSelectsRowWithoutFallback() throws {
        let root = try makeTree(["src/docs/note.txt"])
        defer { try? FileManager.default.removeItem(at: root) }
        let h = try WalkHarness(rootURL: root, path: "src/docs")
        h.run()
        h.walk.timeout()
        #expect(!h.expanded.isEmpty)
        #expect(h.selected == ["docs"])
        #expect(h.fallbackCalls == 0)
        #expect(h.walk.result == .selected)
    }

    @Test func cancelledWalkNeitherSelectsNorFallsBack() throws {
        let root = try makeTree(["src/docs/note.txt"])
        defer { try? FileManager.default.removeItem(at: root) }
        let h = try WalkHarness(rootURL: root, path: "src/docs")
        h.walk.start()
        h.walk.cancel()
        h.walk.timeout()
        #expect(h.fallbackCalls == 0)
        #expect(h.selected.isEmpty)
    }
}
