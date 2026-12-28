import Foundation
import Testing
@testable import CedricCore

/// 0.6.4 explorer: auto-folded chains, the filter index and tree, move
/// plans and tab bookkeeping, and FSEvents coalescing.
private func entry(_ name: String, dir: Bool = false) -> FolderEntry { FolderEntry(name: name, isDirectory: dir) }

/// A model tree from `/`-separated paths ("a/b/" is a folder), every
/// folder listed.
private func model(_ paths: [String]) -> FolderNode {
    let root = FolderNode(root: URL(fileURLWithPath: "/r", isDirectory: true))
    var listing: [String: [FolderEntry]] = ["": []]
    for p in paths {
        let isDir = p.hasSuffix("/")
        let parts = p.split(separator: "/").map(String.init)
        var parent = ""
        for (i, name) in parts.enumerated() {
            let rel = parent.isEmpty ? name : parent + "/" + name
            let dir = i < parts.count - 1 || isDir
            if !(listing[parent]?.contains { $0.name == name } ?? false) { listing[parent, default: []].append(entry(name, dir: dir)) }
            if dir, listing[rel] == nil { listing[rel] = [] }
            parent = rel
        }
    }
    func fill(_ n: FolderNode, _ rel: String) {
        guard let l = listing[rel] else { return }
        n.apply(FolderTree.sorted(l))
        for c in n.children ?? [] where c.isDirectory { fill(c, rel.isEmpty ? c.name : rel + "/" + c.name) }
    }
    fill(root, "")
    return root
}

@Suite struct FolderCompactTests {
    @Test func aSingleFolderChainIsOneRow() throws {
        let root = model(["src/main/java/App.java", "src/main/java/Util.java", "README.md"])
        let src = try #require(root.child(named: "src"))
        #expect(src.compactName == "src/main/java")
        #expect(src.compactTail.name == "java")
        #expect(src.compactTail.children?.map(\.name) == ["App.java", "Util.java"])
        let main = try #require(root.descendant("src/main"))
        #expect(main.isCompactedAway && main.compactHead === src)
        #expect(root.descendant("src/main/java")?.compactHead === src)
        #expect(!src.isCompactedAway, "a top-level row is never folded into the root (it has no row)")
    }

    @Test func aChainStopsAtAFolderWithMoreThanOneEntry() throws {
        let root = model(["a/b/one.txt", "a/b/c/two.txt", "x.txt"])
        let a = try #require(root.child(named: "a"))
        #expect(a.compactName == "a/b", "b holds a file and a folder: the chain ends at b")
        #expect(a.compactTail.children?.map(\.name) == ["c", "one.txt"])
        // c holds one file, not a folder: its own row.
        #expect(root.descendant("a/b/c")?.compactName == "c")
    }

    @Test func aFolderWithOneFileIsNotFolded() throws {
        let root = model(["docs/readme.md"])
        let docs = try #require(root.child(named: "docs"))
        #expect(docs.compactName == "docs" && !docs.foldsChild)
    }

    @Test func anUnlistedOnlyChildFoldsAndIsTheTailToList() throws {
        // src listed, holding only `main`, not listed yet: the row is
        // src/main and main is what to list next.
        let root = FolderNode(root: URL(fileURLWithPath: "/r", isDirectory: true))
        root.apply([entry("src", dir: true)])
        let src = try #require(root.child(named: "src"))
        #expect(src.compactName == "src")
        src.apply([entry("main", dir: true)])
        #expect(src.compactName == "src/main" && !src.compactTail.isLoaded)
    }

    @Test func aChainBreaksWhenAnEntryArrives() throws {
        let root = model(["src/main/App.swift"])
        let src = try #require(root.child(named: "src"))
        #expect(src.compactName == "src/main")
        src.apply(FolderTree.sorted([entry("main", dir: true), entry("Package.swift")]))
        #expect(src.compactName == "src" && !src.foldsChild)
        #expect(src.child(named: "main")?.compactHead === src.child(named: "main"))
    }

