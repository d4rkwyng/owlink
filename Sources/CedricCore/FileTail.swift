import Foundation

/// File › Follow File: watches a file with a DispatchSource and reports
/// what was appended, or the whole new content after it was truncated,
/// replaced or rotated (deleted or renamed, then recreated).
public final class FileTail: @unchecked Sendable {
    public enum Event: Sendable, Equatable {
        /// New text at the end (line endings normalised to LF).
        case appended(String)
        /// The file was truncated or replaced: this is all of it now.
        case reset(String)
    }

    public let url: URL
    public let encoding: TextEncoding
    private let queue = DispatchQueue(label: "cedric.filetail")
    private let callbackQueue: DispatchQueue
    private let handler: @Sendable (Event, Shown) -> Void
    // Touched only on `queue`.
    private var source: DispatchSourceFileSystemObject?
    private var retry: DispatchSourceTimer?
    /// How many of the file's bytes have been read: those shown and the
    /// `heldCount` after them. A file shorter than this was truncated. Not the
    /// bytes shown: with a held CR counted out of it, `old\r` rewritten in
    /// place as `new` looked unchanged, and the LF that came next showed
    /// `old\n`, stamped as the file (Sol, 0.5.4 QA round 4).
    private var offset: UInt64
    /// The file being followed (device and inode): the start's, from the
    /// read Follow began with, then each reset's. Another file there is a
    /// rotation, even one that came before the watcher started.
    private var identity: DiskStamp.FileID?
    /// The file's change time when it was last read whole. An append's
    /// stamp keeps this one, never its own: the bytes before the append
    /// weren't all read again (ShownBytes: the head and tail),
    /// so ⌘S after Follow must compare the file with the digest first.
    private var wholeReadAt: DiskStamp.ChangeTime?
    /// The most common line ending of the text shown (the start's, then
    /// each reset's): appended breaks of another kind are noted against it.
    private var dominant: LineEnding
    /// How many bytes at the end of `offset` were read but not shown (half
    /// a character, a CR that may start a CRLF). Only the count is kept:
    /// the next append rereads them from the file with the new bytes, so
    /// a writer that rewrote them meanwhile is shown as the file has them
    /// (0.5.4 QA leftovers 2: kept bytes decoded a rewritten `C2` → `C3 A9`
    /// as `©`, or a CR rewritten as `X\n` as a CRLF, stamped as the file),
    /// and no slice of a whole read is kept alive until the next append.
    private var heldCount: UInt64 = 0
    /// Set by `stop()` from any thread without waiting on `queue`: a reset read
    /// of a whole replacement file can run there for as long as a slow mount
    /// takes, and Stop Follow waited for it on the main thread (astra-590).
    private let stopLock = NSLock()
    private var stoppedFlag = false
    private var stopped: Bool {
        get { stopLock.lock(); defer { stopLock.unlock() }; return stoppedFlag }
        set { stopLock.lock(); stoppedFlag = newValue; stopLock.unlock() }
    }
    /// The last reset showed lossy text: appends after it aren't the
    /// file's bytes either, until the next faithful reset.
    private var lossy = false
    /// Tests only: how many of the next reset reads fail (as a read error
    /// would), on this tail alone.
    private var failingResetReads = 0
    #if DEBUG
    /// Tests only (debug builds): runs on `queue` just before a reset read, to
    /// stand in for a slow one. A hook that blocks must use a timed wait.
    var resetReadHook: (@Sendable () -> Void)?
    /// The same, before what was appended is read.
    var appendReadHook: (@Sendable () -> Void)?
    #endif
    /// A truncation or replacement was seen and its reset read failed:
    /// the next check resets whatever the size is then. 0.5.4 before
    /// review 3 forgot it, so a file truncated and grown past the old
    /// offset again before the next check had its new bytes from there
    /// appended to the old text, stamped as current.
    private var resetPending = false

