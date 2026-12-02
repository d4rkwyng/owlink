import Compression
import Foundation

/// A read-only zip reader, just enough for Office documents (an `.xlsx`
/// sheet as CSV, telling a `.docx` from an `.xlsx` by what is inside):
/// the central directory, then stored or deflated entries, inflated with
/// Apple's Compression (raw DEFLATE). No zip64, no encryption, no
/// third-party code.
public struct ZipArchive: Sendable {
    public struct Entry: Sendable, Equatable {
        public var name: String
        public var method: UInt16
        public var compressedSize: Int
        public var size: Int
        public var localHeaderOffset: Int
    }

    public enum ZipError: Error, Equatable {
        case notAZip, damaged, unsupported(String), missing(String)
    }

    public let entries: [Entry]
    /// What this archive will inflate (see `OfficeLimits`).
    public let limits: OfficeLimits
    private let data: Data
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
    /// reading anything (the sniffing callers get the same check). The
    /// whole file is then mapped, not read: only the parts asked for are
    /// touched. Reading just the central directory through a FileHandle
    /// would avoid mapping, but every entry read is a random access into
    /// the file, and a mapped file of at most 1 GiB costs address space,
    /// not memory.
    public init(url: URL, limits: OfficeLimits = .standard) throws {
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > limits.maxFileBytes {
            throw OfficeLimitError.tooLarge(.fileSize)
        }
        try self.init(data: Data(contentsOf: url, options: .mappedIfSafe), limits: limits)
    }

    public init(data: Data, limits: OfficeLimits = .standard) throws {
        self.data = data
        self.limits = limits
        self.budget = Budget(limits.maxInflatedBytes)
        let n = data.count
        guard n >= 22 else { throw ZipError.notAZip }
        func u16(_ o: Int) -> Int { Int(data[data.startIndex + o]) | Int(data[data.startIndex + o + 1]) << 8 }
        func u32(_ o: Int) -> Int { u16(o) | u16(o + 2) << 16 }
        // The end-of-central-directory record: in the last 64 KB + 22 bytes.
        var eocd = -1
        var i = n - 22
        let stop = max(0, n - 22 - 65_535)
        while i >= stop {
            if data[data.startIndex + i] == 0x50, u32(i) == 0x0605_4B50 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { throw ZipError.notAZip }
        let count = u16(eocd + 10)
        var p = u32(eocd + 16)
        var list: [Entry] = []
        list.reserveCapacity(count)
        for _ in 0..<count {
            guard p + 46 <= n, u32(p) == 0x0201_4B50 else { throw ZipError.damaged }
            let method = UInt16(u16(p + 10))
            let csize = u32(p + 20), size = u32(p + 24)
            let nameLen = u16(p + 28), extraLen = u16(p + 30), commentLen = u16(p + 32)
            let offset = u32(p + 42)
            guard p + 46 + nameLen <= n else { throw ZipError.damaged }
            let nameData = data.subdata(in: (data.startIndex + p + 46)..<(data.startIndex + p + 46 + nameLen))
            let name = String(data: nameData, encoding: .utf8) ?? String(decoding: nameData, as: UTF8.self)
            list.append(Entry(name: name, method: method, compressedSize: csize, size: size, localHeaderOffset: offset))
            p += 46 + nameLen + extraLen + commentLen
        }
        entries = list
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
            total += max(e.size, e.compressedSize)
            guard total <= limits.maxDeclaredTotalBytes else { throw OfficeLimitError.tooLarge(.declaredTotalSize) }
        }
    }

    /// An entry's bytes, inflated.
    public func contents(of name: String) throws -> Data {
        guard let e = entry(name) else { throw ZipError.missing(name) }
        return try contents(of: e)
    }

    public func contents(of e: Entry) throws -> Data {
        let n = data.count
        func u16(_ o: Int) -> Int { Int(data[data.startIndex + o]) | Int(data[data.startIndex + o + 1]) << 8 }
        let h = e.localHeaderOffset
        guard h + 30 <= n, u16(h) | u16(h + 2) << 16 == 0x0403_4B50 else { throw ZipError.damaged }
        let start = h + 30 + u16(h + 26) + u16(h + 28)
        guard start + e.compressedSize <= n else { throw ZipError.damaged }
        guard e.size <= limits.maxPartBytes, e.compressedSize <= limits.maxPartBytes else { throw OfficeLimitError.tooLarge(.partSize) }
        guard e.size <= budget.remaining else { throw OfficeLimitError.tooLarge(.inflatedSize) }
        let raw = data[(data.startIndex + start)..<(data.startIndex + start + e.compressedSize)] // a slice, not a copy
        switch e.method {
        case 0:
            // A stored entry is its own size: a lie is a damaged file.
            guard raw.count == e.size else { throw ZipError.damaged }
            guard raw.count <= budget.remaining else { throw OfficeLimitError.tooLarge(.inflatedSize) }
            budget.spend(raw.count)
            return Data(raw)
        case 8:
            if e.size == 0 { return Data() }
            guard !raw.isEmpty else { throw ZipError.damaged }
            let out = try Self.inflate(raw, size: e.size)
            budget.spend(out.count)
            return out
        default: throw ZipError.unsupported("compression method \(e.method)")
        }
    }

    /// Raw DEFLATE, inflated in 64 KiB steps. Stops as soon as the output
    /// passes the entry's declared size (so a part that lies about its
    /// size can't grow past what was checked against the limits), and the
    /// output must be exactly that size.
    private static func inflate(_ raw: Data.SubSequence, size: Int) throws -> Data {
        let chunk = 64 * 1024
        let dst = UnsafeMutablePointer<UInt8>.allocate(capacity: chunk)
        let placeholder = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
        defer { dst.deallocate(); placeholder.deallocate() }
        var stream = compression_stream(dst_ptr: placeholder, dst_size: 0, src_ptr: UnsafePointer(placeholder), src_size: 0, state: nil)
        guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else { throw ZipError.damaged }
        defer { compression_stream_destroy(&stream) }
        var out = Data()
        out.reserveCapacity(size)
        try raw.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
            guard let base = src.bindMemory(to: UInt8.self).baseAddress else { throw ZipError.damaged }
            stream.src_ptr = base
            stream.src_size = raw.count
            while true {
                stream.dst_ptr = dst
                stream.dst_size = chunk
                let status = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                let produced = chunk - stream.dst_size
                if produced > 0 {
                    out.append(dst, count: produced)
                    guard out.count <= size else { throw OfficeLimitError.tooLarge(.inflatedSize) }
                }
                if status == COMPRESSION_STATUS_END { return }
                guard status == COMPRESSION_STATUS_OK, produced > 0 || stream.src_size > 0 else { throw ZipError.damaged }
            }
        }
        guard out.count == size else { throw ZipError.damaged }
        return out
    }
}
