import Foundation

/// The encodings Cedric reads and writes.
public enum TextEncoding: String, CaseIterable, Codable, Sendable {
    case utf8
    case utf8BOM
    case utf16LE
    /// UTF-16 LE written without a BOM (recognised by its zero bytes):
    /// held apart from `utf16LE` as `utf8` is from `utf8BOM`, so a save
    /// writes the file back without one. Before 0.6.1 both were `utf16LE`
    /// and every save added a BOM, and a reload's ⌘Z between a version
    /// with one and one without looked clean (Astra, 0.6.1 review).
    case utf16LENoBOM
    case utf16BE
    case utf16BENoBOM
    case latin1
    case windows1252
    case macRoman

    public var displayName: String {
        switch self {
        case .utf8: return "UTF-8"
        case .utf8BOM: return String(localized: "UTF-8 with BOM")
        case .utf16LE: return "UTF-16 LE"
        case .utf16BE: return "UTF-16 BE"
        case .utf16LENoBOM: return String(localized: "UTF-16 LE without BOM")
        case .utf16BENoBOM: return String(localized: "UTF-16 BE without BOM")
        case .latin1: return String(localized: "Latin-1 (ISO 8859-1)")
        case .windows1252: return String(localized: "Windows-1252 (Western)")
        case .macRoman: return String(localized: "Mac Roman")
        }
    }

    /// The name without its long form ("Latin-1"), for "Latin-1 (guessed)".
    public var shortName: String {
        switch self {
        case .latin1: return "Latin-1"
        case .windows1252: return "Windows-1252"
        default: return displayName
        }
    }

    /// The encoding to read a file's bytes in, for a tab whose encoding
    /// (picked by hand, or detected from the version it last read) is
    /// this one: the base encoding, without the last version's BOM. UTF-8
    /// with or without a BOM is decided by the bytes read now, never kept
    /// from before: a tab that read a version with a BOM, given one
    /// without (Reload, Follow File's rotation), saved a BOM the file
    /// never had, and the reverse dropped one. TextCodec.decode as UTF-8
    /// gives UTF-8 with BOM when the bytes start with one. UTF-16 the
    /// same: read in its byte order, with or without a BOM as the bytes
    /// have it (TextCodec.decode).
    public var base: TextEncoding {
        switch self {
        case .utf8BOM: return .utf8
        case .utf16LENoBOM: return .utf16LE
        case .utf16BENoBOM: return .utf16BE
        default: return self
        }
    }

    /// UTF-16, with a BOM or without, in either byte order.
    var isUTF16: Bool { base == .utf16LE || base == .utf16BE }

    /// The BOM a file in this encoding's family may start with (UTF-8's
    /// for UTF-8 with or without one, the byte order's for UTF-16); none
    /// for the 8-bit encodings.
    var familyBOM: [UInt8] {
        switch base {
        case .utf8: return TextEncoding.utf8BOM.bom
        case .utf16LE, .utf16BE: return base.bom
        default: return []
        }
    }

    public var bom: [UInt8] {
        switch self {
        case .utf8BOM: return [0xEF, 0xBB, 0xBF]
        case .utf16LE: return [0xFF, 0xFE]
        case .utf16BE: return [0xFE, 0xFF]
        case .utf8, .utf16LENoBOM, .utf16BENoBOM, .latin1, .windows1252, .macRoman: return []
        }
    }

    var foundation: String.Encoding {
        switch self {
        case .utf8, .utf8BOM: return .utf8
        case .utf16LE, .utf16LENoBOM: return .utf16LittleEndian
        case .utf16BE, .utf16BENoBOM: return .utf16BigEndian
        case .latin1: return .isoLatin1
        case .windows1252: return .windowsCP1252
        case .macRoman: return .macOSRoman
        }
    }
}

public enum LineEnding: String, CaseIterable, Codable, Sendable {
    case lf, crlf, cr

    public var displayName: String {
        switch self {
        case .lf: return "LF"
        case .crlf: return "CRLF"
        case .cr: return "CR"
        }
    }

    public var string: String {
        switch self {
        case .lf: return "\n"
        case .crlf: return "\r\n"
        case .cr: return "\r"
        }
    }
}

/// A file's text as Cedric edits it: decoded, with line endings
/// normalised to "\n", plus what to write back.
public struct DecodedText: Sendable {
    public var text: String
    public var encoding: TextEncoding
    public var lineEnding: LineEnding
    /// The file mixed line endings (`lineEnding` is the most common).
    public var mixedLineEndings: Bool
    /// The bytes look like a binary file (`TextCodec.looksBinary`).
    public var looksBinary = false
    /// Not valid UTF-8, no BOM and not UTF-16: `encoding` is a guess at
    /// an 8-bit one (`guessEightBit`). Never when an encoding was asked for.
    public var encodingGuessed = false
    /// Mixed line endings only: the breaks that aren't `lineEnding`, so a
    /// save writes each back as it was (LineBreaks). Made in the same pass
    /// that turns CR and CRLF into LF, not a pass of its own.
    public var lineBreaks: LineBreaks?
    /// UTF-8 only: how many "\n" the text has, from the decode's own scan
    /// (LF, CRLF and CR, each now one LF), for LineIndex's reservation.
    /// A hint: bytes that changed while being read can make it wrong.
    public var newlineCount: Int?
    /// A binary property list shown as XML (`PlistFile`): `text` is its XML
    /// form and this is the file's own bytes, which a save with the text
    /// unchanged writes back as they were. Nil for every other file.
    public var binaryPlist: Data?
}

public enum TextCodec {
    /// Detects the encoding: a BOM, else valid UTF-8, else UTF-16 by its
    /// pattern of zero bytes, else one of the 8-bit Western encodings
    /// (`guessEightBit`).
    public static func detectEncoding(_ data: Data) -> TextEncoding {
        if let bomOrUTF16 = detectBOMOrUTF16(data) { return bomOrUTF16 }
        if isValidUTF8(data) { return .utf8 }
        return guessEightBit(data)
    }

