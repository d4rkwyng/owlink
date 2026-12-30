import Foundation

/// Whether a save may replace a file on disk. A save writes a new file
/// and renames it over the old one (an atomic write), which only needs a
/// writable folder: without this check a `chmod 444` file, a Finder-locked
/// file or a file on a read-only volume the user can still rename in was
/// silently replaced (0.5.2). Replace in Files already honours the file's
/// own permission (FileReplace.refusal); this is the same rule for a tab.
///
/// A tab on such a file is read-only (the manual: "A read-only document
/// never applies"): typing is off until Allow Editing, Cedric's Apply is
/// off, and Save offers Save As instead of writing over it. The check
/// runs again on save, when the window becomes key and before Apply, so a
/// `chmod 644` (or 444) while the file is open takes effect.
public enum FileWriteAccess {
    /// Why a file can't be written.
    public enum Blocked: String, Sendable, Equatable {
        /// No write permission for this user (mode bits or ACL), e.g. 0444.
        case permissions
        /// Locked in Finder (the user or system immutable flag).
        case locked
        /// On a volume mounted read-only.
        case readOnlyVolume
    }

    /// Why the file a save through `url` would replace (a symbolic link's
    /// target, SafePaths.writeTarget) can't be written; nil when it can,
    /// or when it doesn't exist (a save creates it; the folder decides).
    public static func blocked(at url: URL, fileManager fm: FileManager = .default) -> Blocked? {
        blocked(target: SafePaths.writeTarget(for: url, fileManager: fm))
    }

    /// Why `target`, a path `SafePaths.writeTarget` already resolved,
    /// can't be written; nil as for `blocked(at:)`.
    static func blocked(target: URL) -> Blocked? {
        let path = target.path
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        if st.st_flags & UInt32(UF_IMMUTABLE | SF_IMMUTABLE) != 0 { return .locked }
        var fs = statfs()
        if statfs(path, &fs) == 0, fs.f_flags & UInt32(MNT_RDONLY) != 0 { return .readOnlyVolume }
        if access(path, W_OK) != 0 { return accessRefusal(errno) }
        return nil
    }

    /// Why the entry `name` in the open folder `dir` can't be written;
    /// nil as for `blocked(at:)`. The folder is the handle a save then
    /// writes through (DocumentWrite), so a link on the way to it can't
    /// be retargeted between the check and the write.
    static func blocked(in dir: Int32, name: String) -> Blocked? {
        var st = stat()
        return blocked(in: dir, name: name, checked: &st)
    }

    /// As `blocked(in:name:)`; `checked` gets the file the check looked
    /// at (`st_ino` 0 when there is none), so a write can make sure it
    /// opened that same file.
    static func blocked(in dir: Int32, name: String, checked st: inout stat) -> Blocked? {
        st = stat()
        guard fstatat(dir, name, &st, 0) == 0 else { st = stat(); return nil }
        if st.st_flags & UInt32(UF_IMMUTABLE | SF_IMMUTABLE) != 0 { return .locked }
        var fs = statfs()
        if fstatfs(dir, &fs) == 0, fs.f_flags & UInt32(MNT_RDONLY) != 0 { return .readOnlyVolume }
        if faccessat(dir, name, W_OK, 0) != 0 { return accessRefusal(errno) }
        return nil
    }

    private static func accessRefusal(_ code: Int32) -> Blocked {
        switch code {
        case EROFS: return .readOnlyVolume
        case EPERM: return .locked
        default: return .permissions
        }
    }

    /// The tab's bar: what is read-only and why.
    public static func notice(_ reason: Blocked, name: String) -> String {
        switch reason {
        case .permissions:
            return String(localized: "“\(name)” is read-only: you don’t have permission to change it. Owlink won’t save over it; use Save As to keep your edits.")
        case .locked:
            return String(localized: "“\(name)” is locked. Owlink won’t save over it; unlock it in the Finder’s Get Info, or use Save As to keep your edits.")
        case .readOnlyVolume:
            return String(localized: "“\(name)” is on a read-only volume. Owlink won’t save over it; use Save As to keep your edits.")
        }
    }

    /// The window (and tab) title of a read-only file's tab (before the
    /// unsaved mark, EditedIndicator).
    public static func windowTitle(_ title: String, readOnly: Bool) -> String {
        readOnly ? title + " — " + String(localized: "Read-Only") : title
    }
}

/// Save refused: the file is read-only (FileWriteAccess).
public struct ReadOnlyFileError: LocalizedError, Equatable {
    public let url: URL
    public let reason: FileWriteAccess.Blocked
    public init(url: URL, reason: FileWriteAccess.Blocked) {
        self.url = url
        self.reason = reason
    }
    public var errorDescription: String? {
        String(localized: "Couldn’t save “\(url.lastPathComponent)”: it is read-only.")
    }
    public var recoverySuggestion: String? {
        FileWriteAccess.notice(reason, name: url.lastPathComponent)
    }
}

