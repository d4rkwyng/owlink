import Foundation

/// The iOS app's save rules ("Save automatically" on or off), as pure
/// decisions the app and the tests share.
public enum SavePolicy {
    /// UIDocument's autosave (its timer, going to the background, closing)
    /// saves only with the setting on and something to save, and not again
    /// after a save failed for a reason that can't change until the text or
    /// the encoding does (a character the encoding can't hold): it would
    /// only fail again.
    public static func shouldAutosave(saveAutomatically: Bool, hasUnsavedChanges: Bool,
                                      blockedUntilEdited: Bool = false) -> Bool {
        saveAutomatically && hasUnsavedChanges && !blockedUntilEdited
    }

    public enum CloseAction: Equatable, Sendable {
        /// Close at once (autosave saves first when it is on).
        case close
        /// Ask Save / Don't Save / Cancel.
        case ask
    }

    public static func onClose(saveAutomatically: Bool, hasUnsavedChanges: Bool) -> CloseAction {
        !saveAutomatically && hasUnsavedChanges ? .ask : .close
    }

    /// The explicit Save button in the bar: only with autosave off.
    public static func showsSaveButton(saveAutomatically: Bool) -> Bool { !saveAutomatically }
}

/// Whether a save may write now, given a pending Keep Mine / Use Theirs choice and a save
/// already writing. The iOS document and the tests both call this.
public enum SaveGate {
    public enum Trigger: Equatable, Sendable {
        /// UIDocument's timer, going to the background, closing.
        case autosave
        /// The person asked (Save, Close alert's Save).
        case explicit
    }

    public enum Decision: Equatable, Sendable {
        case write
        /// A save is writing: run once it is done, from the text as it is then (never dropped).
        case waitForInFlight
        /// The other version is on disk and the person has not chosen: write nothing; the text
        /// stays unsaved (Edited mark, recovery copy) until Keep Mine. Never reported as saved.
        case holdForConflict
    }

    /// The conflict check comes first: no save, autosave or explicit, writes over a version the
    /// person is still choosing between, even if it would have waited for another save. An
    /// explicit Save is held visibly (the chooser comes forward), never silently.
    public static func decide(trigger: Trigger, conflictPending: Bool, saveInFlight: Bool) -> Decision {
        // SAVEGATE-DECIDE
        if conflictPending { return .holdForConflict }
        if saveInFlight { return .waitForInFlight }
        return .write
    }

    /// Saves that waited for the one in flight: the trigger of the single save to run now
    /// (the latest text covers all of them), nil when none should write.
    public static func resave(after waiting: [Trigger], conflictPending: Bool) -> Trigger? {
        // SAVEGATE-RESAVE
        if conflictPending { return nil }
        if waiting.contains(.explicit) { return .explicit }
        if waiting.contains(.autosave) { return .autosave }
        return nil
    }
}

/// When the next recovery write may happen: at most one every `interval`
/// seconds, and at once if the last was longer ago than that.
public enum RecoveryThrottle {
    public static let interval: TimeInterval = 3

    /// Seconds to wait before writing, given the time since the last write
    /// (nil: none yet).
    public static func delay(sinceLastWrite: TimeInterval?, interval: TimeInterval = interval) -> TimeInterval {
        guard let s = sinceLastWrite, s >= 0, s < interval else { return 0 }
        return interval - s
    }
}

/// One document's unsaved text, written while it has unsaved changes so a
/// crash or a forced quit doesn't lose it.
public struct RecoveryRecord: Codable, Equatable, Sendable {
    public var documentPath: String
    public var displayName: String
    /// A bookmark to the document, to find it again after a relaunch.
    public var bookmark: Data?
    public var savedAt: Date
    public var text: String
    public var encoding: TextEncoding
    public var lineEnding: LineEnding
    /// The file's device and inode when the draft was written (`identity(of:)`); nil in older records.
    public var fileIdentity: String?
    /// Which writer (one editor, one session) wrote this draft; nil in older records. A draft is replaced in place
    /// without a check only by the writer that wrote it (astra-829).
    public var writerToken: String?
    /// Whether each line kept its own ending (a file that mixes them, until one is chosen); nil in older records.
    public var mixedLineEndings: Bool?
    private var mixedBreaks: MixedBreaks?

