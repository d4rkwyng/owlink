import Foundation

/// The version of a file that Keep Mine is about to write over (Mac), kept
/// first: another app saved it, and nothing else holds it afterwards.
/// Copies are private to the app (`SafetyCopyStore`) and stay for 30 days.
extension SafetyCopyStore {
    public static let overwrittenDays = 30
    /// Older copies go once a file has more than this many.
    public static let overwrittenPerFile = 10
    /// Older copies go once all of them hold more than this. The newest of
    /// each file always stays.
    public static let overwrittenByteBudget: Int64 = 500 * 1024 * 1024

    /// ~/Library/Application Support/Cedric/Overwritten
    public static var overwrittenRoot: URL {
        PrivateDirectory.supportRoot.appendingPathComponent("Overwritten", isDirectory: true)
    }

    /// A copy being made has its bytes before its record, which is what
    /// `prune` takes for a leftover: one or the other at a time.
    private static let overwrittenLock = NSLock()

    public enum FileCopy: Equatable, Sendable {
        case kept(SafetyCopy)
        /// No regular file at the path (gone, a folder, a pipe): nothing
        /// is written over, or the save refuses and says why.
        case noFile
        /// It can't share the file's blocks and holds more than
        /// `readingBelow` bytes: call again off the main thread, without a limit.
        case bigRead
    }

    /// Copies the file at `url` as it is on disk. On the same APFS volume the
    /// copy is a clone: instant at any size. Elsewhere the bytes are read, up
    /// to `maxBytes`. Throws when no complete copy could be made.
    public func keepFile(at url: URL, id: String = UUID().uuidString, now: Date = Date(), readingBelow limit: Int64 = .max,
                         cloning: Bool = true) throws -> FileCopy {
        Self.overwrittenLock.lock()
        defer { Self.overwrittenLock.unlock() }
        let source = open(SafePaths.writeTarget(for: url).path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
        guard source >= 0 else {
            if errno == ENOENT || errno == ENOTDIR { return .noFile }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { close(source) }
        var before = stat()
        guard fstat(source, &before) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard before.st_mode & S_IFMT == S_IFREG else { return .noFile }
        try PrivateDirectory.make(directory, root: directory)
        PrivateDirectory.excludeFromBackup(directory)
        var copy = SafetyCopy(id: id, documentPath: Self.overwrittenPath(url), displayName: url.lastPathComponent, kind: .externalVersion,
                              savedAt: now, sourceDate: Date(timeIntervalSince1970: Double(before.st_mtimespec.tv_sec)
                                                             + Double(before.st_mtimespec.tv_nsec) / 1e9),
                              byteCount: Int(before.st_size))
        let bytes = dataURL(id: id)
        do {
            if cloning, fclonefileat(source, AT_FDCWD, bytes.path, 0) == 0 {
                // The clone has the file's own mode and flags; the copy is private.
                guard chflags(bytes.path, 0) == 0, chmod(bytes.path, 0o600) == 0 else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            } else {
                if Int64(before.st_size) > limit { return .bigRead }
                guard before.st_size <= maxBytes else { throw KeepError.tooLarge(bytes: Int(before.st_size)) }
                let data = try FileHandle(fileDescriptor: source, closeOnDealloc: false).readToEnd() ?? Data()
                try PrivateDirectory.writePrivateFile(data, to: bytes)
                copy.byteCount = data.count
            }
            // Written into while it was copied: not a version anyone saved.
            var after = stat(), kept = stat()
            guard fstat(source, &after) == 0, after.st_size == before.st_size, after.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec,
                  after.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec,
                  lstat(bytes.path, &kept) == 0, kept.st_size == before.st_size else { throw CocoaError(.fileReadUnknown) }
            // The record last: it never points at missing bytes.
            try PrivateDirectory.writePrivateFile(try PropertyListEncoder().encode(copy), to: recordURL(id: id))
        } catch {
            remove(copy)
            throw error
        }
        return .kept(copy)
    }

    /// The path copies of the file at `url` are listed under.
    public static func overwrittenPath(_ url: URL) -> String { url.standardizedFileURL.path }

    public func fileURL(of copy: SafetyCopy) -> URL { dataURL(id: copy.id) }

    /// Drops copies older than 30 days, then the oldest ones of a file with
    /// too many, then the oldest over the byte budget.
    public func pruneOverwritten(now: Date = Date(), perFile: Int = SafetyCopyStore.overwrittenPerFile,
                                 bytes: Int64 = SafetyCopyStore.overwrittenByteBudget) {
        Self.overwrittenLock.lock()
        defer { Self.overwrittenLock.unlock() }
        prune(now: now, days: Self.overwrittenDays)
        var count: [String: Int] = [:], total: Int64 = 0
        for copy in all() {
            let n = count[copy.documentPath, default: 0]
            count[copy.documentPath] = n + 1
            if n > 0, n >= perFile || total + Int64(copy.byteCount) > bytes { remove(copy); continue }
            total += Int64(copy.byteCount)
        }
    }
}