/// The one way a document save writes its bytes (Mac tabs, Save a Copy,
/// export; shared with iOS): through a symbolic link to its target, an
/// atomic replacement, and never over a read-only file.
public enum DocumentWrite {
    /// Writes `data` to the file a save through `url` replaces. Throws
    /// ReadOnlyFileError, leaving the file untouched, when it is read-only.
    ///
    /// The link is resolved once, its target's folder is opened, and the
    /// check and the atomic write both go through that open folder: a new
    /// file is written next to the target and renamed over it
    /// (`renameat`), keeping the target's mode, ACL and extended
    /// attributes. Resolving the link again for the write (0.5.3) let a
    /// link retargeted in between have a writable file checked and a
    /// read-only one replaced; writing by path (0.5.4 before review) still
    /// let a link to a folder on the way be retargeted at a folder holding
    /// a read-only file of the same name. A folder that refuses the new
    /// file (0555) gets the checked file written in place instead, still
    /// through the open folder (`overwrite`).
    ///
    /// Returns the stamp of the file it wrote (from the open file, before
    /// the rename): the date, size and identity a tab should compare with
    /// later, not whatever the path shows by the time it asks.
    ///
    /// `expecting`: the stamp the tab knows the file by (its ⌘S conflict
    /// check passed against it). The file the writer itself finds and
    /// checks, through the open folder, must still match it, or nothing is
    /// written (EBUSY, "replaced or changed while saving"): a link pointed
    /// at another writable file after the tab's check otherwise had the
    /// save go there. Nil (Save As, a copy, an export): no such check.
    ///
    /// When only its change time differs from that stamp's, its bytes are
    /// compared with the stamp's digest (DiskContent): an edit in place that
    /// kept the size and put the date back is not written over either. The
    /// in-place save always compares them, and so does any save on a volume
    /// whose change time can't be relied on.
    ///
    /// `seen`: the file exactly as that ⌘S check saw it (DiskStamp.Exact
    /// from the same `stat`). The writer's file must match it to the
    /// nanosecond, size, inode and change time included, or nothing is
    /// written (EBUSY): `expecting` alone is compared within the session
    /// file's millisecond tolerance, so a same-size edit in between could
    /// pass and become the baseline the rename is then checked against.
    @discardableResult
    public static func write(_ data: Data, to url: URL, fileManager fm: FileManager = .default,
                             expecting: DiskStamp? = nil, seen: DiskStamp.Exact? = nil) throws -> DiskStamp {
        try write(data, to: url, fileManager: fm, afterCheck: nil, expecting: expecting, seen: seen)
    }

    /// Writes an export that took a while to make. `before` is the file at
    /// `url` when the user chose it (nil: none was there): one put there or
    /// changed since is newer than what they agreed to replace, so it stays
    /// and this throws (EBUSY) (astra-103).
    @discardableResult
    public static func writeExport(_ data: Data, to url: URL, before: DiskStamp?) throws -> DiskStamp {
        if before == nil, DiskStamp.of(url) != nil { throw writeError(EBUSY, url) }
        return try write(data, to: url, expecting: before)
    }

    /// Failures the tests (and the app's check builds) inject into the
    /// in-place save (`overwrite`).
    public struct Faults: Sendable {
        /// Write this many bytes of the new text, then fail with EIO.
        public var failWriteAfter: Int?
        /// Fail putting the file back with EIO.
        public var failRestore = false
        /// Where a kept recovery copy goes, in place of `failedSavesRoot` (a test's own folder; nil: it stays where it was made).
        public var keptCopies: URL?
        /// Skip the file-size limit check (and the preallocation, which
        /// can also fail with EFBIG), so the kernel's limit is hit part
        /// way through the write itself.
        public var skipSizeLimit = false
        /// The atomic save's last look before the rename (`nothingElseAt`)
        /// fails with these errors, one per attempt, before it really looks.
        public var preRenameStatErrors: [Int32] = []
        /// Called between that look and the rename: what another program writes there is put back (`putInPlace`).
        public var beforeRename: (@Sendable () -> Void)?
        /// Treat the volume as one that can't exchange two files.
        public var noSwap = false
        /// The atomic save (`replace`) writes this many bytes of the new
        /// file, calls `paused` with that count, then writes the rest: a
        /// crash check holds a save part way through and kills the app.
        public var pauseAfter: Int?
        public var paused: (@Sendable (Int) -> Void)?
        /// The atomic save's flush of its new file fails with EIO (before
        /// the rename: the old file stays).
        public var failFileFlush = false
        /// The atomic save's flush of the folder after the rename fails
        /// with EIO (the new file is in place, maybe not on the disk).
        public var failFolderFlush = false
        /// Treat the volume as one whose change time can't be relied on.
        public var distrustChangeTime = false
        /// Called by the in-place save once it knows which bytes it may
        /// write over, before its size and space checks.
        public var beforeSpaceChecks: (@Sendable () -> Void)?
        public init(failWriteAfter: Int? = nil, failRestore: Bool = false, skipSizeLimit: Bool = false,
                    preRenameStatErrors: [Int32] = [], pauseAfter: Int? = nil, paused: (@Sendable (Int) -> Void)? = nil,
                    failFileFlush: Bool = false, failFolderFlush: Bool = false) {
            self.failWriteAfter = failWriteAfter
            self.failRestore = failRestore
            self.skipSizeLimit = skipSizeLimit
            self.preRenameStatErrors = preRenameStatErrors
            self.pauseAfter = pauseAfter
            self.paused = paused
            self.failFileFlush = failFileFlush
            self.failFolderFlush = failFolderFlush
        }
    }