    /// The bytes already shown, hashed as they were read, so a writer that
    /// rewrote them in place (same size, same file) is seen: appends are read
    /// only from `offset`, and the size and identity don't change, so without
    /// this the old text stayed, the next append was stamped as the whole
    /// file, and ⌘S wrote the old bytes back with no question (Astra
    /// 2026-12-05). How much of the file each check reads again: ShownBytes.
    private var shownBytes: ShownBytes?
    /// `shownBytes` are the bytes the text shown was made of, so their
    /// digest goes into each event's stamp. False when the caller didn't
    /// say what it had read (`started`), and while the text isn't the
    /// file's bytes.
    private var shownIsText: Bool
    /// The file's date when `shownBytes` was last taken or confirmed: an
    /// unchanged date (and size) with nothing appended needs no recheck.
    private var shownModified: Date?
    /// Up to how many bytes shown are all read again when the date moved and
    /// nothing was appended. Set by tests before `start()` only.
    var fullCheckCap = ShownBytes.fullCap

    /// What the text shown after an event stands for.
    public struct Shown: Sendable, Equatable {
        /// The file's first `bytes` bytes, byte for byte. Bytes held back
        /// (half a character, a CR that may start a CRLF) are not counted,
        /// so a viewer that stamps its tab with this size can't later save
        /// over them as if it had shown them. Nil: the shown text isn't the
        /// file's bytes (a reset that couldn't decode, shown as UTF-8 with
        /// replacements, and the appends after it).
        public let bytes: UInt64?
        /// The stamp of the file these bytes were read from, taken from
        /// the descriptor they were read through, before reading, and
        /// sized to `bytes` (DiskStamp.showing). Not the path's stamp when
        /// the event reaches the viewer: a file put in its place since
        /// (same size, an atomic replace) has another identity and date,
        /// and stamping with those would let ⌘S write the old text over it.
        public let stamp: DiskStamp
        /// A reset's line ending (its most common kind); nil for an append.
        public var lineEnding: LineEnding? = nil
        /// The breaks that aren't the shown text's most common kind
        /// (LineBreaks): a reset's whole text's (nil: one kind only); an
        /// append's, by offsets in the appended text (nil: none). Appended
        /// text comes with every break as LF, so without this a followed
        /// file's CRLF appended to an LF log, or a rotated file's own
        /// breaks, were saved as the wrong kind after Follow stopped.
        public var lineBreaks: LineBreaks? = nil
        /// A reset's encoding, as its own bytes decoded (decodeWhole):
        /// UTF-8 with a BOM or without, as the new file has it, never as
        /// the file before (a rotation). Nil for an append, and for a reset
        /// that couldn't decode (the text isn't the file's bytes).
        /// 0.5.4 before release review 5 dropped it, so a save after Follow stopped
        /// added the old file's BOM to a rotated file without one, or
        /// dropped the new file's.
        public var encoding: TextEncoding? = nil

        public init(bytes: UInt64?, stamp: DiskStamp, lineEnding: LineEnding? = nil, lineBreaks: LineBreaks? = nil, encoding: TextEncoding? = nil) {
            self.bytes = bytes
            self.stamp = stamp
            self.lineEnding = lineEnding
            self.lineBreaks = lineBreaks
            self.encoding = encoding
        }
    }

    /// `offset`: how many bytes of the file the caller already shows.
    public convenience init(url: URL, encoding: TextEncoding = .utf8, offset: UInt64, callbackQueue: DispatchQueue = .main,
                            handler: @escaping @Sendable (Event) -> Void) {
        self.init(url: url, encoding: encoding, offset: offset, callbackQueue: callbackQueue, stamped: { e, _ in handler(e) })
    }

    /// `update` gets each event with Shown.bytes.
    public convenience init(url: URL, encoding: TextEncoding = .utf8, offset: UInt64, callbackQueue: DispatchQueue = .main,
                            update: @escaping @Sendable (Event, _ shown: UInt64?) -> Void) {
        self.init(url: url, encoding: encoding, offset: offset, callbackQueue: callbackQueue, stamped: { e, s in update(e, s.bytes) })
    }