    /// `LineBreaks` as stored.
    private struct MixedBreaks: Codable, Equatable, Sendable {
        var dominant: LineEnding
        var others: [Int]
    }

    /// The breaks of `text` when it mixes them (nil: every one is `lineEnding`, or an older record).
    public var lineBreaks: LineBreaks? {
        guard mixedLineEndings == true else { return nil }
        return mixedBreaks.map { LineBreaks(dominant: $0.dominant, others: $0.others) }
    }

    public init(documentPath: String, displayName: String, bookmark: Data?, savedAt: Date, text: String,
                encoding: TextEncoding, lineEnding: LineEnding, fileIdentity: String? = nil, writerToken: String? = nil,
                mixedLineEndings: Bool? = nil, lineBreaks: LineBreaks? = nil) {
        self.mixedLineEndings = mixedLineEndings
        self.mixedBreaks = mixedLineEndings == true ? lineBreaks.map { MixedBreaks(dominant: $0.dominant, others: $0.others) } : nil
        self.fileIdentity = fileIdentity
        self.writerToken = writerToken
        self.documentPath = documentPath
        self.displayName = displayName
        self.bookmark = bookmark
        self.savedAt = savedAt
        self.text = text
        self.encoding = encoding
        self.lineEnding = lineEnding
    }

    /// Worth offering: written after the document was last changed on disk
    /// (a document saved since, here or elsewhere, wins). No date for the
    /// document (it is gone or unreadable): offer it.
    public func isNewer(thanDocumentModified modified: Date?) -> Bool {
        guard let modified else { return true }
        return savedAt > modified
    }

    /// The file's device and inode (nil if it can't be read), for `fileIdentity`.
    public static func identity(of url: URL) -> String? {
        var st = stat()
        guard stat(url.path, &st) == 0 else { return nil }
        return "\(st.st_dev):\(st.st_ino)"
    }

    /// Whether the document at a URL is the file this record was made for.
    public enum FileMatch: Equatable, Sendable {
        /// The record's file identity matches, or its fresh (not stale) bookmark leads to this very path.
        case same
        /// The record's identity or bookmark leads to another file: the file at the old path is a different one.
        case different
        /// Not known to be the same file: no identity and no bookmark, a bookmark that no longer resolves, or a
        /// stale one (the file it was made for was replaced or moved, and it follows the path). Never offered for
        /// restore, like `canRestore` (astra-829, astra-878).
        case unknown
    }

    /// Matches by the bookmark (file identity), not only by the path.
    public func fileMatch(for url: URL) -> FileMatch { fileMatch(for: url, identity: RecoveryRecord.identity) }