    @Test func linksAndUnreadableFoldersAreNeverFolded() throws {
        let root = FolderNode(root: URL(fileURLWithPath: "/r", isDirectory: true))
        root.apply([entry("a", dir: true)])
        let a = try #require(root.child(named: "a"))
        a.apply([FolderEntry(name: "up", isDirectory: true, isSymlink: true)])
        #expect(a.compactName == "a", "a link stays its own row (the loop guard's message)")
        a.apply([entry("locked", dir: true)])
        a.child(named: "locked")?.loadError = "Permission denied"
        #expect(a.compactName == "a")
    }
}

@Suite struct FolderFilterTests {
    private func index(_ paths: [String]) -> FolderIndex {
        var i = FolderIndex()
        for p in paths { i.append(path: p.hasSuffix("/") ? String(p.dropLast()) : p, isDirectory: p.hasSuffix("/")) }
        return i
    }

    @Test func substringIgnoringCaseAndDiacritics() {
        let i = index(["src/", "src/Main.swift", "docs/", "docs/Résumé.md", "notes.txt"])
        #expect(i.matches("main").indexes.map { i.paths[$0] } == ["src/Main.swift"])
        #expect(i.matches("RESUME").indexes.map { i.paths[$0] } == ["docs/Résumé.md"])
        #expect(i.matches("s").total == 5, "src, Main.swift, docs, Résumé.md, notes.txt")
        #expect(i.matches("main", limit: 0).total == 1 && i.matches("main", limit: 0).indexes.isEmpty)
        #expect(i.matches("").total == 0 && i.matches("   ").total == 0)
    }

    @Test func aSlashMatchesThePath() {
        let i = index(["src/", "src/view/", "src/view/List.swift", "test/", "test/view.swift"])
        #expect(i.matches("src/view").indexes.map { i.paths[$0] } == ["src/view", "src/view/List.swift"])
    }

    @Test func theTreeKeepsTheFoldersAboveEachMatch() throws {
        let i = index(["a/", "a/b/", "a/b/target.txt", "a/other.txt", "c/", "c/target.md", "z.txt"])
        let r = FolderFilterResult.make(i, query: "target", rootURL: URL(fileURLWithPath: "/r", isDirectory: true))
        #expect(r.root.children?.map(\.name) == ["a", "c"])
        #expect(r.root.descendant("a")?.children?.map(\.name) == ["b"], "other.txt doesn't match: not shown")
        #expect(r.root.descendant("a/b")?.children?.map(\.name) == ["target.txt"])
        #expect(r.shown == 2 && r.total == 2)
        #expect(Set(r.expand) == ["a", "a/b", "c"])
        #expect(r.expandNodes.map(\.name) == r.expand.map { FolderTree.components($0).last! }, "the same folders, as nodes")
        // Each node's URL is under the real root, so opening it opens the file.
        #expect(r.root.descendant("a/b/target.txt")?.url.path == "/r/a/b/target.txt")
    }

    @Test func aMatchingFolderWithNothingMatchingBelowItIsLeftToList() throws {
        let i = index(["build/", "build/out.o", "src/", "src/build.swift"])
        let r = FolderFilterResult.make(i, query: "build", rootURL: URL(fileURLWithPath: "/r", isDirectory: true))
        let build = try #require(r.root.child(named: "build"))
        #expect(build.isDirectory && !build.isLoaded, "expanding it lists it from disk")
        #expect(r.root.descendant("src")?.children?.map(\.name) == ["build.swift"])
        #expect(!r.expand.contains("build"))
    }

    @Test func theLimitCapsTheTreeNotTheCount() {
        var i = FolderIndex()
        for n in 0..<5000 { i.append(path: "f\(n).txt", isDirectory: false) }
        let r = FolderFilterResult.make(i, query: "f", rootURL: URL(fileURLWithPath: "/r"), limit: 100)
        #expect(r.shown == 100 && r.total == 5000 && r.root.children?.count == 100)
    }