    /// `stamped` gets each event with what the text shown after it stands
    /// for: how many of the file's bytes, and the stamp they were read at.
    /// `startedFrom`: the stamp of the read the caller shows (its first
    /// `offset` bytes): a file put in its place before the tail starts
    /// watching is a reset, not an append to it. `lineEnding`: that text's
    /// most common line ending. `held`: how many bytes that read had past
    /// the `offset` it shows (what decodeWhole left out): they count as
    /// read, so the file cut below them is a reset, and are reread with the
    /// first append. `started`: those `offset` bytes (`decodeShown`).
    /// With them the stamps carry a digest, and a rewrite
    /// between the read and the tail's first look is a reset: the file is
    /// compared with what the caller shows, not with itself (astra-472:
    /// showing a long file takes a while, and the old text stayed under the
    /// next append's stamp). Without it, such a rewrite goes unseen, and the
    /// stamps have no digest: a save compares what it can, or asks.
    public init(url: URL, encoding: TextEncoding = .utf8, offset: UInt64, held: UInt64 = 0,
                callbackQueue: DispatchQueue = .main, startedFrom: DiskStamp? = nil, started: ShownBytes? = nil,
                lineEnding: LineEnding = .lf, stamped: @escaping @Sendable (Event, Shown) -> Void) {
        self.url = url
        self.encoding = encoding
        self.offset = offset + held
        self.heldCount = held
        self.identity = startedFrom?.identity
        self.wholeReadAt = startedFrom?.changeTime
        let start = started ?? (offset == 0 ? ShownBytes(Data()) : nil)
        self.shownBytes = start?.count == offset ? start : nil
        self.shownIsText = self.shownBytes != nil
        self.dominant = lineEnding
        self.callbackQueue = callbackQueue
        self.handler = stamped
    }

    /// The whole file and its stamp, both from one descriptor: the stamp
    /// is taken (fstat) before the bytes are read, so a file changed or
    /// put in its place meanwhile never carries the stamp of bytes it
    /// doesn't hold (a later check sees a change instead). Follow File's
    /// first read, and every reset.
    public static func readStamped(_ url: URL) throws -> (Data, DiskStamp) {
        let (fh, st) = try openRegular(url)
        defer { try? fh.close() }
        return (try fh.readToEnd() ?? Data(), DiskStamp(st))
    }

