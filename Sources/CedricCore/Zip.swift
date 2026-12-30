import Compression
import Foundation
import zlib

/// A read-only zip reader for untrusted files: Office documents (an `.xlsx`
/// sheet as CSV, telling a `.docx` from an `.xlsx` by what is inside) and
/// zips in general. It reads the central directory, then stored or deflated
/// entries, inflated with Apple's Compression (raw DEFLATE). Zip64 is read;
/// encrypted entries are listed but not read. No third-party code.
///
/// `contents(of:)` returns one entry whole, under `OfficeLimits`.
/// `stream(_:isCancelled:to:)` hands an entry over in pieces, for one too
/// big to hold in memory, and checks its CRC.
public struct ZipArchive: Sendable {
    public struct Entry: Sendable, Equatable {
        /// As the zip has it: untrusted, never a path to write to as is.
        public var name: String
        public var method: UInt16
        public var compressedSize: Int
        public var size: Int
        public var localHeaderOffset: Int
        public var crc32: UInt32
        /// The general purpose flags (bit 0: encrypted, bit 11: UTF-8 name).
        public var flags: UInt16
        /// The Unix mode the zip recorded; 0 when it has none.
        public var unixMode: UInt16
        /// Seconds since 1970 (the extended timestamp field), when there is one.
        var unixTime: Int32?
        /// The MS-DOS date (high 16 bits) and time (low): local, to 2 seconds.
        var dosTime: UInt32

        public var isEncrypted: Bool { flags & 1 != 0 }
        public var isSymbolicLink: Bool { unixMode & 0o170000 == 0o120000 }
        public var isDirectory: Bool { name.hasSuffix("/") || unixMode & 0o170000 == 0o040000 }

        /// When the file was last changed, or nil when the zip has no valid date.
        public var modified: Date? {
            if let unixTime { return Date(timeIntervalSince1970: TimeInterval(unixTime)) }
            let d = Int(dosTime >> 16), t = Int(dosTime & 0xFFFF)
            let month = d >> 5 & 0xF, day = d & 0x1F
            let hour = t >> 11, minute = t >> 5 & 0x3F, second = (t & 0x1F) * 2
            guard (1...12).contains(month), (1...31).contains(day), hour < 24, minute < 60, second < 60 else { return nil }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .current
            return calendar.date(from: DateComponents(year: 1980 + d >> 9, month: month, day: day, hour: hour, minute: minute, second: second))
        }
    }

    public enum ZipError: Error, Equatable {
        case notAZip, damaged, encrypted, unsupported(String), missing(String)
    }

    /// The directory is held in memory: one bigger than this (hundreds of
    /// thousands of entries) is refused before it is read.
    static let maxDirectoryBytes = 32 << 20

    public let entries: [Entry]
    /// What this archive will inflate (see `OfficeLimits`).
    public let limits: OfficeLimits
    private let source: ZipSource
    private let budget: Budget

    /// What is left of `limits.maxInflatedBytes`, spent by every inflate.
    private final class Budget: @unchecked Sendable {
        private let lock = NSLock()
        private var left: Int
        init(_ n: Int) { left = n }
        var remaining: Int { lock.lock(); defer { lock.unlock() }; return left }
        func spend(_ n: Int) { lock.lock(); left -= n; lock.unlock() }
        func reset(_ n: Int) { lock.lock(); left = n; lock.unlock() }
    }

    /// Refuses a file over `limits.maxFileBytes` from its size alone, before
    /// reading anything (the sniffing callers get the same check). Only the
    /// directory is read here, and an entry's bytes when it is asked for.
    /// The file stays open while the archive is in use and is never mapped,
    /// so one that is cut short in the meantime reads as damaged.
    public init(url: URL, limits: OfficeLimits = .standard) throws {
        let source = try ZipSource(url: url)
        guard source.count <= limits.maxFileBytes else { throw OfficeLimitError.tooLarge(.fileSize) }
        try self.init(source: source, limits: limits)
    }

    public init(data: Data, limits: OfficeLimits = .standard) throws {
        try self.init(source: ZipSource(data: data), limits: limits)
    }

    private init(source: ZipSource, limits: OfficeLimits) throws {
        self.source = source
        self.limits = limits
        self.budget = Budget(limits.maxInflatedBytes)
        entries = try Self.directory(source)
    }

