import Foundation
import Darwin

/// Stops one `copyItem` when the sidebar copy is cancelled. The flag is
/// lock-protected because the cancel handler and the copy run on different
/// threads. `shouldCopyItemAt` returns false once cancelled, which skips
/// that item and, for a directory, its children, so a cancel stops within
/// a few items. `shouldProceedAfterError` returns false: a real error stops
/// the copy, the same as `copyItem` with no delegate (nothing is overwritten,
/// and a failure is not skipped). A fresh `FileManager` owns this delegate.
/// `FileManager.default` is left alone.
private final class FolderCopyHalt: NSObject, FileManagerDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var itemsSeen = 0
    private var topApproved = false
    private var skipped = false
    /// Test seam: cancel once this many items have been offered to `shouldCopy`.
    private let cancelAfterItems: Int?

    init(cancelAfterItems: Int? = nil) { self.cancelAfterItems = cancelAfterItems }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    /// A new step: forget what the last one saw.
    func beginStep() {
        lock.lock()
        itemsSeen = 0
        topApproved = false
        skipped = false
        lock.unlock()
    }

    /// Whether `copyItem` approved the top-level item of this step (so it
    /// began creating the destination), and whether it skipped anything.
    var stepState: (topApproved: Bool, skipped: Bool) {
        lock.lock()
        defer { lock.unlock() }
        return (topApproved, skipped)
    }

    private func shouldCopy() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        itemsSeen += 1
        if let n = cancelAfterItems, itemsSeen > n { cancelled = true }
        let ok = !cancelled
        if itemsSeen == 1 { topApproved = ok }
        if !ok { skipped = true }
        return ok
    }

    func fileManager(_ fileManager: FileManager, shouldCopyItemAt srcURL: URL, to dstURL: URL) -> Bool {
        shouldCopy()
    }

    func fileManager(_ fileManager: FileManager, shouldCopyItemAtPath srcPath: String, toPath dstPath: String) -> Bool {
        shouldCopy()
    }

    func fileManager(_ fileManager: FileManager, shouldProceedAfterError error: Error, copyingItemAt srcURL: URL, to dstURL: URL) -> Bool {
        false
    }

    func fileManager(_ fileManager: FileManager, shouldProceedAfterError error: Error, copyingItemAtPath srcPath: String, toPath dstPath: String) -> Bool {
        false
    }
}

/// Moving and copying items in the folder sidebar (0.6.4: drag and drop,
/// rename and their undo), and the bookkeeping that keeps open tabs on
/// the files they show. Foundation only.
public enum FolderMove {
    /// One item to move or copy, and where it goes.
    public struct Step: Equatable, Sendable {
        public var source: URL
        public var destination: URL
        public var isDirectory: Bool
        public init(source: URL, destination: URL, isDirectory: Bool) {
            self.source = source; self.destination = destination; self.isDirectory = isDirectory
        }
    }

    /// Why an item can't go where it was dropped.
    public enum Refusal: Equatable, Sendable {
        /// A folder dropped into itself or a folder inside it.
        case intoItself(String)
        /// The destination already has an item of that name (never overwritten).
        case nameInUse(String)
        /// Two of the dragged items have the same name.
        case duplicateName(String)
    }

    public struct Plan: Equatable, Sendable {
        /// What will be moved or copied.
        public var steps: [Step]
        /// Items already in the destination folder (a move there does nothing).
        public var unchanged: [URL]
        public var refused: [Refusal]
        public init(steps: [Step], unchanged: [URL], refused: [Refusal]) {
            self.steps = steps; self.unchanged = unchanged; self.refused = refused
        }
    }

