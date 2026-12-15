import CryptoKit
import Foundation

/// The bytes a followed tab shows, hashed as they were read (FileTail).
/// Adding an append costs only the append, whatever the file's length.
///
/// What a check reads again, so a log of several GB isn't read on every line
/// written to it: after an append, the first `headCap` and last `tailCap`
/// bytes shown (all of them in a file up to `headCap`); when the date moved
/// with nothing appended, all of them up to `fullCap`. What that leaves
/// unread is settled when it matters, by `followCheck` (astra-471).
struct ShownBytes {
    static let headCap: UInt64 = 8 << 20
    static let tailCap = 64 << 10
    static let fullCap: UInt64 = 64 << 20

    private(set) var count: UInt64 = 0
    private var all = SHA256()
    /// The first `headCap` bytes' hash, once there are that many.
    private var head: SHA256.Digest?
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
            all.update(data: first)
            count += UInt64(first.count)
            if count == Self.headCap { head = all.finalize() }
            rest = rest.dropFirst(first.count)
        }
        all.update(data: rest)
        count += UInt64(rest.count)
        // Copied: a slice would keep the whole read alive.
        tail = bytes.count >= Self.tailCap ? Data(bytes.suffix(Self.tailCap)) : Data((tail + bytes).suffix(Self.tailCap))
    }

    /// Whether the file still starts with these bytes, as far as one check
    /// reads: `all` of them, or the first `headCap` and the last `tailCap`.
    func stillFirst(in fh: FileHandle, all everything: Bool) -> Bool {
        guard let head, !everything else { return Self.hash(fh, 0..<count) == all.finalize() }
        var last = Data()
        return Self.hash(fh, 0..<Self.headCap) == head
            && Self.read(fh, (count - UInt64(tail.count))..<count, { last.append(contentsOf: $0) }) && last == tail
    }

    /// What is left to ask before a stamp stands for these bytes: nil when
    /// every check reads them all.
    var followCheck: FollowCheck? { head == nil || count == Self.headCap ? nil : FollowCheck(bytes: count, digest: all.finalize()) }

    static func hash(_ fh: FileHandle, _ range: Range<UInt64>) -> SHA256.Digest? {
        var h = SHA256()
        return read(fh, range) { h.update(bufferPointer: $0) } ? h.finalize() : nil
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

/// What has to be asked before the stamp of a long followed file counts as
/// the stamp of the text shown (astra-471). Follow compares only the start
/// and end of a long file after an append, so an edit in the middle just
/// before that append would get a stamp that says "this is the file": the
/// next ⌘S wrote the old text over the edit. The tab keeps this beside its
/// stamp, and the whole file is read once: off the main thread when Follow
/// stops, or by ⌘S if it comes first.
public struct FollowCheck: Equatable, Sendable {
    /// How many bytes are shown: the file's whole length.
    public let bytes: UInt64
    let digest: SHA256.Digest

    /// Whether the file at `url` is still the one stamped `known` and holds
    /// exactly the bytes shown. Reads all of it. False when it can't be
    /// read, or is written to meanwhile: the caller asks or reloads.
    public func stillOnDisk(at url: URL, known: DiskStamp) -> Bool {
        guard let (fh, before) = try? FileTail.openRegular(SafePaths.writeTarget(for: url)) else { return false }
        defer { try? fh.close() }
        guard !DiskStamp.changed(known: known, current: DiskStamp(before)), UInt64(before.st_size) == bytes,
              ShownBytes.hash(fh, 0..<bytes) == digest else { return false }
        var after = stat()
        return fstat(fh.fileDescriptor, &after) == 0 && DiskStamp.Exact(before).matches(after)
    }

    /// ⌘S's question for a tab with unsaved edits: `DiskStamp.changed`, then
    /// what Follow left to check. `current` is taken first, so a write after
    /// this read is still seen by the writer's own check of it.
    public static func changed(known: DiskStamp?, check: FollowCheck?, current: DiskStamp?, at url: URL) -> Bool {
        if DiskStamp.changed(known: known, current: current) { return true }
        guard let check, let known, current != nil else { return false }
        return !check.stillOnDisk(at: url, known: known)
    }
}