    /// The encoding a BOM names, else UTF-16 without one (`guessUTF16`).
    static func detectBOMOrUTF16(_ data: Data) -> TextEncoding? {
        let head = [UInt8](data.prefix(4))
        if head.starts(with: [0xEF, 0xBB, 0xBF]) { return .utf8BOM }
        if head.starts(with: [0xFF, 0xFE]) { return .utf16LE }
        if head.starts(with: [0xFE, 0xFF]) { return .utf16BE }
        return guessUTF16(data)
    }

    /// Whether `data` starts with a UTF-32 byte-order mark (FF FE 00 00,
    /// 00 00 FE FF) and holds whole four-byte units, or, cut off part way
    /// through one, has only UTF-32 characters before the cut (astra-533).
    /// Text in UTF-16 LE that starts with a NUL is not such a file: two of
    /// its characters read as one UTF-32 unit are no character. Cedric doesn't read or
    /// write UTF-32: the little-endian BOM is also UTF-16 LE's BOM followed
    /// by a NUL, and reading it as UTF-16 shows a NUL after every character
    /// and writes the file back as UTF-16 (astra-517, sonnet-08). Such a
    /// file is refused as not text, never reinterpreted.
    public static func hasUTF32BOM(_ data: Data) -> Bool {
        guard data.count >= 4 else { return false }
        let head = [UInt8](data.prefix(4))
        let little = head == [0xFF, 0xFE, 0x00, 0x00]
        guard little || head == [0x00, 0x00, 0xFE, 0xFF] else { return false }
        if data.count % 4 == 0 { return true }
        guard data.count >= 8 else { return false }
        let units = [UInt8](data.prefix(binarySample))
        for at in stride(from: 4, through: units.count - 4, by: 4) {
            var value: UInt32 = 0
            for k in 0..<4 {
                let byte = UInt32(units[at + (little ? 3 - k : k)])
                value = value << 8 | byte
            }
            if Unicode.Scalar(value) == nil { return false }
        }
        return true
    }

    /// UTF-32 isn't read: see `hasUTF32BOM`. (One place to turn the refusal
    /// off or on for the three callers.)
    static func utf32Refused(_ data: Data) -> Bool { hasUTF32BOM(data) }

    /// How much of a file `looksBinary` reads.
    public static let binarySample = 8_192

    /// Whether `data` looks like a binary file rather than text: in its
    /// first 8 KB, a NUL byte, or more than 10% control characters (other
    /// than tab, line breaks, form feed, backspace and escape, which logs
    /// and terminal output use). Text Cedric reads is never binary: a
    /// UTF-8 or UTF-16 byte-order mark, or UTF-16 without one (its zero
    /// bytes fall in one parity, `guessUTF16`), unless what that reads as
    /// is itself more than 10% control characters: small numbers in two
    /// bytes each, not text (astra-631).
    public static func looksBinary(_ data: Data) -> Bool {
        let sample = data.prefix(binarySample)
        guard !sample.isEmpty else { return false }
        if utf32Refused(data) { return true }
        let head = [UInt8](sample.prefix(3))
        if head.starts(with: [0xEF, 0xBB, 0xBF]) || head.starts(with: [0xFF, 0xFE]) || head.starts(with: [0xFE, 0xFF]) { return false }
        if let guess = guessUTF16(sample) {
            let units = [UInt8](sample)
            let low = guess == .utf16LENoBOM ? 0 : 1
            var controls = 0
            for at in stride(from: 0, to: units.count - 1, by: 2) where units[at + 1 - low] == 0 && isControl(units[at + low]) { controls += 1 }
            return controls * 10 > units.count / 2
        }
        var controls = 0
        for b in sample {
            if b == 0 { return true }
            if isControl(b) { controls += 1 }
        }
        return controls * 10 > sample.count
    }

    /// A control character text files don't use (see `looksBinary`).
    private static func isControl(_ b: UInt8) -> Bool {
        (b < 0x20 && b != 9 && b != 10 && b != 13 && b != 12 && b != 8 && b != 0x1B) || b == 0x7F
    }

    /// Not UTF-8: Windows-1252, Mac Roman or Latin-1, from the bytes over
    /// 0x7F in the first 64 KB. Each candidate is scored on what those
    /// bytes decode to: lowercase letters and common punctuation (curly
    /// quotes, dashes, …, €) count for it; control characters, symbols
    /// (√, ◊, ‡) and a capital letter straight after a lowercase one
    /// ("donÕt", "cafÈ") count against. Ties go to Windows-1252, which
    /// reads like Latin-1 for 0xA0–0xFF; Latin-1 is kept when no byte is
    /// in 0x80–0x9F (where the two differ), as before.
    static func guessEightBit(_ data: Data) -> TextEncoding {
        var win = 0, mac = 0
        var c1 = false
        var prev: UInt8 = 0
        for b in data.prefix(65536) {
            if b >= 0x80 {
                if b < 0xA0 { c1 = true }
                let lowerBefore = prev >= 0x61 && prev <= 0x7A
                win += EightBit.score(EightBit.windows[Int(b) - 0x80], lowerBefore: lowerBefore)
                mac += EightBit.score(EightBit.mac[Int(b) - 0x80], lowerBefore: lowerBefore)
            }
            prev = b
        }
        if mac > win { return .macRoman }
        return c1 ? .windows1252 : .latin1
    }

    /// UTF-16 without a BOM: mostly ASCII (zero bytes in one parity), or
    /// another script (`guessUTF16Script`).
    static func guessUTF16(_ data: Data) -> TextEncoding? {
        let sample = data.prefix(4096)
        guard sample.count >= 4, sample.count % 2 == 0 else { return nil }
        var evenZeros = 0, oddZeros = 0
        for (k, byte) in sample.enumerated() where byte == 0 {
            if k % 2 == 0 { evenZeros += 1 } else { oddZeros += 1 }
        }
        let half = sample.count / 2
        if oddZeros * 10 > half * 6, evenZeros * 10 < half { return .utf16LENoBOM }
        if evenZeros * 10 > half * 6, oddZeros * 10 < half { return .utf16BENoBOM }
        return guessUTF16Script(sample)
    }