    /// Plans dropping `sources` (with whether each is a folder) into the
    /// folder `destination`. Nothing on disk is changed. `exists` is a
    /// seam for tests (a path in use, a final link not followed).
    public static func plan(_ sources: [(url: URL, isDirectory: Bool)], into destination: URL, copy: Bool,
                            exists: (String) -> Bool = FolderMove.exists) -> Plan {
        var plan = Plan(steps: [], unchanged: [], refused: [])
        var names = Set<FolderTree.PathKey>()
        let dest = destination.standardizedFileURL
        for s in sources {
            let src = s.url.standardizedFileURL
            let name = src.lastPathComponent
            if !copy, FolderTree.relativePath(of: src.deletingLastPathComponent(), in: dest) == "" {
                plan.unchanged.append(src)
                continue
            }
            if s.isDirectory, FolderTree.relativePath(of: dest.resolvingSymlinksInPath(),
                                                      in: src.resolvingSymlinksInPath()) != nil {
                plan.refused.append(.intoItself(name))
                continue
            }
            guard names.insert(FolderTree.PathKey(name)).inserted else {
                plan.refused.append(.duplicateName(name))
                continue
            }
            let to = dest.appendingPathComponent(name, isDirectory: s.isDirectory)
            if exists(to.path) {
                plan.refused.append(.nameInUse(name))
                continue
            }
            plan.steps.append(Step(source: src, destination: to, isDirectory: s.isDirectory))
        }
        return plan
    }

    /// Whether something is at `path` (a dangling link counts).
    public static func exists(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0
    }