    @Test func buildReadsTheTreeWithTheSidebarsRules() throws {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("cedric-filter-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        for f in ["src/a.swift", "src/deep/b.swift", ".hidden/c.txt", ".git/HEAD", "x/.DS_Store", "App.app/Contents/Info.plist"] {
            let u = root.appendingPathComponent(f)
            try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: u)
        }
        try fm.createSymbolicLink(at: root.appendingPathComponent("src/loop"), withDestinationURL: root)
        let i = FolderIndex.build(root: root, showHidden: false)
        #expect(Set(i.paths) == ["src", "src/a.swift", "src/deep", "src/deep/b.swift", "x", "App.app", "src/loop"])
        #expect(i.isDirectory[i.paths.firstIndex(of: "App.app")!] == false, "a package is a file")
        let all = FolderIndex.build(root: root, showHidden: true)
        #expect(all.paths.contains(".hidden/c.txt") && !all.paths.contains(".git/HEAD") && !all.paths.contains { $0.hasSuffix(".DS_Store") })
        let capped = FolderIndex.build(root: root, showHidden: false, limit: 3)
        #expect(capped.count == 3 && capped.isTruncated)
    }

    #if os(macOS)
    @Test func folderIndexPreservesFileAndFolderAliasesInFilterResults_FIX() throws {
        let root = try makeTree(["docs/note.txt", "links/plain.txt"])
        defer { try? FileManager.default.removeItem(at: root) }
        for (name, path) in [("File Alias", "docs/note.txt"), ("Folder Alias", "docs")] {
            let target = root.appendingPathComponent(path)
            let alias = root.appendingPathComponent("links/" + name)
            try URL.writeBookmarkData(target.bookmarkData(options: .suitableForBookmarkFile), to: alias)
        }

        let index = FolderIndex.build(root: root, showHidden: false)
        let result = FolderFilterResult.make(index, query: "Alias", rootURL: root)
        for path in ["links/File Alias", "links/Folder Alias"] {
            let i = try #require(index.paths.firstIndex(of: path))
            #expect(index.isAlias[i])
            #expect(!index.isDirectory[i])
            let entry = try #require(result.root.descendant(path)?.entry)
            #expect(entry.isAlias)
            #expect(!entry.isDirectory)
        }
        #expect(result.root.child(named: "links")?.entry.isAlias == false)
    }
    #endif

    @Test func folderIndexDoesNotMarkPlainFilesOrSymlinksAsAliases_GUARD() throws {
        let root = try makeTree(["note.txt", "other.txt"])
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link.txt"),
                                                   withDestinationURL: root.appendingPathComponent("note.txt"))
        let index = FolderIndex.build(root: root, showHidden: false)
        let result = FolderFilterResult.make(index, query: ".txt", rootURL: root)
        for path in ["note.txt", "other.txt", "link.txt"] {
            let i = try #require(index.paths.firstIndex(of: path))
            #expect(!index.isAlias[i])
            #expect(result.root.descendant(path)?.entry.isAlias == false)
        }
    }

    /// The filter's own cost on a 50,000-entry index, one keystroke: the
    /// match and the tree for the first 2,000 matches. The app's latency
    /// (keystroke to rows on screen) is measured by the explorer check.
    @Test func fiftyThousandEntriesFilterQuickly() {
        var i = FolderIndex()
        for d in 0..<500 {
            i.append(path: "dir\(d)", isDirectory: true)
            for f in 0..<99 { i.append(path: "dir\(d)/file\(f)_\(d % 7 == 0 ? "match" : "other").swift", isDirectory: false) }
        }
        #expect(i.count == 50_000)
        let t0 = Date()
        let r = FolderFilterResult.make(i, query: "match", rootURL: URL(fileURLWithPath: "/r"))
        let ms = Date().timeIntervalSince(t0) * 1000
        #expect(r.total == 72 * 99 && r.shown == 300)
        #expect(ms < 1_000, "took \(ms) ms")
    }
}

@Suite struct FolderMoveTests {
    private let dest = URL(fileURLWithPath: "/r/dest", isDirectory: true)
    private func u(_ p: String) -> URL { URL(fileURLWithPath: "/r/" + p) }

