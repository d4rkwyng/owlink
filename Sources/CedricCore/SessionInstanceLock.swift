import Foundation
import Darwin

/// One Owlink at a time owns a session folder (astra-286).
///
/// Two copies of Owlink (`open -n`, or a second build run beside the
/// installed one) used to share ~/Library/Application Support/Cedric/Session
/// with no lock: each committed its own session.json over the other's, and
/// each save's `pruneBuffers` deleted every buffer file it didn't know, so a
/// draft typed in the other copy was gone when that copy quit.
///
/// The first copy takes an exclusive `flock` on `.instance.lock` in the
/// session folder and keeps it until it exits (the kernel drops it if the
/// process dies). A later copy finds the lock taken and keeps its session in
/// a folder of its own, `<session folder>.instances/<unique>`, so neither
/// copy writes or prunes the other's files. The next launch that owns the
/// main folder takes back what earlier second copies left there
/// (`claimLeftSessions`).
public final class SessionInstanceLock: @unchecked Sendable {
    /// The lock file inside the locked folder.
    public static let lockFileName = ".instance.lock"
    /// Suffix of the folder holding second copies' sessions, beside the main one.
    public static let instancesSuffix = ".instances"

    private let mutex = NSLock()
    private var fd: Int32 = -1

    public init() {}

    deinit { release() }

    /// Whether this process holds its lock now.
    public var isHeld: Bool { mutex.lock(); defer { mutex.unlock() }; return fd >= 0 }

    /// Takes the exclusive lock on `directory` without waiting. True when
    /// this process holds it (already held counts); false when another
    /// process holds it. When the lock file can't be made or locked for
    /// another reason (a read-only folder, say), true: nothing else can
    /// be writing there either, and the store reports its own failures.
    @discardableResult
    public func tryLock(directory: URL) -> Bool {
        mutex.lock(); defer { mutex.unlock() }
        if fd >= 0 { return true }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let path = directory.appendingPathComponent(Self.lockFileName).path
        let f = open(path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard f >= 0 else { return true }
        if flock(f, LOCK_EX | LOCK_NB) == 0 {
            fd = f
            return true
        }
        let busy = errno == EWOULDBLOCK || errno == EAGAIN
        close(f)
        return !busy
    }

    public func release() {
        mutex.lock(); defer { mutex.unlock() }
        guard fd >= 0 else { return }
        flock(fd, LOCK_UN)
        close(fd)
        fd = -1
    }

    /// Where second copies keep their sessions: beside `main`.
    public static func instancesDirectory(for main: URL) -> URL {
        let m = main.standardizedFileURL
        return m.deletingLastPathComponent().appendingPathComponent(m.lastPathComponent + instancesSuffix, isDirectory: true)
    }

    /// A new, empty folder for this second copy's session.
    public static func newSecondaryDirectory(for main: URL) -> URL {
        instancesDirectory(for: main).appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    /// One second copy's session, claimed by the owner of the main folder.
    public struct Claimed: Equatable, Sendable {
        /// Its windows, as it last saved them (empty when it saved none).
        public var windows: [SessionWindow]
        /// Its closed tabs, oldest first.
        public var closedTabs: [SessionTab]
        /// Buffers moved over that no tab of `windows` or `closedTabs` names:
        /// text written before it could commit. Open them as recovered tabs.
        public var unlisted: [UUID]
        /// Buffers moved into the main folder.
        public var moved: [UUID]
    }

    /// Moves every left-behind second copy's session into `store`'s folder.
    /// Call only while holding the main folder's lock, before
    /// `loadForLaunch`.
    ///
    /// A folder still locked belongs to a second copy that is running: left
    /// alone. Each buffer file moves into the main folder and is journaled
    /// there (`writeBuffer`), so a crash before the next commit still brings
    /// it back. The folder goes only once nothing but its lock file is left;
    /// anything that couldn't be moved stays for the next launch.
    public static func claimLeftSessions(into store: SessionStore) -> [Claimed] {
        let fm = FileManager.default
        let root = instancesDirectory(for: store.directory)
        guard let dirs = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { return [] }
        var claimed: [Claimed] = []
        for dir in dirs.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            var st = stat()
            guard lstat(dir.path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR else { continue }
            let lock = SessionInstanceLock()
            guard lock.tryLock(directory: dir) else { continue }
            var c = Claimed(windows: [], closedTabs: [], unlisted: [], moved: [])
            var present = Set<UUID>()
            var complete = true
            let session = (try? Data(contentsOf: dir.appendingPathComponent("session.json")))
                .flatMap { try? JSONDecoder().decode(Session.self, from: $0) }
            let files = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            for f in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where f.pathExtension == "txt" {
                guard let id = UUID(uuidString: f.deletingPathExtension().lastPathComponent) else { continue }
                var fst = stat()
                guard lstat(f.path, &fst) == 0, fst.st_mode & S_IFMT == S_IFREG else { continue }
                present.insert(id)
                // Never over a buffer the main folder already has.
                var dst = stat()
                if lstat(store.bufferURL(id).path, &dst) == 0 { try? fm.removeItem(at: f); continue }
                guard let data = try? Data(contentsOf: f) else { complete = false; continue }
                do {
                    try store.writeBufferData(id, data: data)
                    try? fm.removeItem(at: f)
                    c.moved.append(id)
                } catch {
                    complete = false
                }
            }
            if let session {
                let named = Set(session.windows.flatMap { $0.tabs.map(\.id) } + (session.closedTabs ?? []).map(\.id))
                c.windows = session.windows.filter { !$0.tabs.isEmpty }
                c.closedTabs = session.closedTabs ?? []
                c.unlisted = c.moved.filter { !named.contains($0) }
                // A tab whose buffer an earlier, interrupted claim moved is named already.
            } else {
                c.unlisted = c.moved
            }
            lock.release()
            if complete {
                let left = ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0 != lockFileName }
                // Session bookkeeping (session.json, journals) is spent once its buffers moved.
                for name in left where name == "session.json" || name.hasPrefix("pending-buffers") {
                    try? fm.removeItem(at: dir.appendingPathComponent(name))
                }
                let rest = ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0 != lockFileName }
                if rest.isEmpty {
                    try? fm.removeItem(at: dir.appendingPathComponent(lockFileName))
                    try? fm.removeItem(at: dir)
                }
            }
            if !c.windows.isEmpty || !c.closedTabs.isEmpty || !c.unlisted.isEmpty { claimed.append(c) }
        }
        return claimed
    }
}

extension SessionStore {
    /// Writes a buffer's bytes as they are (moved from another session
    /// folder), journaled like `writeBuffer`.
    func writeBufferData(_ id: UUID, data: Data) throws {
        guard let text = String(data: data, encoding: .utf8) else {
            // Not UTF-8: keep the bytes exactly, unjournaled copies are not an option.
            throw CocoaError(.fileReadInapplicableStringEncoding)
        }
        try writeBuffer(id, text: text)
    }
}

extension SessionStore {
    /// A second copy moves to its own session folder (astra-286), in
    /// `applicationWillFinishLaunching` before anything reads or writes
    /// the store. Only before then: nothing is loaded or written yet.
    public func useDirectoryBeforeLaunch(_ directory: URL) {
        self.directory = directory
    }
}