    /// Opens `url` for reading (without waiting on a FIFO) and stats the
    /// descriptor: a regular file only.
    static func openRegular(_ url: URL) throws -> (FileHandle, stat) {
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw CocoaError.error(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: url.path,
                                                    NSUnderlyingErrorKey: POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)]) }
        let fh = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG else {
            try? fh.close()
            throw CocoaError.error(.fileReadUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
        return (fh, st)
    }

    /// What this tail was started against, as the tab had it then: the tab
    /// was read-only (Follow makes it so).
    public var basis: FollowBasis { FollowBasis(url: url, encoding: encoding, editable: false) }

    /// The one rule for Follow File: the tail's reads stand for the tab only
    /// while the tab still has the file, the encoding and the read-only state
    /// the tail started with. The app asks this before any of them changes
    /// and stops Follow when it says no.
    /// The encoding is compared by its base: a reset that finds a BOM (or
    /// none) changes the tab's UTF-8 variant, and the tail decodes both alike.
    public func stillValid(for now: FollowBasis) -> Bool {
        let started = basis
        return now.url.standardizedFileURL.path == started.url.standardizedFileURL.path
            && now.encoding.base == started.encoding.base
            && now.editable == started.editable
    }

    deinit { source?.cancel(); retry?.cancel() }

    public func start() {
        queue.async { [self] in
            // Without the start's own identity, the file there now (as
            // before: a rotation before this point goes unseen).
            if identity == nil, let info = Self.fileInfo(url) {
                identity = DiskStamp.FileID(device: info.device, inode: info.inode)
            }
            // With the bytes shown, no date yet: the first check always
            // compares, whatever the file's date says.
            if shownBytes == nil, let (fh, st) = try? Self.openRegular(url) {
                // What the caller shows is taken to be the first bytes of the
                // file as they are now (a rewrite before this goes unseen).
                if UInt64(st.st_size) >= offset {
                    shownBytes = ShownBytes(firstBytes: offset - heldCount, of: fh)
                    shownModified = DiskStamp(st).modified
                }
                try? fh.close()
            }
            watch()
            check()
        }
    }

    /// Stops following. Returns at once, whatever `queue` is busy with (a
    /// reset read of a big file on a slow mount): no event is delivered after
    /// it returns, and the descriptor and timer are released on `queue` as soon
    /// as that read is done (`isWatching` turns false then).
    public func stop() {
        stopped = true
        queue.async { [self] in
            source?.cancel(); source = nil
            retry?.cancel(); retry = nil
        }
    }

    /// Checks the file now (the watcher calls this; tests may too).
    public func poll() { queue.async { [self] in check() } }

    /// Tests only: the next `count` reset reads fail.
    func failResetReads(_ count: Int) { queue.sync { failingResetReads = count } }

    /// How many of this process's file descriptors are open on `url`'s
    /// file (by its real path), for the tests and checks that a stopped
    /// tail leaves none behind.
    public static func descriptorsOpen(on url: URL) -> Int {
        #if os(macOS)
        guard let real = realpath(url.path, nil) else { return 0 }
        let want = String(cString: real)
        free(real)
        // The open descriptors (not 0..<getdtablesize(), which can be huge).
        // libproc (proc_pidinfo) is macOS-only; iOS has no Follow File checks.
        let pid = getpid()
        let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard size > 0 else { return 0 }
        let stride = MemoryLayout<proc_fdinfo>.stride
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(size) / stride + 16)
        let got = fds.withUnsafeMutableBytes { proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count)) }
        guard got > 0 else { return 0 }
        var n = 0
        var buf = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        for info in fds.prefix(Int(got) / stride) where fcntl(info.proc_fd, F_GETPATH, &buf) == 0 {
            if String(cString: buf) == want { n += 1 }
        }
        return n
        #else
        return 0
        #endif
    }

    static func fileInfo(_ url: URL) -> (size: UInt64, inode: UInt64, device: UInt64)? {
        var st = Darwin.stat()
        guard stat(url.path, &st) == 0 else { return nil }
        return (UInt64(st.st_size), UInt64(st.st_ino), DiskStamp(st).identity?.device ?? 0)
    }

    /// A file descriptor or timer is live (false after `stop`, once the
    /// source's cancel handler has closed its descriptor).
    public var isWatching: Bool { queue.sync { source != nil || retry != nil } }

    private func watch() {
        source?.cancel(); source = nil
        guard !stopped else { return }
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else { waitForFile(); return }
        let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .extend, .delete, .rename, .revoke, .attrib],
                                                          queue: queue)
        s.setEventHandler { [weak self, weak s] in
            guard let self, let s else { return }
            let ev = s.data
            if ev.contains(.delete) || ev.contains(.rename) || ev.contains(.revoke) {
                // Rotated: the old file is gone; follow the path.
                s.cancel()
                self.source = nil
                self.waitForFile()
            } else {
                self.check()
            }
        }
        s.setCancelHandler { close(fd) }
        source = s
        s.resume()
    }

    /// The path has no file (mid-rotation): look again every 250 ms.
    private func waitForFile() {
        guard !stopped, retry == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 0.25, repeating: 0.25)
        t.setEventHandler { [weak self] in
            guard let self, Self.fileInfo(self.url) != nil else { return }
            self.retry?.cancel(); self.retry = nil
            self.watch()
            self.check()
        }
        retry = t
        t.resume()
    }

    private func check() {
        // One descriptor for all of it: its stat (taken before reading:
        // the stamp each event carries) and the bytes. Stat-ing the path
        // and then opening it could read a file put there in between as
        // an append to the one before.
        guard !stopped, let (fh, st) = try? Self.openRegular(url) else { return }
        defer { try? fh.close() }
        let size = UInt64(st.st_size), stamp = DiskStamp(st)
        if resetPending || stamp.identity != identity || size < offset {
            // Replaced or truncated: start over.
            let replaced = stamp.identity != identity
            if replaced || source == nil { watch() }
            // Empty now (truncated to nothing, or rotated to a new empty
            // file) is a reset too: readToEnd says nil at the end, which
            // left the old text and offset in place.
            let data: Data
            do {
                if failingResetReads > 0 { failingResetReads -= 1; throw CocoaError(.fileReadUnknown) }
                #if DEBUG
                resetReadHook?()
                #endif
                data = try fh.readToEnd() ?? Data()
            } catch {
                // Still to do, however the file looks at the next check.
                resetPending = true
                return
            }
            // Stopped while the read ran: nothing of it is shown or kept.
            guard !stopped else { return }
            resetPending = false
            wholeReadAt = stamp.changeTime
            // The new file is the one followed only once it is read: had
            // its identity been taken before a failed read, the next check
            // appended its bytes past the old offset to the old file's
            // text, stamped as the new file (Sol round 3).
            identity = stamp.identity
            // The same decode Follow starts with: a character cut in half
            // at the end (the writer still busy) waits for the next append.
            if let (d, used, read) = Self.decodeShown(data, as: encoding) {
                // All of it read; what wasn't shown is held, as an append
                // holds it.
                offset = UInt64(data.count)
                heldCount = UInt64(data.count - used)
                shownBytes = read
                shownIsText = true
                shownModified = stamp.modified
                dominant = d.lineEnding
                emit(.reset(d.text), shown: UInt64(used), stamp, lineEnding: d.lineEnding, breaks: d.mixedLineEndings ? d.lineBreaks : nil,
                     encoding: d.encoding)
            } else {
                offset = UInt64(data.count)
                heldCount = 0
                shownBytes = ShownBytes(data)
                shownModified = stamp.modified
                let raw = String(decoding: data, as: UTF8.self)
                let le = TextCodec.detectLineEnding(raw).0
                dominant = le
                shownIsText = false
                emit(.reset(TextCodec.normalizeLineEndings(raw)), shown: nil, stamp, lineEnding: le, breaks: nil)
            }
            return
        }
        // The bytes already shown must still be the file's first bytes: a
        // writer that overwrote them in place changed neither the size nor
        // the identity. Checked when something was appended, or the date
        // moved, so a quiet file costs nothing. An append to a long file
        // compares its start and end only; its stamp keeps the change time
        // of the last whole read, so a save compares the rest. A date that
        // moved with nothing appended is no append (a rewrite, or `touch`):
        // all of it is read, up to `fullCheckCap`.
        // Nothing to compare with (the first read failed): read it all.
        if size > offset || stamp.modified != shownModified {
            guard let seen = shownBytes, seen.stillFirst(in: fh, all: size <= offset && seen.count <= fullCheckCap) else {
                resetPending = true
                check()
                return
            }
            if size <= offset { shownModified = stamp.modified }
        }
        guard size > offset else { return }
        do {
            // From the end of the text shown: the held bytes are read again
            // with the new ones, through this descriptor, as they are now.
            let start = offset - heldCount
            try fh.seek(toOffset: start)
            #if DEBUG
            appendReadHook?()
            #endif
            // Shorter than the fstat said (cut since, and perhaps written anew): no append, the file is read again.
            guard let bytes = try fh.read(upToCount: Int(size - start)), UInt64(bytes.count) == size - start else {
                resetPending = true
                check()
                return
            }
            // A BOM written to a file of which nothing is shown yet
            // (followed empty, or a reset to nothing): that version's own
            // BOM, so the whole file is read as a reset, which decodes it
            // and carries its encoding, rather than appended as text
            // (U+FEFF on one macOS, dropped on another, and the tab kept
            // the encoding it had: a save lost the BOM). UTF-8's, or the
            // UTF-16 byte order's: 0.6.1 before Astra's review checked
            // UTF-8's only, so a UTF-16 log truncated before its writer
            // wrote the new BOM showed it as U+FEFF, stamped as the file,
            // and an unedited save wrote two BOMs. A BOM split across
            // writes is held (half a character) until it is whole.
            if start == 0, !encoding.familyBOM.isEmpty, bytes.starts(with: encoding.familyBOM) {
                resetPending = true
                check()
                return
            }
            offset = start + UInt64(bytes.count)
            heldCount = 0
            // Hold back a character cut in half at the end (all of it while
            // no whole character has come yet).
            var text: String?
            if let (s, used) = Self.decodePrefix(bytes, encoding, { Self.decodeAppended($0, encoding) }) {
                text = s
                heldCount = UInt64(bytes.count - used)
            } else {
                // Bytes that aren't text in this encoding are skipped, so
                // the text no longer stands for the file's bytes: no size
                // from here on until a faithful reset (a later append
                // stamped the whole file and ⌘S dropped them silently).
                lossy = true
                shownIsText = false
            }
            // What is shown from here on, from the bytes just read (never
            // the file read again, which may have changed since).
            func note() {
                shownBytes?.add(bytes.prefix(bytes.count - Int(heldCount)))
                shownModified = stamp.modified
            }
            guard var s = text, !s.isEmpty else { note(); return }
            // A CR at the very end may be the first half of a CRLF.
            if s.hasSuffix("\r"), let cr = "\r".data(using: encoding.foundation) {
                s.removeLast()
                heldCount += UInt64(cr.count)
            }
            note()
            guard !s.isEmpty else { return }
            var rec: TextCodec.BreakRecorder? = TextCodec.BreakRecorder(dominant: dominant, ascii: false)
            let appended = TextCodec.normalizeLineEndings(s, recording: &rec)
            let odd = rec.map { LineBreaks(dominant: dominant, others: $0.others) }
            emit(.appended(appended), shown: lossy ? nil : offset - heldCount, stamp,
                 lineEnding: nil, breaks: odd?.isMixed == true ? odd : nil)
        } catch {
            return
        }
    }

    /// Appended bytes as text, nil if they aren't text in `encoding`. They
    /// come after bytes already shown, so a U+FEFF at their start is text,
    /// never a BOM: UTF-8 is checked and decoded by the project's own
    /// strict decoder (TextCodec.isValidUTF8, then the standard library,
    /// which keeps U+FEFF), the same on every macOS. Foundation's UTF-8
    /// decoding drops a leading U+FEFF on macOS 26, and Follow stamped the
    /// bytes as shown all the same: a second BOM appended on its own was
    /// missing from the tab, and ⌘S wrote the file three bytes short.
    /// UTF-16 the same way (TextCodec.decodeUTF16: its byte order, every
    /// U+FEFF kept, a surrogate not in a pair refused), so it no longer
    /// depends on what Foundation does with a U+FEFF on a given macOS.
    /// The 8-bit encodings have no BOM and map every byte (or refuse it)
    /// the same way: Foundation.
    static func decodeAppended(_ bytes: Data, _ encoding: TextEncoding) -> String? {
        switch encoding.base {
        case .utf8, .utf8BOM:
            guard TextCodec.isValidUTF8(bytes) else { return nil }
            return bytes.withUnsafeBytes { String(decoding: $0.bindMemory(to: UInt8.self), as: UTF8.self) }
        case .utf16LE, .utf16LENoBOM: return TextCodec.decodeUTF16(bytes, bigEndian: false)
        case .utf16BE, .utf16BENoBOM: return TextCodec.decodeUTF16(bytes, bigEndian: true)
        case .latin1, .windows1252, .macRoman: return String(data: bytes, encoding: encoding.foundation)
        }
    }

    /// Decodes the longest prefix of `bytes` that ends on a whole character:
    /// the text and how many bytes it used. UTF-16 never counts an odd
    /// byte (Foundation would decode it by dropping it, and the next
    /// append would start out of alignment).
    static func decodePrefix<T>(_ bytes: Data, _ encoding: TextEncoding, _ decode: (Data) -> T?) -> (T, Int)? {
        let utf16 = encoding.isUTF16
        let first = utf16 ? bytes.count % 2 : 0
        for cut in stride(from: first, through: min(first + 3, bytes.count), by: utf16 ? 2 : 1) {
            if let t = decode(bytes.prefix(bytes.count - cut)) { return (t, bytes.count - cut) }
        }
        return nil
    }

    /// The whole file as Follow first shows it (and shows it again after a
    /// reset): the decoded text and the byte count it covers, which is the
    /// offset to follow from. A character cut in half at the end is left
    /// for the first append. So is a CR at the very end, as an append
    /// holds it: it may be the first half of a CRLF the writer hasn't
    /// finished, and taken as a break of its own it made that CRLF two
    /// breaks once the LF came (0.5.4 before review 3). Nil: the file
    /// isn't text in `encoding`. Read in its base (TextEncoding.base):
    /// whether there is a UTF-8 BOM is up to `data`, never to the file
    /// followed before.
    /// The CR is found in the bytes before decoding, so the text is
    /// decoded once (a second whole decode, while the first was still
    /// live, doubled the work and the peak memory of starting Follow).
    public static func decodeWhole(_ data: Data, as encoding: TextEncoding) -> (DecodedText, Int)? {
        let decode = { (d: Data) in TextCodec.decode(d, as: encoding.base) }
        if let end = heldCR(data, encoding), let (d, used) = decodePrefix(data.prefix(end), encoding, decode), used == end {
            return (d, used)
        }
        return decodePrefix(data, encoding, decode)
    }

    /// `decodeWhole` and the bytes it shows, hashed beside the decode: the
    /// start of Follow (on the main thread) and a reset take no longer.
    public static func decodeShown(_ data: Data, as encoding: TextEncoding) -> (DecodedText, Int, ShownBytes)? {
        // All but the end, where a few bytes may be held back.
        let sure = max(0, data.count - 16)
        let both = ContentHasher.sideBySide(data.count, { ShownBytes(data.prefix(sure)) }, { decodeWhole(data, as: encoding) })
        guard let (d, used) = both.1 else { return nil }
        var read = both.0
        if used >= sure { read.add(data.prefix(used).dropFirst(sure)) } else { read = ShownBytes(data.prefix(used)) }
        return (d, used, read)
    }

    /// Where a CR that ends `data`'s whole characters starts (UTF-16: the
    /// CR may come before an odd byte, the first half of an LF). Nil: no
    /// such CR.
    static func heldCR(_ data: Data, _ encoding: TextEncoding) -> Int? {
        guard let cr = "\r".data(using: encoding.foundation), !cr.isEmpty else { return nil }
        let utf16 = encoding.isUTF16
        let end = data.count - (utf16 ? data.count % 2 : 0)
        guard end >= cr.count, data[data.startIndex + end - cr.count ..< data.startIndex + end].elementsEqual(cr) else { return nil }
        return end - cr.count
    }

    private func emit(_ e: Event, shown: UInt64?, _ stamp: DiskStamp, lineEnding: LineEnding?, breaks: LineBreaks?,
                      encoding: TextEncoding? = nil) {
        guard !stopped else { return }
        lossy = shown == nil
        var stamp = stamp.showing(shown)
        if shown != nil, shownIsText { stamp.digest = shownBytes?.digest }
        stamp.changeTime = wholeReadAt
        let h = handler, s = Shown(bytes: shown, stamp: stamp, lineEnding: lineEnding, lineBreaks: breaks,
                                   encoding: encoding)
        // Asked again when it runs: one still queued when Follow stopped
        // must not reach a tail started since (its text would show twice).
        callbackQueue.async { [weak self] in
            guard let self, !self.stopped else { return }
            h(e, s)
        }
    }
}