    /// UTF-16 bytes in the given byte order as text, by the project's own
    /// strict decoder, the same on every macOS: nil for an odd byte count
    /// or a surrogate that isn't half of a pair (a high one at the very
    /// end included, so a caller cutting at whole characters holds it for
    /// the next bytes). Every U+FEFF is text: there is no BOM to look for
    /// here (the caller has dropped the file's one). This is what
    /// Foundation's `String(data:encoding:)` gave on the macOS versions
    /// tried, pinned so it doesn't depend on one.
    static func decodeUTF16(_ data: Data, bigEndian: Bool) -> String? {
        guard data.count % 2 == 0 else { return nil }
        var units = [UInt16]()
        units.reserveCapacity(data.count / 2)
        var pendingHigh = false
        let ok: Bool = data.withUnsafeBytes { raw in
            var i = 0
            while i < raw.count {
                let a = UInt16(raw[i]), b = UInt16(raw[i + 1])
                let u = bigEndian ? a << 8 | b : b << 8 | a
                if UTF16.isLeadSurrogate(u) {
                    if pendingHigh { return false }
                    pendingHigh = true
                } else if UTF16.isTrailSurrogate(u) {
                    if !pendingHigh { return false }
                    pendingHigh = false
                } else if pendingHigh {
                    return false
                }
                units.append(u)
                i += 2
            }
            return !pendingHigh
        }
        guard ok else { return nil }
        return String(decoding: units, as: UTF16.self)
    }

    static func isValidUTF8(_ data: Data) -> Bool {
        data.withUnsafeBytes { scanUTF8($0).valid }
    }

    /// What one pass over UTF-8 bytes found (`scanUTF8`).
    struct UTF8Scan: Equatable {
        /// Valid UTF-8 (overlongs, surrogates, past U+10FFFF and truncated
        /// sequences are not). The counts stop at the first invalid byte.
        var valid = true
        /// No byte over 0x7F.
        var ascii = true
        /// Line breaks: "\n" alone, "\r\n", "\r" alone.
        var lf = 0, crlf = 0, cr = 0
    }

    /// One pass over `bytes`: UTF-8 validity, whether they are all ASCII,
    /// and the line endings. Eight bytes at a time while they are ASCII
    /// with no CR (the usual log or source file); byte by byte through
    /// anything else.
    static func scanUTF8(_ bytes: UnsafeRawBufferPointer) -> UTF8Scan {
        var s = UTF8Scan()
        guard let base = bytes.baseAddress else { return s }
        let n = bytes.count
        let b = base.assumingMemoryBound(to: UInt8.self)
        let high: UInt64 = 0x8080_8080_8080_8080, low7: UInt64 = 0x7F7F_7F7F_7F7F_7F7F
        let lfs: UInt64 = 0x0A0A_0A0A_0A0A_0A0A, crs: UInt64 = 0x0D0D_0D0D_0D0D_0D0D
        /// Bit 7 of each byte of `w` that is zero (exact: no carries between bytes).
        @inline(__always) func zeroBytes(_ w: UInt64) -> UInt64 { ~(((w & low7) &+ low7) | w) & high }
        var i = 0
        while i < n {
            if i + 8 <= n {
                let w = base.loadUnaligned(fromByteOffset: i, as: UInt64.self)
                if w & high == 0, zeroBytes(w ^ crs) == 0 {
                    s.lf += zeroBytes(w ^ lfs).nonzeroBitCount
                    i += 8
                    continue
                }
            }
            let c = b[i]
            if c < 0x80 {
                if c == 13 {
                    if i + 1 < n, b[i + 1] == 10 { s.crlf += 1; i += 2; continue }
                    s.cr += 1
                } else if c == 10 {
                    s.lf += 1
                }
                i += 1
                continue
            }
            s.ascii = false
            let len: Int
            if c & 0xE0 == 0xC0 { len = 2; if c < 0xC2 { s.valid = false; return s } }
            else if c & 0xF0 == 0xE0 { len = 3 }
            else if c & 0xF8 == 0xF0 { len = 4; if c > 0xF4 { s.valid = false; return s } }
            else { s.valid = false; return s }
            if i + len > n { s.valid = false; return s }
            for k in 1..<len where b[i + k] & 0xC0 != 0x80 { s.valid = false; return s }
            let c1 = b[i + 1]
            if len == 3 {
                if c == 0xE0 && c1 < 0xA0 { s.valid = false; return s }    // overlong
                if c == 0xED && c1 >= 0xA0 { s.valid = false; return s }   // surrogates
            } else if len == 4 {
                if c == 0xF0 && c1 < 0x90 { s.valid = false; return s }
                if c == 0xF4 && c1 >= 0x90 { s.valid = false; return s }
            }
            i += len
        }
        return s
    }

    /// The most common line ending, and whether more than one kind occurs.
    static func lineEnding(lf: Int, crlf: Int, cr: Int) -> (LineEnding, mixed: Bool) {
        let kinds = [lf, crlf, cr].filter { $0 > 0 }.count
        let ending: LineEnding = crlf > lf && crlf >= cr ? .crlf : cr > lf && cr > crlf ? .cr : .lf
        return (ending, kinds > 1)
    }

    /// With `shareBytes`, text at least this long (bytes, all ASCII, no
    /// CR) is read straight from the data's bytes rather than copied into a
    /// new string: a 1 GB log was a 1 GB copy on top of the editor's own.
    /// Below it, a copy.
    static let sharedBytesMinimum = 16 * 1024 * 1024