    // MARK: Directory

    private static func directory(_ source: ZipSource) throws -> [Entry] {
        let n = source.count
        guard n >= 22 else { throw ZipError.notAZip }
        // The end-of-central-directory record: in the last 64 KB + 22 bytes.
        let tailStart = max(0, n - 22 - 65_535)
        let tail = try source.read(at: tailStart, count: n - tailStart)
        // The one whose comment ends with the file: a comment can hold another
        // archive's record. With none, bytes were added after the zip: the last one (hunt30-22).
        var i = tail.count - 22, last = -1
        while i >= 0 {
            if tail[i] == 0x50, tail.u32(i) == 0x0605_4B50 {
                if i + 22 + tail.u16(i + 20) == tail.count { break }
                last = max(last, i)
            }
            i -= 1
        }
        if i < 0 { i = last }
        guard i >= 0 else { throw ZipError.notAZip }
        let end = tailStart + i
        var count = tail.u16(i + 10), size = tail.u32(i + 12), offset = tail.u32(i + 16)
        var directoryEnd = end
        if count == 0xFFFF || size == 0xFFFF_FFFF || offset == 0xFFFF_FFFF, end >= 20 {
            // Zip64: a locator just before the record says where the big one is.
            let locator = try source.read(at: end - 20, count: 20)
            if locator.u32(0) == 0x0706_4B50 {
                let at = try locator.u64(8)
                guard at <= n - 56 else { throw ZipError.damaged }
                let record = try source.read(at: at, count: 56)
                guard record.u32(0) == 0x0606_4B50 else { throw ZipError.damaged }
                count = try record.u64(32)
                size = try record.u64(40)
                offset = try record.u64(48)
                directoryEnd = at
            }
        }
        if count == 0 { return [] }
        guard offset < directoryEnd else { throw ZipError.damaged }
        // Some writers get the size wrong; the directory can't go past its end record.
        if size == 0 || size > directoryEnd - offset { size = directoryEnd - offset }
        guard size <= maxDirectoryBytes else { throw OfficeLimitError.tooLarge(.entries) }
        let d = try source.read(at: offset, count: size)
        var list: [Entry] = []
        list.reserveCapacity(min(count, d.count / 46))
        var p = 0
        for _ in 0..<count {
            guard p + 46 <= d.count, d.u32(p) == 0x0201_4B50 else { throw ZipError.damaged }
            let nameEnd = p + 46 + d.u16(p + 28)
            let extraEnd = nameEnd + d.u16(p + 30)
            guard extraEnd <= d.count else { throw ZipError.damaged }
            let host = d[p + 5]
            var e = Entry(name: name(d[(p + 46)..<nameEnd]), method: UInt16(d.u16(p + 10)),
                          compressedSize: d.u32(p + 20), size: d.u32(p + 24), localHeaderOffset: d.u32(p + 42),
                          crc32: UInt32(d.u32(p + 16)), flags: UInt16(d.u16(p + 8)),
                          unixMode: host == 3 || host == 19 ? UInt16(d.u16(p + 40)) : 0,
                          unixTime: nil, dosTime: UInt32(d.u32(p + 12)))
            try extra(d, nameEnd, extraEnd, &e)
            list.append(e)
            p = extraEnd + d.u16(p + 32)
        }
        return list
    }