/// Why Follow stopped, as the notice tells the user (the tab says which of
/// these it was; FileTail.stopReason maps a changed basis field to one).
public enum FollowStop: Equatable, Sendable {
    case savedElsewhere, movedOrRenamed, reopenedInEncoding, encodingChanged, lineEndingsChanged, madeEditable

    public var message: String {
        switch self {
        case .savedElsewhere: return String(localized: "Follow stopped: the file was saved elsewhere.")
        case .movedOrRenamed: return String(localized: "Follow stopped: the file was moved or renamed.")
        case .reopenedInEncoding: return String(localized: "Follow stopped: the file was reopened in another encoding.")
        case .encodingChanged: return String(localized: "Follow stopped: the encoding was changed.")
        case .lineEndingsChanged: return String(localized: "Follow stopped: the line endings were changed.")
        case .madeEditable: return String(localized: "Follow stopped: the tab was made editable.")
        }
    }
}

extension FileTail {
    /// Which change made `stillValid(for: now)` false, nil if none did. The
    /// file's URL changing is `urlChange` (a Save As or a rename: only the
    /// caller knows), the encoding's is `encodingChange` (a reopen or a
    /// save-as-encoding).
    public func stopReason(for now: FollowBasis, urlChange: FollowStop = .movedOrRenamed,
                           encodingChange: FollowStop = .reopenedInEncoding) -> FollowStop? {
        guard !stillValid(for: now) else { return nil }
        let started = basis
        if now.url.standardizedFileURL.path != started.url.standardizedFileURL.path { return urlChange }
        if now.encoding.base != started.encoding.base { return encodingChange }
        return .madeEditable
    }
}

/// The three things a followed tab's text depends on (see FileTail.stillValid).
public struct FollowBasis: Equatable, Sendable {
    public var url: URL
    public var encoding: TextEncoding
    /// Typing is allowed in the tab.
    public var editable: Bool
    public init(url: URL, encoding: TextEncoding, editable: Bool) {
        self.url = url; self.encoding = encoding; self.editable = editable
    }
}

/// Save as Encoding on a followed tab: whether the conversion goes ahead,
/// and so whether Follow's "the encoding was changed" stop applies. A refused
/// conversion changes nothing, so it must stop nothing.
public enum FollowConversion {
    /// True when the conversion is accepted (the text survives `encoding`).
    public static func stopsFollow(text: String, converting encoding: TextEncoding) -> Bool {
        TextCodec.canEncode(text, as: encoding)
    }
}