    /// `write(_:to:)` with `faults` injected into an in-place save (check
    /// builds: a save that fails part way through the file, in the app).
    @discardableResult
    public static func write(_ data: Data, to url: URL, faults: Faults, expecting: DiskStamp? = nil,
                             seen: DiskStamp.Exact? = nil) throws -> DiskStamp {
        try write(data, to: url, fileManager: .default, afterCheck: nil, faults: faults, expecting: expecting, seen: seen)
    }

    /// `afterCheck`: tests only, runs between the check and the write.
    @discardableResult
    static func write(_ data: Data, to url: URL, fileManager fm: FileManager, afterCheck: (() -> Void)?,
                      faults: Faults? = nil, expecting: DiskStamp? = nil, seen: DiskStamp.Exact? = nil) throws -> DiskStamp {
        // Again only if the target became a link while it was resolved.
        for _ in 0..<3 {
            let target = SafePaths.writeTarget(for: url, fileManager: fm)
            let name = target.lastPathComponent
            let dir = try openFolder(target.deletingLastPathComponent().path, url: url)
            defer { close(dir) }
            var st = stat()
            if fstatat(dir, name, &st, AT_SYMLINK_NOFOLLOW) == 0, st.st_mode & S_IFMT == S_IFLNK { continue }
            var checked = stat()
            if let reason = FileWriteAccess.blocked(in: dir, name: name, checked: &checked) {
                throw ReadOnlyFileError(url: url, reason: reason)
            }
            // The file found here is the one the tab checked (a file that
            // has gone since is written anew, as a save of a deleted file is).
            if let expecting, checked.st_ino != 0, DiskStamp.changed(known: expecting, current: DiskStamp(checked)) {
                throw writeError(EBUSY, url)
            }
            // …and exactly the file that check saw: any write since, even
            // the same size within the tolerance above, is a change. Before
            // the bytes: the app's save runs on the main thread, and a late
            // touch would have it read a big file only to refuse it.
            if let seen, checked.st_ino != 0, !seen.matches(checked) {
                throw writeError(EBUSY, url)
            }
            if let expecting, checked.st_ino != 0, DiskContent.holds(expecting, name: name, in: dir, trusted: true) == false {
                throw writeError(EBUSY, url)
            }
            afterCheck?()
            if let stamp = try replace(name, in: dir, with: data, url: url, checked: checked, expecting: expecting, faults: faults) { return stamp }
            // The folder refuses a new file (0555, or search-only 0100):
            // write the checked file in place, through the same folder.
            guard checked.st_ino != 0 else { throw writeError(EACCES, url) }
            return try overwrite(name, in: dir, checked: checked, expecting: expecting, with: data, url: url, faults: faults)
        }
        throw CocoaError(.fileWriteUnknown, userInfo: [NSURLErrorKey: url, NSFilePathErrorKey: url.path])
    }

    /// The folder a save checks and writes through. One this user may
    /// write in but not read (0300) is opened for search only
    /// (`O_SEARCH`), which is all `fstatat`, `openat` and `renameat`
    /// need; so is one this user may only search (0100). A folder that
    /// can't be opened even for search can't be passed through to reach
    /// the file either, so the save fails with that error. 0.5.4 before
    /// review then checked and wrote by path, and a folder on that path
    /// replaced by a link in between had the check pass on a writable
    /// file and the rename replace a read-only one elsewhere.
    private static func openFolder(_ path: String, url: URL) throws -> Int32 {
        var dir = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        if dir < 0, errno == EACCES || errno == EPERM {
            dir = open(path, O_EXEC | O_DIRECTORY | O_CLOEXEC)
        }
        guard dir >= 0 else { throw writeError(errno, url) }
        return dir
    }