    @Test func planRefusesIntoItselfCollisionsAndDuplicates() {
        let taken: Set<String> = ["/r/dest/taken.txt"]
        let plan = FolderMove.plan([(u("a.txt"), false), (u("dest"), true), (u("other/taken.txt"), false),
                                    (u("x/same.md"), false), (u("y/same.md"), false), (u("dest/already.txt"), false)],
                                   into: dest, copy: false, exists: { taken.contains($0) })
        #expect(plan.steps.map(\.destination.path) == ["/r/dest/a.txt", "/r/dest/same.md"])
        #expect(plan.refused == [.intoItself("dest"), .nameInUse("taken.txt"), .duplicateName("same.md")])
        #expect(plan.unchanged.map(\.path) == ["/r/dest/already.txt"], "a move into its own folder does nothing")
        // Into a folder inside the dragged one.
        let inner = FolderMove.plan([(u("dest"), true)], into: dest.appendingPathComponent("sub"), copy: false, exists: { _ in false })
        #expect(inner.refused == [.intoItself("dest")] && inner.steps.isEmpty)
    }

    @Test(arguments: [true, false])
    func planRefusesLinkToSourceSubfolder(copy: Bool) throws {
        let fm = FileManager.default
        let root = tempDir()
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent("A", isDirectory: true)
        let sub = source.appendingPathComponent("sub", isDirectory: true)
        let link = root.appendingPathComponent("link")
        try fm.createDirectory(at: sub, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: link, withDestinationURL: sub)

        let plan = FolderMove.plan([(source, true)], into: link, copy: copy)
        #expect(plan.refused == [.intoItself("A")])
        #expect(plan.steps.isEmpty)
    }

    @Test(arguments: ["other", "A-backup"])
    func planAllowsSiblingDestination(named name: String) {
        let destination = u(name)
        let plan = FolderMove.plan([(u("A"), true)], into: destination, copy: true, exists: { _ in false })
        #expect(plan.refused.isEmpty)
        #expect(plan.steps.map(\.destination.path) == [destination.appendingPathComponent("A").path])
    }

    @Test func aCopyIntoItsOwnFolderIsANameClash() {
        let plan = FolderMove.plan([(u("dest/a.txt"), false)], into: dest, copy: true, exists: { $0 == "/r/dest/a.txt" })
        #expect(plan.refused == [.nameInUse("a.txt")] && plan.unchanged.isEmpty)
    }

    @Test func openTabsFollowMovedFilesAndFolders() {
        let steps = [FolderMove.Step(source: u("src"), destination: u("lib/src"), isDirectory: true),
                     FolderMove.Step(source: u("notes.md"), destination: u("docs/notes.md"), isDirectory: false)]
        let open: [URL?] = [u("src/a/b.swift"), nil, u("notes.md"), u("srcx/c.swift"), u("notes.md.bak")]
        let moved = FolderMove.follow(open, through: steps)
        #expect(moved == [0: u("lib/src/a/b.swift"), 2: u("docs/notes.md")])
        // A file step never takes a path below it (it isn't a folder).
        #expect(FolderMove.followed(u("notes.md/x"), through: [steps[1]]) == nil)
    }

    @Test func reversedStepsUndoInReverseOrder() {
        let steps = [FolderMove.Step(source: u("a"), destination: u("b"), isDirectory: false),
                     FolderMove.Step(source: u("c"), destination: u("d"), isDirectory: true)]
        #expect(FolderMove.reversed(steps) == [FolderMove.Step(source: u("d"), destination: u("c"), isDirectory: true),
                                               FolderMove.Step(source: u("b"), destination: u("a"), isDirectory: false)])
    }

    /// On disk: a move keeps the file's bytes and identity (a tab's
    /// unsaved edits live in the tab; the file it saves to is the moved
    /// one), never replaces, and its reverse puts everything back.
    @Test func movesOnDiskNeverReplaceAndUndoRestores() throws {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("cedric-move-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        for f in ["src/a.swift", "dest/keep.txt", "dest/a.swift"] {
            let p = root.appendingPathComponent(f)
            try fm.createDirectory(at: p.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(f.utf8).write(to: p)
        }
        let src = root.appendingPathComponent("src/a.swift"), dest = root.appendingPathComponent("dest", isDirectory: true)
        // The real exists(): a.swift is there, so the plan refuses.
        let clash = FolderMove.plan([(src, false)], into: dest, copy: false)
        #expect(clash.refused == [.nameInUse("a.swift")])
        #expect(throws: (any Error).self) { try FolderMove.move(src, to: dest.appendingPathComponent("a.swift")) }
        #expect(try String(contentsOf: dest.appendingPathComponent("a.swift"), encoding: .utf8) == "dest/a.swift")
        // A folder moved; a tab on a file in it follows.
        let srcDir = root.appendingPathComponent("src", isDirectory: true)
        let plan = FolderMove.plan([(srcDir, true)], into: dest, copy: false)
        #expect(plan.steps.count == 1)
        let id = FolderTree.identity(src.path)
        try FolderMove.move(plan.steps[0].source, to: plan.steps[0].destination)
        let followed = try #require(FolderMove.followed(src, through: plan.steps))
        #expect(followed.path == dest.appendingPathComponent("src/a.swift").path)
        #expect(FolderTree.identity(followed.path) == id, "the same file, not a copy")
        for st in FolderMove.reversed(plan.steps) { try FolderMove.move(st.source, to: st.destination) }
        #expect(try String(contentsOf: src, encoding: .utf8) == "src/a.swift")
        // A copy fails rather than replace.
        #expect(throws: (any Error).self) { try FolderMove.copy(src, to: dest.appendingPathComponent("keep.txt")) }
        #expect(try String(contentsOf: dest.appendingPathComponent("keep.txt"), encoding: .utf8) == "dest/keep.txt")
    }
}