    /// The file's bytes as they are now, in memory of their own (read, not
    /// mapped): the bytes `decode(_:shareBytes:)` may keep. A mapped file
    /// shows a later write through it, so a same-length rewrite while it
    /// was checked, indexed and copied gave text that wasn't the bytes
    /// checked, and a truncation faulted reading past the end.
    ///
    /// Only a regular file, judged by what was opened: a path checked
    /// before and swapped for a FIFO since blocked `open` (no writer) or
    /// `read` forever, on the large-open queue or a synchronous restore.
    /// So the open doesn't wait (O_NONBLOCK), the opened file is checked
    /// (fstat), and only then are reads made blocking again.
    ///
    /// `maxBytes`: a file larger than this when opened (its size by the
    /// opened descriptor, not a size seen earlier), or one that grows past
    /// it while read, is refused (`fileReadTooLarge`, `isTooLarge`) with
    /// no more than `maxBytes + 1` bytes ever held: Find in Files' size
    /// limit came from its directory walk, so a file that grew or was
    /// replaced since was read whole however large.
    public static func snapshot(of url: URL, maxBytes: Int? = nil) throws -> Data {
        try snapshotStamped(of: url, maxBytes: maxBytes).data
    }

    /// `snapshot(of:maxBytes:)` and the stamp of the file it read, from
    /// the same open descriptor (`fstat` before the read): a stamp taken
    /// from the path could be another file's (a link retargeted, an
    /// atomic replace) than the bytes read.
    public static func snapshotStamped(of url: URL, maxBytes: Int? = nil) throws -> (data: Data, stamp: DiskStamp) {
        let r = try snapshotStamped(of: url, maxBytes: maxBytes, stopAtBinary: false)
        return (r.data ?? Data(), r.stamp)
    }

    /// `snapshotStamped` for a big file: `progress` is told how many bytes
    /// are in and can cancel the read (`userCancelled`, nothing kept).
    public static func snapshotStamped(of url: URL, progress: LoadProgress) throws -> (data: Data, stamp: DiskStamp) {
        let r = try snapshotStamped(of: url, maxBytes: nil, stopAtBinary: false, progress: progress)
        return (r.data ?? Data(), r.stamp)
    }

    /// The rest of an open file, read as `snapshotStamped(of:progress:)` reads one: it reports how far it has got and
    /// stops, throwing `userCancelled`, when cancelled. `fd` stays open.
    public static func contents(of fd: Int32, at url: URL, progress: LoadProgress?) throws -> Data {
        var st = stat()
        let size = fstat(fd, &st) == 0 ? Int(st.st_size) : 0
        progress?.begin(total: size)
        return try readAll(fd, url: url, sizeHint: size, limit: nil, stopAtBinary: false, progress: progress) ?? Data()
    }