    /// `identity`: tests only.
    func fileMatch(for url: URL, identity: (URL) -> String?) -> FileMatch {
        // Device and inode as recorded with the draft: another file at the same path has others. A file that can't
        // be looked at now is not known to be the same, whatever the bookmark says (as in canRestore, astra-881).
        if let fileIdentity {
            guard let now = identity(url) else { return .unknown }
            return fileIdentity == now ? .same : .different
        }
        guard let bookmark else { return .unknown }
        var stale = false
        guard let target = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI], relativeTo: nil,
                                    bookmarkDataIsStale: &stale) else { return .unknown }
        func key(_ u: URL) -> String { u.resolvingSymlinksInPath().standardizedFileURL.path }
        if key(target) != key(url) { return .different }
        // A stale bookmark that still resolves to this path may lead to a different file there (deleted and
        // recreated, renamed over): not known to be the same (astra-878; same rule as canRestore).
        return stale ? .unknown : .same
    }

    /// Whether a launch Restore may put this draft into the file at `url`: the file is the one the draft
    /// was made for (its device and inode). Another file at the same
    /// path, including one that replaced it atomically, is not: the text is offered for Copy Text instead (astra-647).
    public func canRestore(into url: URL) -> Bool {
        if let fileIdentity { return RecoveryRecord.identity(of: url) == fileIdentity }
        // No identity (a 0.7.1 draft): unknown, so only a bookmark that leads to this very path, and is not stale,
        // allows it (astra-829). A bookmark whose file was deleted and recreated, replaced by a rename or moved away
        // still resolves to the path, but to the other file there, and says stale; any doubt (stale, cannot resolve,
        // no bookmark) means no restore: the text is offered for Copy Text instead.
        guard let bookmark else { return false }
        var stale = false
        guard let target = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI], relativeTo: nil,
                                    bookmarkDataIsStale: &stale), !stale else { return false }
        func key(_ u: URL) -> String { u.resolvingSymlinksInPath().standardizedFileURL.path }
        return key(target) == key(url)
    }

    /// What the launch scan does with a record.
    public enum LaunchDisposition: Equatable, Sendable {
        case offer, clear
    }

    /// `diskText`: the file's text as read now, nil if it couldn't be read. `diskFormat` and `diskBreaks`: its
    /// encoding and line endings (nil: only the text is compared).
    public func launchDisposition(documentModified modified: Date?, diskText: String?, diskFormat: FormatChange.Format? = nil,
                                  diskBreaks: LineBreaks? = nil) -> LaunchDisposition {
        if isNewer(thanDocumentModified: modified) { return .offer }
        // A later timestamp says only that the file was written, not what it holds.
        guard let diskText else { return .offer }
        guard (diskText as NSString).isEqual(to: text) else { return .offer }
        guard let diskFormat else { return .clear }
        return writesSameBytes(as: diskFormat, breaks: diskBreaks) ? .clear : .offer
    }

    /// Whether saving this draft writes what a file with the same text in `format` holds: an encoding, BOM or
    /// line ending chosen and not yet saved is an unsaved change too.
    private func writesSameBytes(as format: FormatChange.Format, breaks: LineBreaks?) -> Bool {
        let fileBreaks = format.mixedLineEndings ? breaks : nil
        var ours = lineBreaks
        // An older record doesn't say whether the file mixed its endings: take it as the file is.
        if mixedLineEndings == nil, lineEnding == format.lineEnding { ours = fileBreaks }
        if encoding == format.encoding, lineEnding == format.lineEnding, ours == fileBreaks { return true }
        guard let mine = TextCodec.encodeDocument(text, encoding: encoding, lineEnding: lineEnding, lineBreaks: ours) else { return false }
        return mine == TextCodec.encodeDocument(text, encoding: format.encoding, lineEnding: format.lineEnding, lineBreaks: fileBreaks)
    }
}

/// The recovery files: one per document, in a private folder (0700, kept
/// out of backups), each written atomically (a 0600 temp file renamed over
/// the old one), so a crash mid-write leaves the previous copy intact.
///
/// Every store value on the same folder shares one lock: a read that sets
/// an unreadable file aside, a write and a clear of that folder run one at
/// a time, so a set-aside never moves (or unlinks) a copy a writer has
/// just put under the live name.
public struct RecoveryStore: Sendable {
    public let directory: URL
    /// The outermost folder on the store's path whose entry first use
    /// flushes even if it was there already (default: the store's parent).
    public let durableFrom: URL

    /// Check builds only: runs with the folder locked, after a file's bytes
    /// were read and found unreadable and before they are set aside.
    public var checkBeforeSetAside: (@Sendable (URL) -> Void)?
    /// Check builds only: reading a recovery file fails though it is there
    /// (an I/O error).
    public var checkFailRead = false
    /// Check builds only: asked at every read attempt of a recovery file;
    /// true fails that attempt with an I/O error (a transient fault).
    public var checkReadFault: (@Sendable () -> Bool)?
    /// Check builds only: setting a file aside fails (it stays where it is).
    public var checkFailSetAside = false
    /// Check builds only: lstat of a recovery file fails with this errno
    /// (ENOENT: it is missing; anything else: an error, not absence).
    public var checkStatErrno: Int32?
    /// Check builds only: runs when this value finds the folder locked by
    /// another thread, just before it waits for the lock.
    public var checkLockContended: (@Sendable () -> Void)?
    /// Check builds only: runs in write, with the folder locked, after the
    /// live file was decoded as another document's record and before it is
    /// set aside.
    public var checkForeignRecordFound: (@Sendable (URL) -> Void)?

    public init(directory: URL, durableFrom: URL? = nil) {
        self.directory = directory
        self.durableFrom = durableFrom ?? directory.deletingLastPathComponent()
    }

    /// The state every store value on one folder shares: its lock, and the
    /// folders made for it whose entry flush failed (flushed again before a
    /// write counts).
    private final class Folder: @unchecked Sendable {
        let lock = NSRecursiveLock()
        var unconfirmed = Set<String>()