@Suite struct FolderEventsTests {
    @Test func aRootChangeCoversEverything() {
        #expect(FolderEvents.coalesce([.folder("/r/a"), .rootChanged, .subtree("/r")]) == [.rootChanged])
    }

    @Test func repeatsAreOneEventInFirstOrder() {
        #expect(FolderEvents.coalesce([.folder("/r/b"), .folder("/r/a"), .folder("/r/b"), .folder("/r/a")])
                == [.folder("/r/b"), .folder("/r/a")])
    }

    @Test func aSubtreeCoversWhatIsBelowIt() {
        let events: [FolderEvent] = [.folder("/r/src/a"), .folder("/r/src"), .folder("/r/srcx"), .subtree("/r/src/deep"),
                                     .subtree("/r/src"), .folder("/r/docs"), .subtree("/r/src")]
        #expect(FolderEvents.coalesce(events) == [.folder("/r/srcx"), .subtree("/r/src"), .folder("/r/docs")])
    }

    @Test func pathsCompareByBytes() {
        // Two spellings of é (precomposed, decomposed) are two folders on disk.
        #expect(FolderEvents.coalesce([.folder("/r/caf\u{e9}"), .folder("/r/cafe\u{301}")]).count == 2)
    }

    /// A burst of `count` events over 500 folders, plus one subtree; the best
    /// of 5 coalesce times.
    private func timeCoalesce(_ count: Int) -> (seconds: TimeInterval, out: [FolderEvent]) {
        var events: [FolderEvent] = []
        for i in 0..<count { events.append(.folder("/r/d\(i % 500)")) }
        events.append(.subtree("/r/d1"))
        var best = TimeInterval.infinity, out: [FolderEvent] = []
        for _ in 0..<5 {
            let t0 = Date()
            out = FolderEvents.coalesce(events)
            best = min(best, Date().timeIntervalSince(t0))
        }
        return (best, out)
    }

    /// CI: how coalescing scales, not how fast the runner is (a 1 s wall-clock
    /// bound failed at 1.07 s on a shared runner). 100,000 events are 10x the
    /// work of 10,000, so a linear coalesce takes about 10x as long; the bound
    /// is 40x, which a quadratic one (100x) still fails. The base is big enough
    /// to time reliably (a 2,000-event base took 9 ms, so one lucky quiet run
    /// against a loaded large run read 87x, flake-15) and floored at 10 ms.
    @Test(.offPool) func aBurstOfThousandsCoalescesLinearly() {
        let small = timeCoalesce(10_000)
        let large = timeCoalesce(100_000)
        #expect(small.out.count == 500)
        #expect(large.out.count == 500)
        let base = max(small.seconds, 0.01)
        #expect(large.seconds <= base * 40,
                "10,000 events took \(small.seconds) s, 100,000 took \(large.seconds) s (\(large.seconds / base)x, limit 40x)")
    }

    /// Local perf only (OWLINK_PERF=1): the absolute time for 20,000 events.
    /// Not run on CI, where the runner's speed would make it flaky.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["OWLINK_PERF"] == "1"))
    func aBurstOfThousandsCoalescesQuickly() {
        let r = timeCoalesce(20_000)
        #expect(r.out.count == 500)
        #expect(r.seconds < 1, "20,000 events took \(r.seconds) s")
    }
}