    /// Moves `source` to `destination` in one step, never replacing
    /// anything there (`RENAME_EXCL`). Throws the POSIX error (EXDEV for
    /// another volume: the caller copies instead).
    public static func move(_ source: URL, to destination: URL) throws {
        guard renamex_np(source.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: destination.path])
        }
    }

    /// Copies `source` to `destination` (a folder with everything in it);
    /// fails rather than replace an item there.
    public static func copy(_ source: URL, to destination: URL) throws {
        try FileManager.default.copyItem(at: source, to: destination)
    }

    /// How a batch of copies finished. `firstError` is the first failure, so
    /// the sidebar can pass it to `showError` the same way as a synchronous copy.
    public struct CopyOutcome: Sendable {
        public var done: [Step]
        /// One description per failed step, in order.
        public var failures: [String]
        public var firstError: (any Error)?
        /// Steps not finished because the copy was cancelled, including one
        /// cut off midway. A cancel does not delete what was already copied.
        public var cancelled: [Step]
        public init(done: [Step], failures: [String], firstError: (any Error)?, cancelled: [Step]) {
            self.done = done
            self.failures = failures
            self.firstError = firstError
            self.cancelled = cancelled
        }
    }

    /// One item a copy created: where it is, which file it was when made
    /// (device, inode, birth time), and whether the copy of it finished
    /// (`false`: cut off by a cancel or an error, so it is a partial).
    public struct CreatedCopy: Equatable, Sendable {
        public var step: Step
        public var identity: FileIdentity
        public var complete: Bool
        public init(step: Step, identity: FileIdentity, complete: Bool) {
            self.step = step; self.identity = identity; self.complete = complete
        }
    }

    /// `copyAll`'s outcome plus our own record of what it created. Undo and
    /// the partial report use `created`, never "something exists at the path".
    public struct CopyRecord: Sendable {
        public var outcome: CopyOutcome
        public var created: [CreatedCopy]
        public init(outcome: CopyOutcome, created: [CreatedCopy]) { self.outcome = outcome; self.created = created }
    }

    public enum LeftAloneReason: Equatable, Sendable {
        /// Nothing is at the path any more (deleted, or renamed or moved away).
        case missing
        /// Something else is at the path: a different file than the one copied.
        case replaced
    }

    public struct LeftAlone: Equatable, Sendable {
        public var step: Step
        public var reason: LeftAloneReason
        public init(step: Step, reason: LeftAloneReason) { self.step = step; self.reason = reason }
    }

    public struct UndoCheck: Sendable {
        public var safe: [CreatedCopy]
        public var leftAlone: [LeftAlone]
    }

    /// Copies `steps` one after another, off the calling actor.
    ///
    /// A nonisolated async function can still start on the caller's actor
    /// (Swift 6.2 runs it as nonsending until it suspends). The file work
    /// is not in that stretch: it runs on `DispatchQueue.global` and the
    /// result comes back through a continuation. That queue is not the main
    /// actor and not Swift's cooperative pool, so a large folder does not
    /// freeze the UI or stall other tasks. (`Task.detached` would also leave
    /// the caller, and would then block a pool thread for the whole copy.)
    ///
    /// Cancellation is honored between steps and inside one folder. A
    /// cancelled folder copy leaves the already-copied part in place, the
    /// same as a copy that fails midway, and that step is listed in
    /// `cancelled`, not `done`. Nothing is deleted here. Steps not started
    /// because of cancellation are listed in `cancelled` too. Each step is
    /// still `copyItem`, which fails rather than replaces an existing item
    /// and copies a symlink as a link.
    public static func copyAll(_ steps: [Step]) async -> CopyOutcome {
        await copyRecorded(steps).outcome
    }

    /// `copyAll` with a record of what it created, for Undo Copy and the
    /// partial report. A step's destination is recorded only if it was
    /// absent when the step began and `copyItem` approved the top-level item
    /// (so it began creating it); the record holds that item's identity as
    /// the copy left it. A destination that already existed, or that someone
    /// else filled first, is never recorded.
    public static func copyRecorded(_ steps: [Step]) async -> CopyRecord {
        await copyRecorded(steps, cancelAfterItems: nil)
    }

    /// Test seam: `cancelAfterItems` cancels from inside the copy once that
    /// many items were offered to the delegate, so a test cancels mid-folder
    /// without a timer.
    static func copyRecorded(_ steps: [Step], cancelAfterItems: Int?) async -> CopyRecord {
        let halt = FolderCopyHalt(cancelAfterItems: cancelAfterItems)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<CopyRecord, Never>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    cont.resume(returning: copyBlocking(steps, halt: halt))
                }
            }
        } onCancel: {
            halt.cancel()
        }
    }

    /// Whether an exists error (EEXIST) must be treated as "the step's own
    /// destination was already there", so the destination is never claimed.
    /// Only an error that names a path strictly INSIDE the destination (a
    /// name clash among the children of a folder we created) is read as ours.
    /// The paths Foundation puts in this error are not documented (it can
    /// name the source or the destination), so anything else, including no
    /// path, counts as a clash on the destination: the safe answer.
    static func isExistsOnDestination(_ error: Error, _ destination: URL) -> Bool {
        func exists(_ e: NSError) -> Bool {
            (e.domain == NSCocoaErrorDomain && e.code == NSFileWriteFileExistsError)
                || (e.domain == NSPOSIXErrorDomain && e.code == Int(EEXIST))
        }
        let e = error as NSError
        guard exists(e) || ((e.userInfo[NSUnderlyingErrorKey] as? NSError).map(exists) ?? false) else { return false }
        var named: [String] = []
        for key in [NSFilePathErrorKey, "NSDestinationFilePath"] {
            if let p = e.userInfo[key] as? String { named.append(p) }
        }
        if let u = e.userInfo[NSURLErrorKey] as? URL { named.append(u.path) }
        let root = destination.standardizedFileURL.path
        let inside = named.filter { URL(fileURLWithPath: $0).standardizedFileURL.path.hasPrefix(root + "/") }
        // Every path the error names must be inside the destination (and there must be one).
        return inside.isEmpty || inside.count != named.count
    }

    /// One step after another on the calling thread (a background queue).
    private static func copyBlocking(_ steps: [Step], halt: FolderCopyHalt) -> CopyRecord {
        var done: [Step] = []
        var failures: [String] = []
        var firstError: (any Error)?
        var cancelled: [Step] = []
        var created: [CreatedCopy] = []
        let fm = FileManager()
        fm.delegate = halt
        defer { fm.delegate = nil }
        var index = 0
        while index < steps.count {
            if halt.isCancelled {
                cancelled.append(contentsOf: steps[index...])
                break
            }
            let st = steps[index]
            // Ours only if absent now and approved by copyItem (see copyRecorded).
            let absentBefore = !exists(st.destination.path)
            halt.beginStep()
            var failure: (any Error)?
            do {
                try fm.copyItem(at: st.source, to: st.destination)
            } catch {
                failure = error
            }
            let state = halt.stepState
            let complete = failure == nil && !state.skipped
            // A copyItem that succeeded created the destination (it fails rather than
            // replace), even if the path was occupied a moment before the check above.
            let ours = state.topApproved
                && (failure == nil ? true : absentBefore && !(failure.map { isExistsOnDestination($0, st.destination) } ?? false))
            if ours, let id = FileIdentity.of(st.destination) {
                created.append(CreatedCopy(step: st, identity: id, complete: complete))
            }
            if complete {
                done.append(st)
                index += 1
            } else if state.skipped {
                // The delegate refused items because of the cancel.
                cancelled.append(contentsOf: steps[index...])
                break
            } else {
                if firstError == nil { firstError = failure }
                failures.append(failure?.localizedDescription ?? "")
                index += 1
            }
        }
        let outcome = CopyOutcome(done: done, failures: failures, firstError: firstError, cancelled: cancelled)
        return CopyRecord(outcome: outcome, created: created)
    }

    /// The record for an item made by `copy` (the cross-volume move
    /// fallback), taken right after it. Nil if nothing is there.
    public static func recordCopy(_ step: Step) -> CreatedCopy? {
        FileIdentity.of(step.destination).map { CreatedCopy(step: step, identity: $0, complete: true) }
    }

    /// Why `url` is not the item `expected` names, or nil if it is. The
    /// path is never trusted on its own: an item moved or renamed away is
    /// `missing` at its old path, and a different file there is `replaced`.
    public static func identityMismatch(_ url: URL, expected: FileIdentity) -> LeftAloneReason? {
        guard let now = FileIdentity.of(url) else { return .missing }
        return now == expected ? nil : .replaced
    }

    /// Which copies Undo Copy may move to the Trash: only those still the
    /// very item the copy made. Anything else is `leftAlone`, with why.
    public static func verifyForUndo(_ copies: [CreatedCopy]) -> UndoCheck {
        var check = UndoCheck(safe: [], leftAlone: [])
        for c in copies {
            if let why = identityMismatch(c.step.destination, expected: c.identity) {
                check.leftAlone.append(LeftAlone(step: c.step, reason: why))
            } else {
                check.safe.append(c)
            }
        }
        return check
    }

    /// Steps the copy began but did not finish (cancelled midway, or failed
    /// after creating the top-level item), from our record. The user is told
    /// about these; they are not deleted.
    public static func partials(of record: CopyRecord) -> [Step] {
        record.created.filter { !$0.complete }.map(\.step)
    }

    /// Where a file open at `url` is after `steps` moved items: the first
    /// step that holds it (the item itself, or a folder above it), or nil
    /// if none moved it.
    public static func followed(_ url: URL, through steps: [Step]) -> URL? {
        for s in steps {
            if let moved = FolderActions.movedURL(url, from: s.source, to: s.destination, directory: s.isDirectory) {
                return moved
            }
        }
        return nil
    }

    /// The new URL of each of `open` (the files of open tabs) that `steps`
    /// moved, keyed by its index in `open`. A tab's text, its unsaved
    /// edits and its undo stay with the tab: only its URL changes.
    public static func follow(_ open: [URL?], through steps: [Step]) -> [Int: URL] {
        var out: [Int: URL] = [:]
        for (i, u) in open.enumerated() {
            guard let u, let moved = followed(u, through: steps) else { continue }
            out[i] = moved
        }
        return out
    }

    /// The steps that put `steps` back (undo): each destination to its
    /// source, last first.
    public static func reversed(_ steps: [Step]) -> [Step] {
        steps.reversed().map { Step(source: $0.destination, destination: $0.source, isDirectory: $0.isDirectory) }
    }
}