    /// UTF-8, or what the zip format says otherwise: code page 437.
    private static func name(_ bytes: ArraySlice<UInt8>) -> String {
        if let s = String(bytes: bytes, encoding: .utf8) { return s }
        let dos = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.dosLatinUS.rawValue)))
        return String(bytes: bytes, encoding: dos) ?? String(decoding: bytes, as: UTF8.self)
    }

    /// The extra fields used here: zip64 sizes and the extended timestamp.
    private static func extra(_ d: [UInt8], _ start: Int, _ end: Int, _ e: inout Entry) throws {
        var p = start
        while p + 4 <= end {
            let id = d.u16(p), next = p + 4 + d.u16(p + 2)
            guard next <= end else { return }
            var q = p + 4
            if id == 0x0001 {
                // Only the fields that didn't fit in 32 bits, in this order.
                func big(_ v: inout Int) throws {
                    guard v == 0xFFFF_FFFF else { return }
                    guard q + 8 <= next else { throw ZipError.damaged }
                    v = try d.u64(q)
                    q += 8
                }
                try big(&e.size)
                try big(&e.compressedSize)
                try big(&e.localHeaderOffset)
            } else if id == 0x5455, q + 5 <= next, d[q] & 1 != 0 {
                e.unixTime = Int32(bitPattern: UInt32(d.u32(q + 1)))
            }
            p = next
        }
    }

    public func entry(_ name: String) -> Entry? { entries.first { $0.name == name } }

    /// The screen a reader runs before it inflates anything: the number of
    /// entries and the total of their declared sizes (a zip bomb says so
    /// in its directory; one that lies is stopped while inflating).
    /// It also starts a new read: the inflate budget is whole again, so a
    /// reader can be called twice on one archive.
    public func checkLimits() throws {
        budget.reset(limits.maxInflatedBytes)
        guard entries.count <= limits.maxEntries else { throw OfficeLimitError.tooLarge(.entries) }
        var total = 0
        for e in entries {
            let (sum, overflow) = total.addingReportingOverflow(max(e.size, e.compressedSize))
            guard !overflow, sum <= limits.maxDeclaredTotalBytes else { throw OfficeLimitError.tooLarge(.declaredTotalSize) }
            total = sum
        }
    }

    // MARK: Entries

    /// An entry's bytes, inflated.
    public func contents(of name: String) throws -> Data {
        guard let e = entry(name) else { throw ZipError.missing(name) }
        return try contents(of: e)
    }

    /// An entry's bytes, inflated, under `limits`. The CRC is not checked
    /// (an Office part with a wrong one has always opened).
    public func contents(of e: Entry) throws -> Data {
        let start = try dataOffset(of: e)
        guard e.size <= limits.maxPartBytes, e.compressedSize <= limits.maxPartBytes else { throw OfficeLimitError.tooLarge(.partSize) }
        guard e.size <= budget.remaining else { throw OfficeLimitError.tooLarge(.inflatedSize) }
        var out = Data()
        out.reserveCapacity(e.size)
        try inflate(e, from: start, isCancelled: { false }) { out.append(contentsOf: $0) }
        budget.spend(out.count)
        return out
    }

    /// Hands over an entry's bytes in order, in pieces of at most 256 KiB,
    /// and throws `.damaged` at the end if they don't match its CRC. It
    /// never hands over more than the size the entry declares, but
    /// `limits` is not applied: the caller decides from `size` whether it
    /// has room. The caller must drop what it got if this throws.
    /// `isCancelled` is asked before each piece; true throws CancellationError.
    public func stream(_ e: Entry, isCancelled: () -> Bool = { false }, to sink: (UnsafeRawBufferPointer) throws -> Void) throws {
        var crc = zlib.crc32(0, nil, 0)
        try inflate(e, from: dataOffset(of: e), isCancelled: isCancelled) { piece in
            crc = zlib.crc32(crc, piece.bindMemory(to: UInt8.self).baseAddress, uInt(piece.count))
            try sink(piece)
        }
        guard UInt32(truncatingIfNeeded: crc) == e.crc32 else { throw ZipError.damaged }
    }

    /// Where an entry's data starts, once its header and extent check out.
    private func dataOffset(of e: Entry) throws -> Int {
        let n = source.count
        guard e.localHeaderOffset <= n - 30 else { throw ZipError.damaged }
        let h = try source.read(at: e.localHeaderOffset, count: 30)
        guard h.u32(0) == 0x0403_4B50 else { throw ZipError.damaged }
        let start = e.localHeaderOffset + 30 + h.u16(26) + h.u16(28)
        guard start <= n, e.compressedSize <= n - start else { throw ZipError.damaged }
        if e.isEncrypted { throw ZipError.encrypted }
        return start
    }

    private static let chunk = 256 * 1024

    /// Stored bytes, or raw DEFLATE, a chunk at a time. Stops as soon as
    /// the output passes the entry's declared size (so a part that lies
    /// about its size can't grow past what was checked against the
    /// limits), and the output must be exactly that size.
    private func inflate(_ e: Entry, from start: Int, isCancelled: () -> Bool, to sink: (UnsafeRawBufferPointer) throws -> Void) throws {
        var position = start
        var left = e.compressedSize
        func next() throws -> [UInt8] {
            let piece = try source.read(at: position, count: min(left, Self.chunk))
            position += piece.count
            left -= piece.count
            return piece
        }
        switch e.method {
        case 0:
            // A stored entry is its own size: a lie is a damaged file.
            guard e.compressedSize == e.size else { throw ZipError.damaged }
            while left > 0 {
                if isCancelled() { throw CancellationError() }
                try next().withUnsafeBytes(sink)
            }
        case 8:
            if e.size == 0 { return }
            guard left > 0 else { throw ZipError.damaged }
            let src = UnsafeMutablePointer<UInt8>.allocate(capacity: Self.chunk)
            let dst = UnsafeMutablePointer<UInt8>.allocate(capacity: Self.chunk)
            defer { src.deallocate(); dst.deallocate() }
            var stream = compression_stream(dst_ptr: dst, dst_size: 0, src_ptr: UnsafePointer(src), src_size: 0, state: nil)
            guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else { throw ZipError.damaged }
            defer { compression_stream_destroy(&stream) }
            stream.src_size = 0
            var total = 0
            while true {
                if isCancelled() { throw CancellationError() }
                if stream.src_size == 0, left > 0 {
                    let piece = try next()
                    piece.withUnsafeBufferPointer { src.update(from: $0.baseAddress!, count: $0.count) }
                    stream.src_ptr = UnsafePointer(src)
                    stream.src_size = piece.count
                }
                stream.dst_ptr = dst
                stream.dst_size = Self.chunk
                let before = stream.src_size
                let status = compression_stream_process(&stream, left == 0 ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0)
                let produced = Self.chunk - stream.dst_size
                if produced > 0 {
                    total += produced
                    guard total <= e.size else { throw OfficeLimitError.tooLarge(.inflatedSize) }
                    try sink(UnsafeRawBufferPointer(start: dst, count: produced))
                }
                if status == COMPRESSION_STATUS_END { break }
                guard status == COMPRESSION_STATUS_OK, produced > 0 || stream.src_size < before else { throw ZipError.damaged }
            }
            guard total == e.size else { throw ZipError.damaged }
        default: throw ZipError.unsupported("compression method \(e.method)")
        }
    }
}

