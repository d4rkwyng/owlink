import AppKit
import CedricCore
import os

/// File › Open Quickly… (⌥⌘O): the folder sidebar's files for the command
/// palette's file mode (QuickOpen.swift in CedricCore has the index and
/// the ranking).
///
/// - **Built on first use**, off the main thread (a serial queue): opening
///   a folder costs nothing until Open Quickly is used in it. The palette
///   shows "Indexing…" until the index lands, then fills in.
/// - **Kept fresh by the sidebar's folder watcher** (FolderWatcher): each
///   changed folder is listed again, not the tree (`FileIndex.refresh`);
///   a folder holding a .gitignore, or coalesced events, re-list the
///   subtree. Changes arriving while a job runs are batched for the next.
/// - While the watcher is stopped, each Open Quickly session re-lists
///   the folder. Typing in the palette searches the current index.
@MainActor
final class QuickOpenFiles {
    let root: URL
    /// The root's real path (FSEvents reports real paths).
    let realRoot: String
    let showHidden: Bool
    private(set) var index: FileIndex?
    private(set) var matcher: FileMatchIndex?
    private var running = false
    /// Folders to list again, by the event's relative path bytes: whether
    /// the whole subtree, and the event-spelled root they are relative to.
    private var pending: FolderTree.PathMap<(recursive: Bool, base: String)> = [:]
    private var pendingFull = false
    private var stale = false
    /// The index (or a refresh of it) landed (the palette shows it).
    var onUpdate: (() -> Void)?
    /// The same, for the `[[` note names (WikiNotes).
    var onIndexLanded: (() -> Void)?
    /// Full builds and folder refreshes done (the checks).
    private(set) var builds = 0, refreshes = 0
    /// How long the last full build took (listing and preparing), in ms.
    private(set) var lastBuildMilliseconds: Double = 0
    /// One per folder: a slow drive's index never holds up another folder's (astra-343).
    private let queue = DispatchQueue(label: "cedric.quick-open", qos: .userInitiated)
    /// Set once this folder is gone (another was opened): its walk stops at the next subfolder.
    private let gone = OSAllocatedUnfairLock(initialState: false)

    init(root: URL, realRoot: String, showHidden: Bool) {
        self.root = root
        self.realRoot = realRoot
        self.showHidden = showHidden
    }

    deinit { gone.withLock { $0 = true } }

    var isIndexing: Bool { running }
    var truncated: Bool { index?.truncated ?? false }

    /// Builds the index if there is none, it went stale, or Open Quickly opens with no watcher running.
    func ensure(openingWithoutWatcher: Bool = false) {
        guard QuickOpen.needsIndexBuild(hasIndex: index != nil, stale: stale,
                                        openingWithoutWatcher: openingWithoutWatcher) else { return }
        if running { pendingFull = true } else { startBuild() }
    }

    /// The watcher stopped: changes are no longer seen.
    func markStale() { stale = true }

    private func startBuild() {
        stale = false
        pendingFull = false
        pending = [:]
        running = true
        let root = root, hidden = showHidden, ref = WeakRef(self), gone = gone
        queue.async {
            let t0 = CACurrentMediaTime()
            let idx = FileIndex.build(root: root, showHidden: hidden, cancelled: { gone.withLock { $0 } })
            if gone.withLock({ $0 }) { return }
            let result = MainBox(value: (idx, FileMatchIndex(paths: idx.paths)))
            let ms = (CACurrentMediaTime() - t0) * 1000
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    ref.value?.lastBuildMilliseconds = ms
                    ref.value?.builds += 1
                    ref.value?.landed(result.value.0, result.value.1)
                }
            }
        }
    }

    private func landed(_ idx: FileIndex, _ m: FileMatchIndex) {
        index = idx
        matcher = m
        running = false
        onUpdate?()
        onIndexLanded?()
        drain()
    }

    /// Runs what queued up while a job ran.
    private func drain() {
        guard !running else { return }
        if pendingFull || stale { startBuild(); return }
        guard !pending.isEmpty, var idx = index else { return }
        // Parents before children: a new folder is walked from its parent.
        let jobs = pending.map { (rel: $0.key, recursive: $0.value.recursive, base: $0.value.base) }.sorted { a, b in
            let da = FolderTree.components(a.rel).count, db = FolderTree.components(b.rel).count
            return da != db ? da < db : a.rel.utf8.lexicographicallyPrecedes(b.rel.utf8)
        }
        pending = [:]
        running = true
        let ref = WeakRef(self), box = MainBox(value: jobs), gone = gone
        queue.async {
            for j in box.value { idx.refresh(j.rel, base: j.base, recursive: j.recursive, cancelled: { gone.withLock { $0 } }) }
            if gone.withLock({ $0 }) { return }
            let result = MainBox(value: (idx, FileMatchIndex(paths: idx.paths)))
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    ref.value?.refreshes += box.value.count
                    ref.value?.landed(result.value.0, result.value.1)
                }
            }
        }
    }

    /// FolderWatcher events (FolderSidebar.handle). Nothing to do until the
    /// index has been asked for.
    func handle(_ changes: [FolderWatcher.Change]) {
        guard index != nil || running else { return }
        // By bytes, else by the root's identity (another spelling of it).
        func rel(_ p: String) -> (rel: String, base: String)? {
            FolderTree.eventRelativePath(p, roots: [URL(fileURLWithPath: realRoot), root])
        }
        for c in changes {
            switch c {
            case .rootChanged: pendingFull = true
            case .folder(let p):
                guard let r = rel(p) else { continue }
                let gitignore = FileManager.default.fileExists(atPath: (p as NSString).appendingPathComponent(".gitignore"))
                pending[r.rel] = (gitignore || pending[r.rel]?.recursive == true, r.base)
            case .subtree(let p):
                if let r = rel(p) { pending[r.rel] = (true, r.base) }
            }
        }
        drain()
    }
}

extension AppDelegate {
    /// File › Open Quickly… (⌥⌘O): the command palette in file mode.
    @objc func openQuicklyMenu(_ sender: Any?) {
        let key = NSApp.keyWindow
        let over = (key is PalettePanel ? nil : key) ?? NSApp.mainWindow
            ?? NSApp.orderedWindows.first { $0.isVisible && !($0 is PalettePanel) && $0.windowController != nil }
        CommandPalette.toggle(over: over, mode: .files)
    }
}

extension FolderSidebar {
    /// The Open Quickly index for this folder (made on first use).
    var quickOpenFiles: QuickOpenFiles {
        if let q = quickOpen, q.showHidden == showHidden { return q }
        let q = QuickOpenFiles(root: rootURL, realRoot: realRoot, showHidden: showHidden)
        quickOpen = q
        return q
    }
}