/// Review 0.6.4 (MEDIUM): a change that lands while the filter's index is
/// being read must not be lost when that read ends.
@Suite struct FolderIndexRefreshTests {
    @Test func aChangeDuringAReadAsksForAnotherRead() throws {
        var r = FolderIndexRefresh()
        #expect(r.isStale, "no index yet")
        let firstToken = r.start()
        let first = try #require(firstToken)
        let second = r.start()
        #expect(second == nil, "one read at a time")
        r.changed()                                   // FSEvents mid-read
        let again = r.finish(first)
        #expect(again, "the read ended stale: read again")
        #expect(r.isStale && !r.isBuilding)
        let tokenToken = r.start()
        let token = try #require(tokenToken)
        let againAfter = r.finish(token)
        #expect(!againAfter && !r.isStale, "nothing changed during the second read: current")
    }

    @Test func aChangeAfterAReadMarksItStaleWithoutARereadOfItsOwn() throws {
        var r = FolderIndexRefresh()
        let tToken = r.start()
        let t = try #require(tToken)
        let again = r.finish(t)
        #expect(!again && !r.isStale)
        r.changed()
        #expect(r.isStale && !r.isBuilding, "stale until the next keystroke or the debounced rebuild")
    }

    @Test func severalChangesDuringOneReadAskForOneMoreRead() throws {
        var r = FolderIndexRefresh()
        let tToken = r.start()
        let t = try #require(tToken)
        r.changed(); r.changed(); r.changed()
        let again = r.finish(t)
        #expect(again)
        let t2Token = r.start()
        let t2 = try #require(t2Token)
        let again2 = r.finish(t2)
        #expect(!again2)
    }

    /// The interleaving on disk: the first read starts, a file is created
    /// (as an FSEvent would report), the first read's end asks for a
    /// second, and the second read has the file.
    @Test func theRereadIncludesTheChange() throws {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("cedric-refresh-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: root.appendingPathComponent("src"), withIntermediateDirectories: true)
        try Data().write(to: root.appendingPathComponent("src/old.swift"))
        var r = FolderIndexRefresh()
        let tToken = r.start()
        let t = try #require(tToken)
        let firstRead = FolderIndex.build(root: root, showHidden: false)
        try Data().write(to: root.appendingPathComponent("src/new.swift"))
        r.changed()
        #expect(!firstRead.paths.contains("src/new.swift"), "the first read missed it")
        var index = firstRead
        var reads = 1
        if r.finish(t), let t2 = r.start() {
            index = FolderIndex.build(root: root, showHidden: false)
            reads += 1
            let again = r.finish(t2)
            #expect(!again)
        }
        #expect(reads == 2, "the change during the first read caused a second read")
        #expect(index.paths.contains("src/new.swift"), "the final index has the change")
        #expect(!r.isStale)
        #expect(FolderFilterResult.make(index, query: "new", rootURL: root).total == 1)
    }
}

/// 0.6.4: Move to Trash asks first unless "Don't ask again" was
/// checked; the menu title carries an ellipsis while it asks.
@Suite struct FolderTrashPromptTests {
    @Test func theQuestionNamesOneItemOrCountsSeveral() {
        #expect(FolderTrashPrompt.message(names: ["notes.md"]) == "Move “notes.md” to the Trash?")
        #expect(FolderTrashPrompt.message(names: ["a", "b", "c"]) == "Move 3 items to the Trash?")
    }

    @Test func theMenuTitleHasAnEllipsisOnlyWhileItAsks() {
        #expect(FolderTrashPrompt.menuTitle(confirms: true) == "Move to Trash…")
        #expect(FolderTrashPrompt.menuTitle(confirms: false) == "Move to Trash")
    }