    /// Writes `data` to a new file in `dir` and renames it over `name`.
    /// The new file's stamp; nil, with nothing written, when the folder
    /// refuses a new file (`overwrite` then writes the checked file in place).
    private static func replace(_ name: String, in dir: Int32, with data: Data, url: URL, checked: stat,
                                expecting: DiskStamp?, faults: Faults?) throws -> DiskStamp? {
        let temp = tempPrefix + UUID().uuidString
        let fd = openat(dir, temp, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o666)
        guard fd >= 0 else {
            let code = errno
            if code == EACCES || code == EPERM { return nil }
            throw writeError(code, url)
        }
        var renamed = false
        defer { if !renamed { _ = unlinkat(dir, temp, 0) } }
        var written = stat()
        do {
            // What an atomic save keeps of the file it replaces.
            // Only a regular file's, and never a blocking open: a FIFO
            // put there in between would stall a plain read open.
            var st = stat()
            if fstatat(dir, name, &st, AT_SYMLINK_NOFOLLOW) == 0, st.st_mode & S_IFMT == S_IFREG {
                _ = fchmod(fd, st.st_mode & 0o7777)
                var old = openat(dir, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
                // One its access list keeps from being read can be written, and gives its list that way: without it the
                // new file could be read by everyone the old one kept out (astra-71). Nothing is written to it.
                // The list by itself: its tags may not be readable, and that failure must not take the list along.
                if old < 0 {
                    old = openat(dir, name, O_WRONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
                    if old >= 0 { _ = fcopyfile(old, fd, nil, copyfile_flags_t(COPYFILE_ACL)) }
                }
                if old >= 0 {
                    _ = fcopyfile(old, fd, nil, copyfile_flags_t(COPYFILE_ACL | COPYFILE_XATTR))
                    close(old)
                }
                keepDateAndFlags(of: st, on: fd)
            }
            if let n = faults?.pauseAfter, n < data.count {
                try writeAll(data.prefix(n), to: fd, at: 0, url: url)
                faults?.paused?(n)
                try writeAll(data.dropFirst(n), to: fd, at: off_t(n), url: url)
            } else {
                try writeAll(data, to: fd, at: 0, url: url)
            }
            guard fstat(fd, &written) == 0 else { throw writeError(errno, url) }
            // On the disk itself before it replaces anything (F_FULLFSYNC,
            // else fsync): a save counts as done, and the tab's session
            // buffer as removable, only once the text is durable. A failed
            // flush fails the save, leaving the old file.
            let flushed = faults?.failFileFlush == true ? EIO : PrivateDirectory.flush(fd)
            guard flushed == 0 else { throw writeError(flushed, url) }
        } catch {
            close(fd)
            throw error
        }
        guard close(fd) == 0 else { throw writeError(errno, url) }
        // On a volume whose change time can't be relied on, the look below
        // can't see an edit that kept the size and put the date back: the
        // bytes are compared once more, now that the new file is ready.
        if let expecting, checked.st_ino != 0, faults?.distrustChangeTime == true || !DiskContent.trustsChangeTime(dir),
           DiskContent.holds(expecting, name: name, in: dir, trusted: false) == false {
            throw writeError(EBUSY, url)
        }
        // Just before the rename: no other file put in the checked one's
        // place meanwhile (EBUSY). Narrows the window to the rename itself.
        guard try nothingElseAt(name, in: dir, checked: checked, url: url, failing: faults?.preRenameStatErrors ?? [])
        else { throw writeError(EBUSY, url) }
        faults?.beforeRename?()
        var tempIsTheirs = false
        defer { if tempIsTheirs { renamed = true } }
        guard try putInPlace(temp, over: name, in: dir, checked: checked, url: url, canSwap: faults?.noSwap != true, tempIsTheirs: &tempIsTheirs)
        else { throw writeError(EBUSY, url) }
        renamed = true
        // The new name on the disk too (the folder flushed after the
        // rename, through the same open folder, even one opened for search
        // only). A failure fails the save: the new file is in place, but
        // a power loss could still bring back the old one or none, so the
        // tab stays unsaved and keeps its session buffer.
        let flushed = faults?.failFolderFlush == true ? EIO : PrivateDirectory.flush(dir)
        // The error carries the new file's stamp (`fileLeft(by:)`): the
        // next ⌘S says Owlink's own save didn't finish, not another app.
        guard flushed == 0 else { throw leftFile(DiskStamp(written), writeError(flushed, url)) }
        // Its change time is from before the rename, which moved it: taken
        // after, it could be that of another program's edit made since. The
        // next check compares the bytes once, then knows the new one.
        return stamp(written, of: data)
    }

    /// Puts the new file `temp` at `name`, for good only if that takes the place of the file `checked` (`st_ino` 0: of
    /// none). False, with everything as it was, when another program wrote or put a file there after the last look: a
    /// plain rename threw that text away (dl-swap-01). So the two files change places first, and the one that comes out
    /// is looked at before it is deleted. Its change time isn't compared: the exchange itself moves it.
    /// A volume that can't exchange files gets the plain rename.
    /// `tempIsTheirs`: `temp` now holds the other program's file and could not be put back, so it must stay.
    static func putInPlace(_ temp: String, over name: String, in dir: Int32, checked: stat, url: URL, canSwap: Bool = true,
                           tempIsTheirs: inout Bool) throws -> Bool {
        func plain() throws -> Bool {
            guard renameat(dir, temp, dir, name) == 0 else { throw writeError(errno, url) }
            return true
        }
        guard canSwap else { return try plain() }
        if checked.st_ino != 0 {
            if renameatx_np(dir, temp, dir, name, UInt32(RENAME_SWAP)) == 0 {
                func putBack() {
                    if renameatx_np(dir, temp, dir, name, UInt32(RENAME_SWAP)) != 0 { tempIsTheirs = true }
                }
                var old = stat()
                guard fstatat(dir, temp, &old, AT_SYMLINK_NOFOLLOW) == 0 else {
                    let code = errno
                    if code == ENOENT { return true }
                    putBack()
                    throw writeError(code, url)
                }
                let ours: Bool
                switch old.st_mode & S_IFMT {
                case S_IFREG:
                    ours = old.st_ino == checked.st_ino && old.st_dev == checked.st_dev && old.st_size == checked.st_size
                        && old.st_mtimespec.tv_sec == checked.st_mtimespec.tv_sec && old.st_mtimespec.tv_nsec == checked.st_mtimespec.tv_nsec
                case S_IFLNK, S_IFDIR: ours = false
                default: ours = true   // a FIFO or a socket holds no text (`nothingElseAt`)
                }
                guard ours else { putBack(); return false }
                if unlinkat(dir, temp, 0) != 0, errno != ENOENT {
                    // It may not be deleted, so it may not be replaced either: a plain rename fails the same way.
                    let code = errno
                    putBack()
                    throw writeError(code, url)
                }
                return true
            }
            guard errno == ENOENT else { return try plain() }
        }
        // Nothing is there: only if that is still so.
        if renameatx_np(dir, temp, dir, name, UInt32(RENAME_EXCL)) == 0 { return true }
        if errno == EEXIST, try !nothingElseAt(name, in: dir, checked: checked, url: url) { return false }
        return try plain()
    }

    /// The replaced file's creation date, and that it is hidden or left out
    /// of dumps: without this, "Date Created" in the Finder became the time of
    /// each save (sonnet-20). A volume without them refuses, and the save goes on.
    static func keepDateAndFlags(of st: stat, on fd: Int32) {
        var born = st.st_birthtimespec
        if born.tv_sec > 0 {
            var list = attrlist()
            list.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
            list.commonattr = attrgroup_t(ATTR_CMN_CRTIME)
            _ = fsetattrlist(fd, &list, &born, MemoryLayout<timespec>.size, 0)
        }
        // Only these: a locked file isn't saved over, and the system's own flags (compressed) aren't true of the new bytes.
        let flags = st.st_flags & UInt32(UF_HIDDEN | UF_NODUMP)
        if flags != 0 { _ = fchflags(fd, flags) }
    }

    /// The stamp of a file a save wrote `data` to.
    private static func stamp(_ written: stat, of data: Data) -> DiskStamp {
        var s = DiskStamp(written)
        s.digest = ContentHasher.digest(of: data)
        return s
    }

    /// The new file an atomic save writes beside the file, then renames
    /// over it: this, then a UUID (upper case, as `uuidString` makes it).
    /// A save killed before its rename leaves one behind. Nothing removes
    /// those automatically: a file with such a name in a user's folder
    /// may be the user's own, or another process's save still under way,
    /// and neither its name, age nor a lock proves it is an abandoned
    /// Owlink temp. (0.6 before review had a sweep that could unlink both.)
    static let tempPrefix = ".owlink-save-"

    /// Whether what is at `name` now may be replaced by a save that
    /// checked `checked` (`st_ino` 0: nothing was there): the same file
    /// as checked, gone, or something that holds no text (a FIFO, a
    /// socket). A link, a regular file other than the checked one
    /// (another app's file, one a link was pointed at), or the checked
    /// file written since (another app's in-place edit while the new file
    /// was written: same inode, other size or times) may hold someone's
    /// data: not replaced.
    ///
    /// Only "no such file" (ENOENT) is gone. Any other failure to look
    /// (EIO on a network volume, EACCES on a folder whose permissions
    /// changed) throws that error and nothing is renamed: 0.5.4 before
    /// review 3 took every failure for "gone" and renamed over whatever
    /// was there unchecked. An interrupted call (EINTR) is tried again.
    /// `failing`: errors to fail with first, one per attempt (Faults).
    static func nothingElseAt(_ name: String, in dir: Int32, checked: stat, url: URL,
                              failing: [Int32] = []) throws -> Bool {
        var now = stat()
        var faults = failing[...]
        while true {
            let code: Int32
            if let f = faults.popFirst() {
                code = f
            } else if fstatat(dir, name, &now, AT_SYMLINK_NOFOLLOW) == 0 {
                break
            } else {
                code = errno
            }
            if code == EINTR { continue }
            if code == ENOENT { return true }
            throw writeError(code, url)
        }
        switch now.st_mode & S_IFMT {
        case S_IFLNK: return false
        case S_IFREG:
            return checked.st_ino != 0 && unchanged(now, since: checked)
        default: return true
        }
    }

    /// Whether `now` is the file `checked` looked at, not written since:
    /// the same device and inode, size, modification and change times.
    static func unchanged(_ now: stat, since checked: stat) -> Bool {
        now.st_ino == checked.st_ino && now.st_dev == checked.st_dev
            && now.st_size == checked.st_size
            && now.st_mtimespec.tv_sec == checked.st_mtimespec.tv_sec
            && now.st_mtimespec.tv_nsec == checked.st_mtimespec.tv_nsec
            && now.st_ctimespec.tv_sec == checked.st_ctimespec.tv_sec
            && now.st_ctimespec.tv_nsec == checked.st_ctimespec.tv_nsec
    }

    /// The save into a folder that refuses a new file (a writable file
    /// in a 0555 folder): not atomic, but bound to the checked file. It
    /// is opened through the same open folder, never through a link
    /// (`O_NOFOLLOW`), and only if it is still the file the check looked
    /// at (device and inode) is it written. Opening for writing is itself
    /// the kernel's permission check on that very file, so a read-only
    /// file put in its place can't be opened, and a different writable
    /// one fails the identity match: either way the save fails with an
    /// error and nothing else is touched. The open doesn't block
    /// (`O_NONBLOCK`): a FIFO put there fails the regular-file check
    /// instead of stalling the save. (0.5.3 fell back to Foundation's
    /// atomic write by path here.)
    ///
    /// A failed write never leaves the file destroyed. 0.5.4 before QA
    /// truncated it to nothing first, so a full disk (ENOSPC), a quota or
    /// a file-size limit part way through left it empty or holding the
    /// start of the new text. Now:
    ///
    /// - The save is refused before anything is written when the new text
    ///   is larger than the process's file-size limit (RLIMIT_FSIZE; the
    ///   app catches SIGXFSZ, `catchFileSizeSignal`, so a limit hit
    ///   anyway is an EFBIG error, not a crash), when the volume has less
    ///   free space than the new text, or can't preallocate the growth.
    /// - The file as it is is copied to a recovery copy in a private
    ///   temporary folder (`makeRecoveryCopy`, 4 MB at a time) and the
    ///   copy is flushed to disk. If the copy can't be made, or the file
    ///   is shorter than it was or changed while it was copied, nothing is
    ///   written.
    /// - The new bytes are written over the old ones, the file is cut to
    ///   the new length and flushed; then the recovery copy is deleted.
    /// - If any of that fails, the file is put back from the recovery copy
    ///   (bytes and length) and the error is thrown. If putting it back
    ///   fails too, the recovery copy is kept (moved to `failedSavesRoot`)
    ///   and the error's recovery suggestion says where it is.
    ///
    /// Not covered (0.6): another program writing the file during the
    /// save; its changes can be lost, as with any in-place write.
    private static func overwrite(_ name: String, in dir: Int32, checked: stat, expecting: DiskStamp?, with data: Data, url: URL,
                                  faults: Faults?) throws -> DiskStamp {
        let fd = openat(dir, name, O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw writeError(errno, url) }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0 else { throw writeError(errno, url) }
        guard st.st_dev == checked.st_dev, st.st_ino == checked.st_ino else { throw writeError(EBUSY, url) }
        // The checked file written in place since the check (same inode,
        // other size or times: another app's edit): the recovery copy
        // below would take their edit as the file to put back, and the
        // save would overwrite it. Checked before preallocating, which
        // can touch the times itself.
        guard unchanged(st, since: checked) else { throw writeError(EBUSY, url) }
        // The checked file itself is a pipe, socket or device: nothing a
        // save can write a document into (not "changed while saving").
        guard st.st_mode & S_IFMT == S_IFREG else { throw writeError(ENXIO, url) }
        // The checked regular file: back to ordinary blocking I/O.
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETFL, flags & ~O_NONBLOCK) == 0 else { throw writeError(errno, url) }
        // What the recovery copy must hold (below): the bytes the tab knows,
        // or, when its stamp has no digest (Keep over a big file), the
        // checked file's, read before anything else here takes time.
        var digest = expecting?.digest
        if expecting != nil, digest == nil {
            digest = DiskContent.digest(fd, expecting: checked)
            guard digest != nil else { throw writeError(EBUSY, url) }
        }
        faults?.beforeSpaceChecks?()
        if faults?.skipSizeLimit != true, !withinFileSizeLimit(data.count) { throw writeError(EFBIG, url) }
        var fs = statfs()
        if fstatfs(fd, &fs) == 0, !enoughSpace(for: data.count, in: fs) { throw writeError(ENOSPC, url) }
        let oldCount = Int(st.st_size)
        if data.count > oldCount, faults?.skipSizeLimit != true {
            var store = fstore_t(fst_flags: UInt32(F_ALLOCATEALL), fst_posmode: F_PEOFPOSMODE,
                                 fst_offset: 0, fst_length: off_t(data.count - oldCount), fst_bytesalloc: 0)
            if fcntl(fd, F_PREALLOCATE, &store) == -1, errno == ENOSPC || errno == EDQUOT || errno == EFBIG {
                throw writeError(errno, url)
            }
        }
        // Changed while it was copied (another program writing it): the
        // copy may not be the file, so nothing is written. (The baseline
        // is taken after preallocating, which can touch the times.)
        var before = stat(), now = stat(), written = stat()
        guard fstat(fd, &before) == 0, before.st_size == st.st_size else { throw writeError(EBUSY, url) }
        let recovery = try makeRecoveryCopy(of: fd, count: oldCount, name: name, url: url)
        guard fstat(fd, &now) == 0, now.st_size == before.st_size,
              now.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec, now.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec,
              now.st_ctimespec.tv_sec == before.st_ctimespec.tv_sec, now.st_ctimespec.tv_nsec == before.st_ctimespec.tv_nsec else {
            removeRecoveryCopy(recovery)
            throw writeError(EBUSY, url)
        }
        // And its bytes are the ones the tab knows: the times above were
        // taken after the space checks, so an edit made during those, with
        // the same size, would be in the recovery copy and then lost.
        if let digest, DiskContent.digest(fd, expecting: now) != digest {
            removeRecoveryCopy(recovery)
            throw writeError(EBUSY, url)
        }
        do {
            if let n = faults?.failWriteAfter {
                try writeAll(data.prefix(n), to: fd, at: 0, url: url)
                throw writeError(EIO, url)
            }
            try writeAll(data, to: fd, at: 0, url: url)
            if data.count < oldCount, ftruncate(fd, off_t(data.count)) != 0 { throw writeError(errno, url) }
            guard fsync(fd) == 0, fstat(fd, &written) == 0 else { throw writeError(errno, url) }
        } catch {
            // From here on the error says Owlink wrote into the file, and
            // how it left it (DiskConflict: "Owlink's last save … didn't finish").
            do {
                if faults?.failRestore == true { throw writeError(EIO, url) }
                try restore(fd, from: recovery, count: oldCount, url: url)
            } catch {
                let kept = moveOutOfTemporary(recovery, to: faults == nil ? failedSavesRoot : faults?.keptCopies)
                throw leftFile(fd, keptRecoveryCopy(kept, after: error, url: url))
            }
            removeRecoveryCopy(recovery)
            throw leftFile(fd, error)
        }
        removeRecoveryCopy(recovery)
        // The change time from before the write: the one after it could be
        // that of another program's write during the flush (as `replace`).
        var saved = stamp(written, of: data)
        saved.changeTime = DiskStamp.ChangeTime(now)
        return saved
    }

    /// For the app to call once at launch: a write past the file-size
    /// limit (RLIMIT_FSIZE) then fails with EFBIG, which a save can
    /// recover from, instead of SIGXFSZ ending the app.
    ///
    /// Caught by a handler that does nothing, not ignored (SIG_IGN): an
    /// ignored signal stays ignored across exec, so git and every other
    /// program Owlink starts ran with SIGXFSZ ignored; a caught one goes
    /// back to its default action in the new program. The handler touches
    /// no state at all (it may run on any thread, at any point): a count
    /// it kept was an unsynchronized read-modify-write. Tests that need to
    /// see the signal arrive install their own, signal-safe, handler.
    public static func catchFileSizeSignal() {
        var action = sigaction()
        action.__sigaction_u.__sa_handler = { _ in }
        sigemptyset(&action.sa_mask)
        action.sa_flags = 0
        _ = sigaction(SIGXFSZ, &action, nil)
    }

    /// Whether a `count`-byte file is within this process's file-size limit.
    static func withinFileSizeLimit(_ count: Int) -> Bool {
        var lim = rlimit()
        // RLIM_INFINITY, a macro Swift doesn't import.
        let infinity = (rlim_t(1) << 63) - 1
        guard getrlimit(RLIMIT_FSIZE, &lim) == 0, lim.rlim_cur < infinity else { return true }
        return UInt64(count) <= UInt64(lim.rlim_cur)
    }

    static let recoveryPrefix = "owlink-recovery-"

    /// Copies the first `count` bytes of `fd` to a new file named `name`
    /// in a new private (0700) folder in this user's temporary folder,
    /// and flushes it to disk. Throws, leaving nothing behind, if the copy
    /// fails or `fd` holds fewer than `count` bytes.
    /// `parent` is the temporary folder (a test's own, to see that nothing is left in it).
    static func makeRecoveryCopy(of fd: Int32, count: Int, name: String, url: URL,
                                 parent: String = NSTemporaryDirectory()) throws -> URL {
        var template = Array((parent as NSString).appendingPathComponent(recoveryPrefix + "XXXXXX").utf8CString)
        guard mkdtemp(&template) != nil else { throw writeError(errno, url) }
        let folder = URL(fileURLWithPath: String(cString: template), isDirectory: true)
        let copy = folder.appendingPathComponent(name)
        do {
            let out = open(copy.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard out >= 0 else { throw writeError(errno, url) }
            defer { close(out) }
            let copied = try copyBytes(from: fd, to: out, count: count, url: url)
            guard copied == count else { throw writeError(EBUSY, url) }
            guard fsync(out) == 0 else { throw writeError(errno, url) }
        } catch {
            removeRecoveryCopy(copy)
            throw error
        }
        return copy
    }

    /// Puts the file back from its recovery copy: its bytes, its length, flushed.
    private static func restore(_ fd: Int32, from recovery: URL, count: Int, url: URL) throws {
        let src = open(recovery.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard src >= 0 else { throw writeError(errno, url) }
        defer { close(src) }
        guard try copyBytes(from: src, to: fd, count: count, url: url) == count else { throw writeError(EIO, url) }
        guard ftruncate(fd, off_t(count)) == 0, fsync(fd) == 0 else { throw writeError(errno, url) }
    }

    private static func removeRecoveryCopy(_ copy: URL) {
        _ = unlink(copy.path)
        _ = rmdir(copy.deletingLastPathComponent().path)
    }

    /// ~/Library/Application Support/Cedric/FailedSaves: the copies of files a save could neither write nor put back.
    static var failedSavesRoot: URL { PrivateDirectory.supportRoot.appendingPathComponent("FailedSaves", isDirectory: true) }
    static let failedSaveDays = 30.0

    /// Moves a kept recovery copy, in its private folder, to `root`: the system empties the temporary
    /// folder after a few days, and this may be the only whole copy of the file (g84-03). Copies there for
    /// more than 30 days go. Where it is now; the old place if it couldn't be moved.
    private static func moveOutOfTemporary(_ copy: URL, to root: URL?) -> URL {
        let folder = copy.deletingLastPathComponent()
        guard let root, (try? PrivateDirectory.make(root, root: root)) != nil else { return copy }
        PrivateDirectory.excludeFromBackup(root)
        let files = FileManager.default
        for name in (try? files.contentsOfDirectory(atPath: root.path)) ?? [] where name.hasPrefix(recoveryPrefix) {
            let old = root.appendingPathComponent(name, isDirectory: true)
            var st = stat()
            guard lstat(old.path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR,
                  Date().timeIntervalSince1970 - Double(st.st_mtimespec.tv_sec) > failedSaveDays * 86400 else { continue }
            try? files.removeItem(at: old)
        }
        let kept = root.appendingPathComponent(folder.lastPathComponent, isDirectory: true)
        guard renamex_np(folder.path, kept.path, UInt32(RENAME_EXCL)) == 0 else { return copy }
        return kept.appendingPathComponent(copy.lastPathComponent)
    }

    /// The key under which a failed save's error carries the stamp of
    /// the file as that save left it (`fileLeft(by:)`).
    static let leftStampKey = "OwlinkSaveLeftFile"

    /// The file as a failed save left it, when that save wrote into it
    /// (an in-place write that stopped part way, put back or not): read
    /// from the open file by the writer itself. Nil when the save failed
    /// before touching the file, whatever happened to the file meanwhile.
    public static func fileLeft(by error: Error) -> DiskStamp? {
        (error as NSError).userInfo[leftStampKey] as? DiskStamp
    }

    /// `error`, carrying the stamp of `fd` now (`fileLeft(by:)`).
    private static func leftFile(_ fd: Int32, _ error: Error) -> Error {
        var st = stat()
        guard fstat(fd, &st) == 0 else { return error }
        return leftFile(DiskStamp(st), error)
    }

    /// `error`, carrying `stamp` (`fileLeft(by:)`).
    private static func leftFile(_ stamp: DiskStamp, _ error: Error) -> Error {
        let ns = error as NSError
        var info = ns.userInfo
        info[leftStampKey] = stamp
        return CocoaError(CocoaError.Code(rawValue: ns.domain == NSCocoaErrorDomain ? ns.code : CocoaError.fileWriteUnknown.rawValue),
                          userInfo: info)
    }

    /// The save's error, saying where the recovery copy is: the file
    /// couldn't be put back, so the copy is the only whole one left.
    private static func keptRecoveryCopy(_ copy: URL, after error: Error, url: URL) -> Error {
        let ns = error as NSError
        var info = ns.userInfo
        info[NSURLErrorKey] = url
        info[NSFilePathErrorKey] = url.path
        info[NSLocalizedRecoverySuggestionErrorKey] = String(localized: """
            Owlink couldn’t put “\(url.lastPathComponent)” back as it was before the save. \
            A copy of it as it was is at \(copy.path). Your text is still in the tab.
            """)
        info["OwlinkRecoveryCopy"] = copy.path
        return CocoaError(CocoaError.Code(rawValue: ns.domain == NSCocoaErrorDomain ? ns.code : CocoaError.fileWriteUnknown.rawValue),
                          userInfo: info)
    }

    /// Whether the volume `fs` describes has room for a `count`-byte
    /// save. The whole new text must fit in the space this user may use
    /// (`f_bavail`), as it must for the usual replace: a copy-on-write
    /// volume (APFS) needs new blocks even to write over old ones.
    static func enoughSpace(for count: Int, in fs: statfs) -> Bool {
        let free = UInt64(fs.f_bavail).multipliedReportingOverflow(by: UInt64(fs.f_bsize))
        return free.overflow || free.partialValue >= UInt64(count)
    }

    /// How much `copyBytes` reads and writes at a time: 256 read/write
    /// pairs per GB rather than the 16,384 a 64 KB buffer took.
    static let copyChunk = 1 << 22

    /// Copies up to `count` bytes from the start of `src` to the start of
    /// `dst`, `copyChunk` (4 MB) at a time; how many it copied (fewer if
    /// `src` ends).
    static func copyBytes(from src: Int32, to dst: Int32, count: Int, url: URL) throws -> Int {
        var buffer = Data(count: min(count, copyChunk))
        var done = 0
        while done < count {
            let want = min(buffer.count, count - done)
            let n = buffer.withUnsafeMutableBytes { pread(src, $0.baseAddress, want, off_t(done)) }
            if n < 0 {
                if errno == EINTR { continue }
                throw writeError(errno, url)
            }
            if n == 0 { break }
            try writeAll(buffer.prefix(n), to: dst, at: off_t(done), url: url)
            done += n
        }
        return done
    }

    private static func writeAll(_ data: Data, to fd: Int32, at offset: off_t, url: URL) throws {
        try data.withUnsafeBytes { (buf: UnsafeRawBufferPointer) in
            guard let base = buf.baseAddress else { return }
            var done = 0
            while done < buf.count {
                let n = pwrite(fd, base + done, buf.count - done, offset + off_t(done))
                if n < 0 {
                    if errno == EINTR { continue }
                    throw writeError(errno, url)
                }
                // No progress and no error: fail rather than loop forever.
                if n == 0 { throw writeError(EIO, url) }
                done += n
            }
        }
    }

    private static func writeError(_ code: Int32, _ url: URL) -> Error {
        let kind: CocoaError.Code
        switch code {
        case EACCES, EPERM: kind = .fileWriteNoPermission
        case ENOSPC, EDQUOT: kind = .fileWriteOutOfSpace
        case EROFS: kind = .fileWriteVolumeReadOnly
        case ENOENT, ENOTDIR: kind = .fileNoSuchFile
        default: kind = .fileWriteUnknown
        }
        let underlying = POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) as NSError
        return CocoaError(kind, userInfo: [NSURLErrorKey: url, NSFilePathErrorKey: url.path, NSUnderlyingErrorKey: underlying])
    }
}