/// The bytes of a zip, read a range at a time: from memory, or from a file
/// kept open and read with `pread` (safe from several threads at once).
private final class ZipSource: Sendable {
    let count: Int
    private let data: Data
    private let fd: Int32

    init(data: Data) {
        self.data = data
        count = data.count
        fd = -1
    }

    init(url: URL) throws {
        // O_NONBLOCK: opening a named pipe must not wait for a writer.
        let f = open(url.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
        guard f >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var st = stat()
        guard fstat(f, &st) == 0, st.st_mode & S_IFMT == S_IFREG else {
            close(f)
            throw ZipArchive.ZipError.notAZip
        }
        data = Data()
        count = Int(st.st_size)
        fd = f
    }

    deinit { if fd >= 0 { close(fd) } }

    /// Exactly `n` bytes. A file that got shorter since it was opened is damaged.
    func read(at offset: Int, count n: Int) throws -> [UInt8] {
        guard offset >= 0, n >= 0, offset <= count, n <= count - offset else { throw ZipArchive.ZipError.damaged }
        if fd < 0 { return [UInt8](data[(data.startIndex + offset)..<(data.startIndex + offset + n)]) }
        return try [UInt8](unsafeUninitializedCapacity: n) { buffer, filled in
            while filled < n {
                let got = pread(fd, buffer.baseAddress! + filled, n - filled, off_t(offset + filled))
                if got < 0, errno == EINTR { continue }
                if got < 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                if got == 0 { throw ZipArchive.ZipError.damaged }
                filled += got
            }
        }
    }
}

/// Little-endian fields; the caller has checked they are inside.
private extension [UInt8] {
    func u16(_ o: Int) -> Int { Int(self[o]) | Int(self[o + 1]) << 8 }
    func u32(_ o: Int) -> Int { u16(o) | u16(o + 2) << 16 }
    /// Throws for a value no file on this machine can have.
    func u64(_ o: Int) throws -> Int {
        guard self[o + 7] < 0x40 else { throw ZipArchive.ZipError.damaged }
        return u32(o) | u32(o + 4) << 32
    }
}