    @Test func itAsksUnlessTurnedOff() {
        #expect(FolderTrashPrompt.confirms(nil), "on by default")
        #expect(FolderTrashPrompt.confirms(true))
        #expect(!FolderTrashPrompt.confirms(false))
        #expect(FolderTrashPrompt.defaultsKey == "confirmMoveToTrash")
    }
}

@Suite struct FolderUnfoldTests {
    @Test func unfoldIsOfferedOnFoldedRowsOnly() throws {
        let root = model(["src/main/java/App.java", "docs/readme.md", "a/b/one.txt", "a/b/c/two.txt"])
        let src = try #require(root.child(named: "src"))
        #expect(src.compactAction == .unfold, "src/main/java is a folded row")
        #expect(try #require(root.child(named: "docs")).compactAction == nil, "docs holds a file: not folded")
        let a = try #require(root.child(named: "a"))
        #expect(a.compactName == "a/b" && a.compactAction == .unfold)
        #expect(try #require(root.descendant("a/b/c")).compactAction == nil, "c is a plain row")
    }

    @Test func unfoldSplitsTheChainIntoNestedRowsForThatRowOnly() throws {
        let root = model(["src/main/java/App.java", "a/b/c/x.txt", "z.txt"])
        let src = try #require(root.child(named: "src"))
        let a = try #require(root.child(named: "a"))
        let rows = src.unfoldChain()
        #expect(rows.map(\.name) == ["src", "main", "java"])
        #expect(src.compactName == "src" && src.compactTail === src)
        let main = try #require(root.descendant("src/main"))
        let java = try #require(root.descendant("src/main/java"))
        #expect(!main.isCompactedAway && !java.isCompactedAway)
        #expect(main.compactName == "main" && java.compactName == "java")
        #expect(src.children?.map(\.name) == ["main"] && java.children?.map(\.name) == ["App.java"])
        #expect(src.compactAction == .fold, "an unfolded row offers Fold, not Unfold")
        #expect(a.compactName == "a/b/c", "the other folded rows stay folded")
        #expect(a.compactAction == .unfold)
    }

    @Test func unfoldSurvivesARelisting() throws {
        let root = model(["src/main/java/App.java"])
        let src = try #require(root.child(named: "src"))
        src.unfoldChain()
        // The same listings again (FSEvents): nodes are kept, so is the state.
        for n in [root, src, try #require(root.descendant("src/main"))] {
            n.apply(FolderTree.sorted((n.children ?? []).map(\.entry)))
        }
        #expect(src.compactName == "src")
    }

    @Test func foldMergesTheChainBack() throws {
        let root = model(["src/main/java/App.java"])
        let src = try #require(root.child(named: "src"))
        src.unfoldChain()
        let merged = src.refoldChain()
        #expect(merged.map(\.name) == ["main", "java"])
        #expect(src.compactName == "src/main/java")
        #expect(src.compactAction == .unfold)
    }

    @Test func aRowThatWasNeverFoldedOffersNeitherAction() throws {
        let root = model(["docs/readme.md"])
        let docs = try #require(root.child(named: "docs"))
        #expect(docs.compactAction == nil)
        let merged = docs.refoldChain()
        #expect(merged.isEmpty && docs.compactAction == nil)
    }
}

@Suite struct FolderFilterVisibilityTests {
    @Test func theBoxIsHiddenByDefault() {
        let v = FolderFilterVisibility()
        #expect(!v.isVisible(hasText: false))
    }

    @Test func commandFShowsIt() {
        var v = FolderFilterVisibility()
        v.show()
        #expect(v.isVisible(hasText: false))
    }

    @Test func theButtonTogglesIt() {
        var v = FolderFilterVisibility()
        let first = v.toggle(hasText: false)
        #expect(first && v.isVisible(hasText: false))
        let second = v.toggle(hasText: false)
        #expect(!second && !v.isVisible(hasText: false))
    }

    @Test func textKeepsTheBoxVisibleEvenIfNotRequested() {
        var v = FolderFilterVisibility()
        #expect(v.isVisible(hasText: true))
        let shown = v.toggle(hasText: true)
        #expect(shown, "the button cannot hide a live filter")
        #expect(v.isVisible(hasText: true))
    }

    @Test func escapeHidesIt() {
        var v = FolderFilterVisibility()
        v.show()
        v.escape()
        #expect(!v.isVisible(hasText: false), "Esc clears the text (the caller) and hides the box")
        #expect(v == FolderFilterVisibility())
    }
}