    /// `snapshotStamped`, optionally stopping early: with `stopAtBinary`, a
    /// file whose first 8 KB look binary (`looksBinary`) is not read any
    /// further and comes back with nil `data` (and its stamp), so opening a
    /// multi-hundred-megabyte binary into the hex view reads 8 KB, not the
    /// file. (For `maxBytes: nil`: a limit is checked first, as ever.)
    static func snapshotStamped(of url: URL, maxBytes: Int?, stopAtBinary: Bool,
                                progress: LoadProgress? = nil) throws -> (data: Data?, stamp: DiskStamp) {
        let fd = Darwin.open(url.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw readError(url, errno) }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0 else { throw readError(url, errno) }
        guard st.st_mode & S_IFMT == S_IFREG else { throw notRegularFile(url) }
        let limit = maxBytes.map { max($0, 0) }
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETFL, flags & ~O_NONBLOCK) == 0 else { throw readError(url, errno) }
        if let limit, Int(st.st_size) > limit { throw tooLarge(url) }
        progress?.begin(total: Int(st.st_size))
        let data = try readAll(fd, url: url, sizeHint: Int(st.st_size), limit: limit, stopAtBinary: stopAtBinary, progress: progress)
        return (data, DiskStamp(st))
    }

    /// Everything left to read from `fd`, into memory of its own: room for
    /// `sizeHint` bytes, more if the file grows while read, but never more
    /// than `limit + 1` (enough to see it is too large: `tooLarge`).
    ///
    /// `stopAtBinary`: once the first 8 KB are in (or the whole file, if
    /// smaller), a file that looks binary (`looksBinary`) is not read any
    /// further: nil. The buffer is mapped, so what is not read is not paid for.
    static func readAll(_ fd: Int32, url: URL, sizeHint: Int, limit: Int?) throws -> Data {
        try readAll(fd, url: url, sizeHint: sizeHint, limit: limit, stopAtBinary: false) ?? Data()
    }

    /// `progress`: reports the bytes read after each read (at most
    /// `LoadProgress.readChunk` at a time) and is looked at before each: once
    /// cancelled, the buffer is freed and `userCancelled` thrown, so nothing
    /// is held or written.
    static func readAll(_ fd: Int32, url: URL, sizeHint: Int, limit: Int?, stopAtBinary: Bool,
                        progress: LoadProgress? = nil) throws -> Data? {
        // Saturating: `maxBytes: Int.max` (no real limit) must not trap.
        let ceiling = limit.map { $0 == Int.max ? $0 : $0 + 1 } ?? Int.max
        let hint = max(sizeHint, 0)
        // A big file's buffer is mapped (BigBuffer): freed once its text
        // is in a tab's storage, it leaves the app's memory at once.
        var capacity = max(1, min(hint == Int.max ? hint : hint + 1, ceiling))
        guard var buffer = BigBuffer.allocate(capacity) else { throw CocoaError(.fileReadTooLarge, userInfo: [NSFilePathErrorKey: url.path]) }
        var count = 0
        var probed = !stopAtBinary
        // Whether the first bytes read say binary (false once probed).
        func looksBinaryNow() -> Bool {
            probed = true
            let head = Data(bytesNoCopy: buffer, count: min(count, binarySample), deallocator: .none)
            return looksBinary(head)
        }
        while true {
            if let progress, progress.isCancelled {
                BigBuffer.free(buffer, count: capacity)
                throw CocoaError(.userCancelled)
            }
            if !probed, count >= min(binarySample, hint) , looksBinaryNow() {
                BigBuffer.free(buffer, count: capacity)
                return nil
            }
            if count == capacity {
                if capacity >= ceiling {
                    BigBuffer.free(buffer, count: capacity)
                    throw tooLarge(url)
                }
                let wanted = capacity > ceiling / 2 ? ceiling : capacity * 2
                guard let grown = BigBuffer.grow(buffer, count: capacity, to: wanted) else {
                    BigBuffer.free(buffer, count: capacity)
                    throw CocoaError(.fileReadTooLarge, userInfo: [NSFilePathErrorKey: url.path])
                }
                buffer = grown
                capacity = wanted
            }
            // Until probed, the first read is only as big as the probe.
            let want = probed ? (progress == nil ? Int(Int32.max) : LoadProgress.readChunk) : max(1, binarySample - count)
            let n = read(fd, buffer + count, min(capacity - count, want))
            if n == 0 {
                if !probed, looksBinaryNow() { BigBuffer.free(buffer, count: capacity); return nil }
                break
            }
            if n < 0 {
                if errno == EINTR { continue }
                let e = errno
                BigBuffer.free(buffer, count: capacity)
                throw readError(url, e)
            }
            count += n
            progress?.advance(to: count)
        }
        if let limit, count > limit {
            BigBuffer.free(buffer, count: capacity)
            throw tooLarge(url)
        }
        let room = capacity
        return Data(bytesNoCopy: buffer, count: count, deallocator: .custom { p, _ in BigBuffer.free(p, count: room) })
    }

    /// What tests run around a read (`readText`, Find in Files): `before`
    /// just before a file's bytes are read, `after` once they're read and
    /// before they're decoded, to swap or change the file there. Passed
    /// per call or per search, never kept globally: tests run in parallel.
    public struct ReadHooks: Sendable {
        public var before: (@Sendable (URL) -> Void)?
        public var after: (@Sendable (URL) -> Void)?
        public init(before: (@Sendable (URL) -> Void)? = nil, after: (@Sendable (URL) -> Void)? = nil) {
            self.before = before
            self.after = after
        }
    }

    /// The file at `url` read (`snapshot(of:)`, bytes of its own) and
    /// decoded (`decode`); nil if the bytes aren't text in that encoding.
    /// Reload, reopening and Find in Files read this way: mapped, a file
    /// rewritten in place while it was scanned and converted gave text
    /// with line-ending notes from other bytes (a same-size rewrite that
    /// keeps the CRLF count and adds a lone CR fits the room the scan gave,
    /// so nothing noticed), which a later save wrote back; and a file
    /// truncated meanwhile faulted on the pages past its end. A path
    /// swapped for a FIFO since it was checked is refused, not waited on
    /// (reading it mapped blocked Reload or the search for good).
    public static func readText(at url: URL, as encoding: TextEncoding? = nil, shareBytes: Bool = false,
                                hooks: ReadHooks? = nil) throws -> DecodedText? {
        try readTextStamped(at: url, as: encoding, shareBytes: shareBytes, hooks: hooks).text
    }

    /// `readText` and the stamp of the file the bytes came from (the same
    /// descriptor: `snapshotStamped`). `hashing`: the stamp carries the
    /// digest of those bytes (a tab's read: DiskCheck compares it later).
    public static func readTextStamped(at url: URL, as encoding: TextEncoding? = nil, shareBytes: Bool = false,
                                       hooks: ReadHooks? = nil, forOpen: Bool = false, hashing: Bool = false,
                                       progress: LoadProgress? = nil) throws -> (text: DecodedText?, stamp: DiskStamp) {
        hooks?.before?(url)
        // forOpen: a binary file is not decoded until Open Anyway (0.6.1),
        // and (0.6.5) not read past its first 8 KB: the hex view reads the
        // file itself, a page at a time.
        let probe = forOpen && encoding == nil
        let (read, readStamp) = try OpenSignpost.interval("raw read") { try snapshotStamped(of: url, maxBytes: nil, stopAtBinary: probe, progress: progress) }
        hooks?.after?(url)
        // The bytes are in: decoding can't be stopped part way, but a cancel
        // made meanwhile is honored before it starts.
        progress?.setPhase(.preparing)
        try progress?.check()
        guard let data = read else { return (heldBinary, readStamp) }
        // Probed (forOpen without an encoding): `data` passed `looksBinary` already.
        let decoded = { @Sendable in
            forOpen && !probe ? decodeForOpen(data, as: encoding, shareBytes: shareBytes) : decode(data, as: encoding, shareBytes: shareBytes)
        }
        guard hashing else { return (decoded(), readStamp) }
        var stamp = readStamp
        let (digest, text) = ContentHasher.digest(of: data, while: decoded)
        stamp.digest = digest
        return (text, stamp)
    }

    /// Too large to read (`snapshot`'s `maxBytes`).
    static func tooLarge(_ url: URL) -> CocoaError {
        CocoaError(.fileReadTooLarge, userInfo: [NSFilePathErrorKey: url.path, NSURLErrorKey: url,
                                                 NSUnderlyingErrorKey: POSIXError(.EFBIG)])
    }

    /// Whether `error` is `snapshot` refusing a file over its `maxBytes`.
    public static func isTooLarge(_ error: Error) -> Bool {
        (error as? CocoaError)?.code == .fileReadTooLarge
    }

    /// A FIFO, device or directory where a file was expected.
    static func notRegularFile(_ url: URL) -> CocoaError {
        CocoaError(.fileReadUnknown, userInfo: [NSFilePathErrorKey: url.path, NSURLErrorKey: url,
                                                NSLocalizedDescriptionKey: String(localized: "It isn’t a regular file."),
                                                NSUnderlyingErrorKey: POSIXError(.EFTYPE)])
    }

    /// The error Foundation's reading gives for `code` (its message).
    static func readError(_ url: URL, _ code: Int32) -> CocoaError {
        let kind: CocoaError.Code = code == ENOENT ? .fileReadNoSuchFile : code == EACCES || code == EPERM ? .fileReadNoPermission : .fileReadUnknown
        return CocoaError(kind, userInfo: [NSFilePathErrorKey: url.path, NSURLErrorKey: url,
                                           NSUnderlyingErrorKey: POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)])
    }

    /// What a file held as binary decodes to: no text, UTF-8, LF.
    static var heldBinary: DecodedText {
        DecodedText(text: "", encoding: .utf8, lineEnding: .lf, mixedLineEndings: false, looksBinary: true)
    }

    /// Decodes `data` (as `encoding`, or the detected one) and normalises
    /// its line endings. Nil if the bytes aren't valid in that encoding.
    /// UTF-16 with an odd number of bytes after the BOM (a truncated
    /// download) is nil too, as a lone surrogate is: Foundation decoded it
    /// without the last byte, so ⌘S dropped that byte with no notice.
    ///
    /// UTF-8 (the usual case) takes one pass over the bytes (`scanUTF8`)
    /// for validity and line endings, and at most one copy: the bytes with
    /// CR and CRLF turned into LF, or with `shareBytes` none for a large
    /// all-ASCII file with no CR (`sharedBytesMinimum`). The text then
    /// keeps `data` alive and reads it in place, so `data` must be bytes
    /// nothing else changes: memory of its own (`snapshot(of:)`), never a
    /// mapped file. And best for a caller that copies the text and lets it
    /// go (opening a file into a tab): kept, it keeps all of `data`.
    /// How a file is prepared for a new tab (0.6.1). A binary file
    /// (`looksBinary` on the first 8 KB) returns empty text so a sidebar
    /// click does not decode megabytes of a pcap (or similar) before the
    /// tab is shown; Open Anyway decodes with `decode`. A requested
    /// encoding still goes through `decode` (Reload, Revert, an encoding
    /// reopen).
    public static func decodeForOpen(_ data: Data, as encoding: TextEncoding? = nil, shareBytes: Bool = false) -> DecodedText? {
        if encoding == nil, looksBinary(data) { return heldBinary }
        return decode(data, as: encoding, shareBytes: shareBytes)
    }

    public static func decode(_ data: Data, as encoding: TextEncoding? = nil, shareBytes: Bool = false) -> DecodedText? {
        // Whatever encoding is asked for: Reload, Revert and a restored tab pass the remembered one.
        if utf32Refused(data) { return nil }
        let detected: (TextEncoding, UTF8Scan?, guessed: Bool) = encoding.map { ($0, nil, false) }
            ?? OpenSignpost.interval("encoding detection") {
                if let found = detectBOMOrUTF16(data) { return (found, nil, false) }
                let scan = data.withUnsafeBytes { scanUTF8($0) }
                return scan.valid ? (.utf8, scan, false) : (guessEightBit(data), nil, true)
            }
        var enc = detected.0
        var scanned = detected.1
        let guessed = detected.guessed
        let binary = OpenSignpost.interval("looksBinary") { looksBinary(data) }
        // UTF-16, asked for or found, with a BOM or without as the bytes
        // have it (as UTF-8 below): a version written without one is saved
        // without one, and its tab isn't the same format as one with.
        if enc.isUTF16 { enc = data.starts(with: enc.familyBOM) ? enc.base : (enc.base == .utf16LE ? .utf16LENoBOM : .utf16BENoBOM) }
        var body = data
        if !enc.bom.isEmpty, data.starts(with: enc.bom) { body = data.dropFirst(enc.bom.count) }
        if enc == .utf8 || enc == .utf8BOM {
            // Exactly one leading BOM is left out of the text, on every
            // macOS (Foundation's UTF-8 decoding drops one on macOS 26 and
            // keeps it on 15): a second BOM is text (U+FEFF). Asked for as
            // UTF-8, a file with a BOM is UTF-8 with BOM, so a save writes
            // it back; dropping a second one too, or the BOM's encoding,
            // saved a file opened and saved unedited without it.
            if enc == .utf8, body.starts(with: TextEncoding.utf8BOM.bom) {
                body = body.dropFirst(3)
                enc = .utf8BOM
                scanned = nil
            }
            let (b, s) = (body, scanned)
            return OpenSignpost.interval("decode") {
                decodeUTF8(b, scan: s, encoding: enc, looksBinary: binary, shareBytes: shareBytes)
            }
        }
        if enc.isUTF16, body.count % 2 != 0 { return nil }
        return OpenSignpost.interval("decode") { () -> DecodedText? in
            var decoded = String(data: body, encoding: enc.foundation)
            // A guessed 8-bit encoding that can't decode a byte past the sample
            // (0x81 in Windows-1252): Latin-1 decodes any bytes.
            if decoded == nil, encoding == nil, enc == .windows1252 || enc == .macRoman {
                enc = .latin1
                decoded = String(data: body, encoding: .isoLatin1)
            }
            guard let raw = decoded else { return nil }
            let (ending, mixed) = detectLineEnding(raw)
            var breaks: BreakRecorder? = mixed ? BreakRecorder(dominant: ending, ascii: false) : nil
            let text = normalizeLineEndings(raw, recording: &breaks)
            return DecodedText(text: text, encoding: enc, lineEnding: ending, mixedLineEndings: mixed,
                               looksBinary: binary, encodingGuessed: guessed,
                               lineBreaks: breaks.map { LineBreaks(dominant: ending, others: $0.others) })
        }
    }

    /// UTF-8 `body` (no BOM) as text, from one scan (`scan`, when the
    /// caller already made it over exactly these bytes). Nil if invalid.
    static func decodeUTF8(_ body: Data, scan known: UTF8Scan?, encoding: TextEncoding, looksBinary binary: Bool,
                           shareBytes: Bool) -> DecodedText? {
        let scan = known ?? body.withUnsafeBytes { scanUTF8($0) }
        guard scan.valid else { return nil }
        let (ending, mixed) = lineEnding(lf: scan.lf, crlf: scan.crlf, cr: scan.cr)
        let text: String
        // Mixed: the breaks that aren't `ending`, as lfOnly writes them.
        var breaks: BreakRecorder? = mixed ? BreakRecorder(dominant: ending, ascii: scan.ascii) : nil
        if scan.crlf + scan.cr == 0 {
            if shareBytes, scan.ascii, !binary, body.count >= sharedBytesMinimum, let shared = sharedASCII(body) {
                text = shared
            } else {
                text = body.withUnsafeBytes { String(decoding: $0.bindMemory(to: UInt8.self), as: UTF8.self) }
            }
        } else {
            // The room is sized from the scan. Bytes that changed since (a
            // mapped file rewritten in place, CRLF pairs gone) need more:
            // `lfOnly` never writes past it and says so, and the text is
            // made again from a copy of the bytes as they are now.
            var fits = true
            text = body.withUnsafeBytes { raw in
                let length = max(0, raw.count - scan.crlf)
                // Mapped (BigBuffer): it leaves memory as soon as the text goes.
                if scan.ascii, !binary, length >= sharedBytesMinimum,
                   let buffer = BigBuffer.allocate(length)?.assumingMemoryBound(to: UInt8.self) {
                    if let written = lfOnly(raw, into: buffer, capacity: length, recording: &breaks),
                       let s = NSString(bytesNoCopy: buffer, length: written, encoding: String.Encoding.ascii.rawValue,
                                        deallocator: { p, _ in BigBuffer.free(p, count: length) }) {
                        return s as String
                    }
                    BigBuffer.free(buffer, count: length)
                    breaks = mixed ? BreakRecorder(dominant: ending, ascii: scan.ascii) : nil
                }
                return String(unsafeUninitializedCapacity: length) { out in
                    guard let p = out.baseAddress,
                          let written = lfOnly(raw, into: p, capacity: length, recording: &breaks) else {
                        fits = false
                        return 0
                    }
                    return written
                }
            }
            if !fits {
                let copy = body.withUnsafeBytes { Data($0) }
                return decodeUTF8(copy, scan: nil, encoding: encoding, looksBinary: binary, shareBytes: false)
            }
        }
        return DecodedText(text: text, encoding: encoding, lineEnding: ending, mixedLineEndings: mixed, looksBinary: binary,
                           lineBreaks: breaks.map { LineBreaks(dominant: ending, others: $0.others) },
                           newlineCount: scan.lf + scan.crlf + scan.cr)
    }

    /// All-ASCII `data` as a string that reads its bytes in place (kept
    /// alive by the string; mapped file pages cost no memory of their own).
    ///
    /// The pointer comes from an immutable NSData, whose `bytes` stay put
    /// for as long as that NSData lives, and the string's deallocator holds
    /// that same NSData. (A pointer from `Data.withUnsafeBytes` is only
    /// promised inside its closure.) Whether bridging copies is up to
    /// Foundation: on the runtimes tested, a Data over a no-copy buffer,
    /// a slice included, bridges to an NSData that reads that buffer in
    /// place (BigBufferTests pins this for a BOM slice). Were it to copy,
    /// the text would still be right, held by the copy, but cost memory.
    static func sharedASCII(_ data: Data) -> String? {
        let owner = data as NSData
        guard owner.length > 0 else { return nil }
        let s = NSString(bytesNoCopy: UnsafeMutableRawPointer(mutating: owner.bytes), length: owner.length,
                         encoding: String.Encoding.ascii.rawValue, deallocator: { _, _ in withExtendedLifetime(owner) {} })
        return s.map { $0 as String }
    }

    /// Copies `raw` into `out` with CRLF and lone CR as LF (as replacing
    /// "\r\n" then "\r" did); returns the bytes written, or nil when
    /// `out` (room for `capacity` bytes) was too small: then it wrote only
    /// `capacity` bytes, never past them. Room for `raw.count` bytes less
    /// one per CRLF is enough, unless `raw` changed since its CRLFs were
    /// counted (a mapped file rewritten in place). With `recording`, each
    /// break that isn't its `dominant` kind is noted there.
    static func lfOnly(_ raw: UnsafeRawBufferPointer, into out: UnsafeMutablePointer<UInt8>, capacity: Int) -> Int? {
        var none: BreakRecorder?
        return lfOnly(raw, into: out, capacity: capacity, recording: &none)
    }

    /// The breaks `lfOnly` writes that aren't `dominant`, as
    /// LineBreaks.others: by the UTF-16 offset of their "\n" in the text it
    /// writes (counted over the bytes written, unless they are all ASCII).
    struct BreakRecorder {
        let dominant: LineEnding
        /// The text is all ASCII: a byte offset is the UTF-16 offset.
        let ascii: Bool
        var others: [Int] = []
        /// UTF-16 units in the first `counted` bytes written.
        private var units = 0, counted = 0

        init(dominant: LineEnding, ascii: Bool) {
            self.dominant = dominant
            self.ascii = ascii
        }

        /// The "\n" written at byte `o` of `out` was `le`.
        mutating func note(_ le: LineEnding, at o: Int, in out: UnsafeMutablePointer<UInt8>) {
            guard le != dominant else { return }
            if !ascii { advance(to: o, in: out) }
            others.append(LineBreaks.entry(ascii ? o : units, le))
        }

        /// Counts the UTF-16 units of the bytes written up to `o`, from
        /// where it last stopped. `lfOnly` calls it as it writes each run,
        /// so a break noted near the end of a large non-ASCII file doesn't
        /// read back over everything written before it.
        mutating func advance(to o: Int, in out: UnsafeMutablePointer<UInt8>) {
            guard o > counted else { return }
            var u = units
            for k in counted..<o {
                let c = out[k]
                if c & 0xC0 != 0x80 { u += c >= 0xF0 ? 2 : 1 }
            }
            units = u
            counted = o
        }
    }

    static func lfOnly(_ raw: UnsafeRawBufferPointer, into out: UnsafeMutablePointer<UInt8>, capacity: Int,
                       recording: inout BreakRecorder?) -> Int? {
        guard let base = raw.baseAddress else { return 0 }
        let n = raw.count
        let b = base.assumingMemoryBound(to: UInt8.self)
        var i = 0, o = 0
        while i < n {
            var run: Int
            if let cr = memchr(b + i, 13, n - i) { run = UnsafeRawPointer(cr) - UnsafeRawPointer(b + i) } else { run = n - i }
            let full = run > capacity - o
            if full { run = capacity - o }
            (out + o).update(from: b + i, count: run)
            // Not mostly LF: each LF in the run is one of the others.
            if recording != nil, recording?.dominant != .lf {
                var p = o
                while p < o + run, let lf = memchr(out + p, 10, o + run - p) {
                    p = UnsafeMutableRawPointer(lf) - UnsafeMutableRawPointer(out)
                    recording?.note(.lf, at: p, in: out)
                    p += 1
                }
            }
            o += run
            i += run
            // Counted while the run is fresh, not when the next odd break
            // comes (it may be most of the file later).
            if let rec = recording, !rec.ascii { recording?.advance(to: o, in: out) }
            if full { return nil }
            guard i < n else { break }
            guard o < capacity else { return nil }
            out[o] = 10
            let crlf = i + 1 < n && b[i + 1] == 10
            recording?.note(crlf ? .crlf : .cr, at: o, in: out)
            o += 1
            i += crlf ? 2 : 1
        }
        return o
    }

    /// The most common line ending, and whether more than one kind occurs.
    /// A file with no line breaks counts as LF.
    public static func detectLineEnding(_ text: String) -> (LineEnding, mixed: Bool) {
        var copy = text
        let scan = copy.withUTF8 { scanUTF8(UnsafeRawBufferPointer($0)) }
        return lineEnding(lf: scan.lf, crlf: scan.crlf, cr: scan.cr)
    }

    /// CRLF and CR → LF.
    public static func normalizeLineEndings(_ text: String) -> String {
        var none: BreakRecorder?
        return normalizeLineEndings(text, recording: &none)
    }

    static func normalizeLineEndings(_ text: String, recording: inout BreakRecorder?) -> String {
        var copy = text
        return copy.withUTF8 { b -> String in
            let raw = UnsafeRawBufferPointer(b)
            // No CR: nothing to convert, and nothing to note unless LF
            // isn't the kind to note against (an append to a CRLF file).
            guard let base = raw.baseAddress,
                  memchr(base, 13, raw.count) != nil || (recording != nil && recording?.dominant != .lf) else { return text }
            // Room for every byte: LF-only text is never longer.
            return String(unsafeUninitializedCapacity: raw.count) {
                lfOnly(raw, into: $0.baseAddress!, capacity: raw.count, recording: &recording) ?? raw.count
            }
        }
    }

    /// Encodes LF-normalised text for saving: line endings converted, BOM
    /// added. Nil if a character can't be represented (Latin-1).
    public static func encode(_ text: String, encoding: TextEncoding, lineEnding: LineEnding) -> Data? {
        var s = text
        if lineEnding != .lf {
            let m = NSMutableString(string: text)
            m.replaceOccurrences(of: "\n", with: lineEnding.string, options: .literal, range: NSRange(location: 0, length: m.length))
            s = m as String
        }
        guard let body = s.data(using: encoding.foundation, allowLossyConversion: false) else { return nil }
        // Foundation's .utf16LittleEndian/BigEndian write no BOM; add ours.
        return encoding.bom.isEmpty ? body : Data(encoding.bom) + body
    }

    /// `text` as a document saves it (Mac tabs, EditorDocument.encoded):
    /// its encoding, and its line ending, or each line's own when they are
    /// mixed (`lineBreaks`, DecodedText.lineBreaks of a mixed file). Nil if
    /// a character can't be represented in the encoding.
    public static func encodeDocument(_ text: String, encoding: TextEncoding, lineEnding: LineEnding,
                                      lineBreaks: LineBreaks?) -> Data? {
        if let lineBreaks { return encode(lineBreaks.output(text), encoding: encoding, lineEnding: .lf) }
        return encode(text, encoding: encoding, lineEnding: lineEnding)
    }

    /// Whether `text` can be saved in `encoding` without loss.
    public static func canEncode(_ text: String, as encoding: TextEncoding) -> Bool {
        switch encoding {
        case .latin1: return text.unicodeScalars.allSatisfy { $0.value < 256 }
        case .windows1252, .macRoman: return text.canBeConverted(to: encoding.foundation)
        default: return true
        }
    }
}

/// What bytes 0x80–0xFF decode to in the 8-bit encodings, for the guess.
enum EightBit {
    static let windows = table(.windowsCP1252)
    static let mac = table(.macOSRoman)

    static func table(_ enc: String.Encoding) -> [Unicode.Scalar?] {
        (0x80...0xFF).map { b in String(data: Data([UInt8(b)]), encoding: enc)?.unicodeScalars.first }
    }

    static let rareCapitals = Set("ŠŒŽŸ".unicodeScalars)
    static let punctuation = Set("‘’“”‚„–—…€•«»‹›¡¿°·©®™§¶\u{A0}".unicodeScalars)

    static func score(_ s: Unicode.Scalar?, lowerBefore: Bool) -> Int {
        guard let s else { return -3 }
        let p = s.properties
        if p.generalCategory == .control { return -3 }
        if p.isLowercase { return 1 }
        // Windows-1252's Š Œ Ž Ÿ are rare in real text: no evidence either way.
        if p.isUppercase { return lowerBefore ? -2 : rareCapitals.contains(s) ? 0 : 1 }
        if punctuation.contains(s) { return 1 }
        return -1
    }
}
