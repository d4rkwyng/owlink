import CryptoKit
import Foundation

/// The bytes a followed tab shows, hashed as they were read (FileTail).
/// Adding an append costs only the append, whatever the file's length.
///
/// What a check reads again, so a log of several GB isn't read on every line
/// written to it: after an append, the first `headCap` and last `tailCap`
/// bytes shown (all of them in a file up to `headCap`); when the date moved
/// with nothing appended, all of them up to `fullCap`. That is for the text
/// on screen. A save never relies on it: the stamp has the digest of all of
/// them, and DiskCheck compares the whole file with that (astra-471).
public struct ShownBytes: Sendable {
    static let headCap: UInt64 = 8 << 20
    static let tailCap = 64 << 10
    static let fullCap: UInt64 = 64 << 20

    private(set) var count: UInt64 = 0
    private var all = ContentHasher()
    /// The first `headCap` bytes' hash, once there are that many.
    private var head: Data?
    /// The last bytes, up to `tailCap`.
    private var tail = Data()

    init(_ bytes: Data) { add(bytes) }

    /// The first `length` bytes of the file `fh` has open; nil if it has fewer.
    init?(firstBytes length: UInt64, of fh: FileHandle) {
        guard Self.read(fh, 0..<length, { add(Data($0)) }) else { return nil }
    }

    mutating func add(_ bytes: Data) {
        var rest = bytes
        if count < Self.headCap {
            let first = rest.prefix(Int(min(Self.headCap - count, UInt64(rest.count))))
            all.update(first)
            count += UInt64(first.count)
            if count == Self.headCap { head = all.digest }
            rest = rest.dropFirst(first.count)
        }
        all.update(rest)
        count += UInt64(rest.count)
        // Copied: a slice would keep the whole read alive.
        tail = bytes.count >= Self.tailCap ? Data(bytes.suffix(Self.tailCap)) : Data((tail + bytes).suffix(Self.tailCap))
    }

    /// Whether the file still starts with these bytes, as far as one check
    /// reads: `all` of them, or the first `headCap` and the last `tailCap`.
    func stillFirst(in fh: FileHandle, all everything: Bool) -> Bool {
        guard let head, !everything else { return Self.hash(fh, 0..<count) == all.digest }
        var last = Data()
        return Self.hash(fh, 0..<Self.headCap) == head
            && Self.read(fh, (count - UInt64(tail.count))..<count, { last.append(contentsOf: $0) }) && last == tail
    }

    /// The digest of all of them, for the stamp (DiskStamp.digest).
    public var digest: Data { all.digest }

    private static func hash(_ fh: FileHandle, _ range: Range<UInt64>) -> Data? {
        var h = SHA256()
        return read(fh, range) { h.update(bufferPointer: $0) } ? Data(h.finalize()) : nil
    }

    /// Reads exactly `range`, 1 MiB at a time; false if it can't be.
    /// `pread`: the handle's own position stays.
    private static func read(_ fh: FileHandle, _ range: Range<UInt64>, _ body: (UnsafeRawBufferPointer) -> Void) -> Bool {
        guard !range.isEmpty else { return true }
        let chunk = Int(min(range.upperBound - range.lowerBound, 1 << 20))
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: chunk, alignment: 16)
        defer { buffer.deallocate() }
        var at = range.lowerBound
        while at < range.upperBound {
            let n = pread(fh.fileDescriptor, buffer.baseAddress, Int(min(range.upperBound - at, UInt64(chunk))), off_t(at))
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { return false }
            body(UnsafeRawBufferPointer(rebasing: buffer[0..<n]))
            at += UInt64(n)
        }
        return true
    }
}