        private static let registryLock = NSLock()
        nonisolated(unsafe) private static var registry: [String: Folder] = [:]

        static func of(_ dir: URL) -> Folder {
            let key = dir.standardizedFileURL.path
            registryLock.lock(); defer { registryLock.unlock() }
            if let f = registry[key] { return f }
            let f = Folder()
            registry[key] = f
            return f
        }
    }

    private var folder: Folder { Folder.of(directory) }

    private func locked<T>(_ body: (Folder) throws -> T) rethrows -> T {
        let f = folder
        if !f.lock.try() {
            if DevEnvironment.checksEnabled, let hook = checkLockContended { hook() }
            f.lock.lock()
        }
        defer { f.lock.unlock() }
        return try body(f)
    }

    /// The file for a document path: a stable hash of the path (the record
    /// inside says which document it is).
    public func fileURL(forDocumentPath path: String) -> URL {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in path.utf8 { h = (h ^ UInt64(b)) &* 0x0000_0100_0000_01b3 }
        return directory.appendingPathComponent(String(format: "%016llx", h) + ".recovery")
    }

    /// Writes `record` durably. The folder and any missing parents are made
    /// one at a time, each new entry flushed through its parent (from
    /// `durableFrom` down, as the session store does): a failed flush fails
    /// the write, and a retry flushes them again, so no write is acknowledged
    /// in a folder whose path may not be on the disk. `make` runs on every
    /// write, so a replacement at the folder path is checked again.
    /// A live copy is read first, as a reader would: one that is there but
    /// can't be read or decoded is set aside before the new one replaces
    /// it, and if it can't be, the write fails and leaves it. A readable
    /// record of another document under this name (the name is a hash)
    /// is kept the same way, set aside as `foreign-`.
    public func write(_ record: RecoveryRecord, durable: Bool = true, failSync: Bool = false,
                      syncFolder: ((String) throws -> Void)? = nil) throws {
        let sync = syncFolder ?? PrivateDirectory.syncFolder
        try locked { f in
            try PrivateDirectory.make(directory, root: directory, durableFrom: durableFrom,
                                      unconfirmed: &f.unconfirmed, syncParent: sync)
            PrivateDirectory.excludeFromBackup(directory)
            let url = fileURL(forDocumentPath: record.documentPath)
            let kept: Bool
            switch live(url) {
            case .kept: kept = true
            case .record(let r) where r.documentPath != record.documentPath
                    || RecoveryStore.otherFile(r, than: record):
                if DevEnvironment.checksEnabled, let hook = checkForeignRecordFound { hook(url) }
                kept = setAsideDamaged(at: url, kind: "foreign") == nil
            case .record, .none: kept = false
            }
            if kept {
                throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: url.path])
            }
            let data = try PropertyListEncoder().encode(record)
            try PrivateDirectory.writePrivateFile(data, to: url, durable: durable, failSync: failSync, syncFolder: sync)
        }
    }

    /// The records are not known to be for the same file (device and inode differ, or only one has one): the
    /// same path may now hold another file (moved away, or replaced), so the live draft is that file's (astra-559).
    private static func otherFile(_ live: RecoveryRecord, than new: RecoveryRecord) -> Bool {
        // The writer that wrote the live draft replaces it in place, whatever the file's identity says (its file may
        // have been rewritten, or be gone): nothing piles up. Any other writer needs identities that are known and equal;
        // no identity is unknown, not the same (astra-829), so that draft is set aside (once: after it the live
        // draft is the new writer's own).
        if let t = live.writerToken, t == new.writerToken { return false }
        if let a = live.fileIdentity, let b = new.fileIdentity { return a != b }
        return true
    }

    /// Absent only for a confirmed ENOENT; any other lstat error is not
    /// absence (the entry may be there).
    private enum Entry { case absent, present, unknown }

    private func entry(_ url: URL) -> Entry {
        var st = stat()
        let err: Int32
        if DevEnvironment.checksEnabled, let e = checkStatErrno {
            err = e
        } else if lstat(url.path, &st) == 0 {
            return .present
        } else {
            err = errno
        }
        return err == ENOENT ? .absent : .unknown
    }

    /// The file's bytes, read (not only opened).
    private func bytes(of url: URL) throws -> Data {
        let fd = open(url.path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        // Opened, then the read fails (a dying disk).
        if DevEnvironment.checksEnabled, checkFailRead || checkReadFault?() == true { throw POSIXError(.EIO) }
        return try handle.readToEnd() ?? Data()
    }

    /// Moves an unreadable recovery file aside, next to it
    /// (`*.recovery.unreadable-<date>`; another document's record:
    /// `kind` "foreign"), so a later launch can still look at the bytes
    /// and a new write can use the original name. Copied there if it
    /// can't be moved. Returns the new URL, or nil if there was no file
    /// or it couldn't be kept.
    @discardableResult
    public func setAsideDamaged(at url: URL, kind: String = "unreadable", now: Date = Date()) -> URL? {
        locked { _ in
            let fm = FileManager.default
            guard entry(url) != .absent, !(checkFailSetAside && DevEnvironment.checksEnabled) else { return nil }
            let stamp = ISO8601DateFormatter().string(from: now).replacingOccurrences(of: ":", with: "")
            func dest(_ tag: String) -> URL { url.appendingPathExtension("\(kind)-\(tag)") }
            var next = dest(stamp)
            var n = 0
            while fm.fileExists(atPath: next.path) {
                n += 1
                next = dest("\(stamp)-\(n)")
            }
            do {
                try fm.moveItem(at: url, to: next)
                return next
            } catch {
                do {
                    try fm.copyItem(at: url, to: next)
                    try? fm.removeItem(at: url)
                    return entry(url) == .absent ? next : nil
                } catch {
                    return nil
                }
            }
        }
    }

    private enum Live {
        /// Nothing under the live name (a confirmed ENOENT), or it was set aside.
        case none
        case record(RecoveryRecord)
        /// Unreadable, and it couldn't be set aside: still under the live name.
        case kept
    }

    /// The live file at `url`, with the folder locked: read and decoded, or
    /// (there, or not confirmed missing, but unreadable or undecodable) set
    /// aside. Readers, write and clear all go through this.
    private func live(_ url: URL) -> Live {
        locked { _ in
            switch entry(url) {
            case .absent: return .none
            case .present:
                // One retry: a transient read error is not a damaged file.
                var data: Data?
                for _ in 0..<2 {
                    data = try? bytes(of: url)
                    if data != nil { break }
                }
                guard let data else {
                    // Gone since (ENOENT on open): nothing to keep.
                    if entry(url) == .absent { return .none }
                    // An I/O error, not a decode failure: the bytes may be fine.
                    // Leave the file where it is, to be offered next time.
                    return .kept
                }
                if let r = try? PropertyListDecoder().decode(RecoveryRecord.self, from: data) { return .record(r) }
            case .unknown:
                // lstat failed for a reason other than absence: an I/O error.
                return .kept
            }
            if DevEnvironment.checksEnabled, let hook = checkBeforeSetAside { hook(url) }
            return setAsideDamaged(at: url) != nil || entry(url) == .absent ? .none : .kept
        }
    }

    /// A readable record from `url`, or nil. A file that is there but
    /// can't be read or decoded is set aside, not deleted and not left
    /// under the live name.
    private func record(fromFile url: URL) -> RecoveryRecord? {
        if case .record(let r) = live(url) { return r }
        return nil
    }

    public func read(documentPath path: String) -> RecoveryRecord? {
        guard let r = record(fromFile: fileURL(forDocumentPath: path)), r.documentPath == path else { return nil }
        return r
    }

    /// The record for `path` if it is newer than the document on disk.
    public func pending(documentPath path: String, documentModified: Date?) -> RecoveryRecord? {
        guard let r = read(documentPath: path), r.isNewer(thanDocumentModified: documentModified) else { return nil }
        return r
    }

    /// The record for the file at `url`: found by its path, but offered only for a file known to be the one the
    /// draft was made for (`fileMatch == .same`, the rule of `canRestore`). A different file at the path, or one
    /// not known to be the same (no identity and no fresh bookmark), is not offered; the record is kept.
    public func pending(for url: URL, documentModified: Date?) -> RecoveryRecord? {
        guard let r = pending(documentPath: url.standardizedFileURL.path, documentModified: documentModified),
              r.fileMatch(for: url) == .same else { return nil }
        return r
    }

    /// Reopening the last document: the draft to offer for the file at `url`, whose text the
    /// reopen has already loaded (nil: it could not be read or decoded).
    /// A record of another file at the path, or of one not known to be this file (no identity and no fresh
    /// bookmark: astra-878), is left alone and kept: the launch scan offers its text for Copy Text. Otherwise the record's own disposition decides
    /// (`launchDisposition`): a draft whose text differs is offered whatever the dates say, one the file
    /// already holds is cleared quietly, and unknown text (nil) is offered and kept.
    public func settleAtReopen(for url: URL, documentModified: Date?, loadedText: String?, loadedFormat: FormatChange.Format? = nil,
                               loadedBreaks: LineBreaks? = nil) -> RecoveryRecord? {
        guard let r = read(documentPath: url.standardizedFileURL.path), r.fileMatch(for: url) == .same else { return nil }
        guard r.launchDisposition(documentModified: documentModified, diskText: loadedText, diskFormat: loadedFormat,
                                  diskBreaks: loadedBreaks) == .clear else { return r }
        clear(documentPath: r.documentPath, onlyIfSavedAt: r.savedAt)
        return nil
    }

    /// Opening the file at `url`, which replaced the one a draft at this path was made for: that draft, so its
    /// text can be copied (never restored into this file, see `settleAtReopen`). A draft whose text this file
    /// already holds is cleared quietly. One only not known to be this file's waits for the launch scan.
    public func draftOfReplacedFile(at url: URL, loadedText: String?) -> RecoveryRecord? {
        guard let r = read(documentPath: url.standardizedFileURL.path), r.fileMatch(for: url) == .different else { return nil }
        guard let loadedText, (loadedText as NSString).isEqual(to: r.text) else { return r }
        clear(documentPath: r.documentPath, onlyIfSavedAt: r.savedAt)
        return nil
    }

    /// The launch scan's decision for `r`, with the file at `url` (nil: not found).
    /// Returns true if it is still to be offered; a record is cleared here only
    /// once its text is known to be what the file holds.
    public func settleAtLaunch(_ r: RecoveryRecord, at url: URL?) -> Bool {
        guard let url else { return true }
        let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        let disk = (try? Data(contentsOf: url)).flatMap { TextCodec.decode($0) }
        guard r.launchDisposition(documentModified: modified, diskText: disk?.text,
                                  diskFormat: disk.map { .init(encoding: $0.encoding, lineEnding: $0.lineEnding, mixedLineEndings: $0.mixedLineEndings) },
                                  diskBreaks: disk?.lineBreaks) == .clear else { return true }
        clear(documentPath: r.documentPath, onlyIfSavedAt: r.savedAt)
        return false
    }

    /// A draft set aside as another file's (`*.recovery.foreign-*`), with where it is.
    public struct SetAsideDraft: Equatable, Sendable {
        public let url: URL
        public let record: RecoveryRecord

        public init(url: URL, record: RecoveryRecord) {
            self.url = url
            self.record = record
        }
    }

    /// The readable drafts set aside as `foreign-` (their file was moved or replaced, astra-559/650), newest
    /// first. Read only: nothing is moved or deleted here.
    public func foreignDrafts() -> [SetAsideDraft] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.lastPathComponent.contains(".recovery.foreign-") }
            .compactMap { url -> SetAsideDraft? in
                guard let data = try? locked({ _ in try bytes(of: url) }),
                      let r = try? PropertyListDecoder().decode(RecoveryRecord.self, from: data) else { return nil }
                return SetAsideDraft(url: url, record: r)
            }
            .sorted { $0.record.savedAt > $1.record.savedAt }
    }

    /// Deletes one set-aside draft, after the user chose to discard it or copied its text.
    public func discard(_ draft: SetAsideDraft) {
        locked { _ in
            guard draft.url.lastPathComponent.contains(".recovery.foreign-") else { return }
            try? FileManager.default.removeItem(at: draft.url)
        }
    }

    /// Every readable record, newest first.
    public func all() -> [RecoveryRecord] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "recovery" }
            .compactMap { record(fromFile: $0) }
            .sorted { $0.savedAt > $1.savedAt }
    }

    /// Deletes the copy for `path` only if it is still the one saved at
    /// `savedAt` (the one an offer showed): a newer draft written since,
    /// by another window, is left.
    public func clear(documentPath path: String, onlyIfSavedAt savedAt: Date) {
        clear(documentPath: path, onlyIfSavedAtOneOf: [savedAt])
    }

    /// As above, for a writer whose newest record may not have reached the disk.
    public func clear(documentPath path: String, onlyIfSavedAtOneOf savedAt: [Date]) {
        locked { _ in
            let url = fileURL(forDocumentPath: path)
            guard case .record(let r) = live(url), r.documentPath == path, savedAt.contains(r.savedAt) else { return }
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Deletes the copy for `path` once it has been read: one that can't
    /// be read is set aside instead (or, if it can't be, left), never
    /// deleted unseen. Another document's record under this name is left.
    public func clear(documentPath path: String) {
        locked { _ in
            let url = fileURL(forDocumentPath: path)
            guard case .record(let r) = live(url), r.documentPath == path else { return }
            try? FileManager.default.removeItem(at: url)
        }
    }
}

/// Closing an editor whose save failed: the unsaved text goes to the
/// recovery store first, and the editor may close only once that write is
/// confirmed. A failed write (a full disk) keeps the editor open with its text.
public enum RecoveryClose {
    public enum Outcome: Equatable, Sendable {
        case dismiss, stayOpen

        /// What the editor does with its text afterwards. `.stayOpen` leaves
        /// a closed document under the text, so typing would go nowhere:
        /// the text view is read-only and the user is offered Copy All and Share.
        public var state: ClosedUnsavedState {
            self == .stayOpen ? ClosedUnsavedState(textEditable: false, offersCopyAll: true, offersShare: true)
                              : ClosedUnsavedState(textEditable: true, offersCopyAll: false, offersShare: false)
        }
    }

    /// The editor's state after the close: see `Outcome.state`.
    public struct ClosedUnsavedState: Equatable, Sendable {
        public let textEditable: Bool
        public let offersCopyAll: Bool
        public let offersShare: Bool
    }

    /// Text over this many UTF-8 bytes is written off the main thread, and
    /// the close waits for it there, rather than blocking the UI.
    public static let mainThreadWriteLimit = 2 * 1024 * 1024

    public static func writesOffMain(_ record: RecoveryRecord) -> Bool {
        record.text.utf8.count > mainThreadWriteLimit
    }

    /// Runs `write` (retrying once); `.dismiss` only if it succeeded.
    public static func keepCopy(of record: RecoveryRecord, write: (RecoveryRecord) throws -> Void) -> Outcome {
        for _ in 0..<2 {
            if (try? write(record)) != nil { return .dismiss }
        }
        return .stayOpen
    }
}

/// A private copy of a document's bytes as opened, for Revert to Opened
/// Version. Kept in Caches (kept out of backups too), deleted when the
/// document closes, and not kept for files over `maxBytes`.
public struct RevertStore: Sendable {
    public static let maxBytes = 20 * 1024 * 1024

    public enum Kept: Equatable, Sendable {
        case kept
        /// Over the cap: nothing written.
        case tooLarge(bytes: Int)
        case failed
    }

    public let directory: URL
    public let maxBytes: Int

    public init(directory: URL, maxBytes: Int = RevertStore.maxBytes) {
        self.directory = directory
        self.maxBytes = maxBytes
    }

    public func fileURL(id: String) -> URL { directory.appendingPathComponent(id + ".opened") }

    @discardableResult
    public func keep(_ data: Data, id: String) -> Kept {
        guard data.count <= maxBytes else { return .tooLarge(bytes: data.count) }
        do {
            try PrivateDirectory.make(directory, root: directory)
            PrivateDirectory.excludeFromBackup(directory)
            try PrivateDirectory.writePrivateFile(data, to: fileURL(id: id))
            return .kept
        } catch {
            return .failed
        }
    }

    public func load(id: String) -> Data? { try? Data(contentsOf: fileURL(id: id)) }

    public func clear(id: String) { try? FileManager.default.removeItem(at: fileURL(id: id)) }

    /// At launch no document is open: copies left by a crash go.
    public func clearAll() {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for f in files where f.pathExtension == "opened" { try? FileManager.default.removeItem(at: f) }
    }
}
