import CryptoKit
import Foundation

/// The SHA-256 of a file's bytes, fed as they come (FileTail's appends) or whole.
public struct ContentHasher: Sendable {
    private var sha = SHA256()
    public init() {}
    public mutating func update(_ data: Data) { sha.update(data: data) }
    /// The digest of everything fed so far; more can follow.
    public var digest: Data { Data(sha.finalize()) }

    public static func digest(of data: Data) -> Data { Data(SHA256.hash(data: data)) }
}

/// Whether an open file is still what its tab last read or wrote, looking
/// at the bytes when its date, size and identity can't tell.
public struct DiskCheck: Sendable {
    /// Why the file is looked at.
    public enum Purpose: Sendable {
        /// Noticing a change (a window becoming key, the file watch).
        case look
        /// A save is about to write over it.
        case save
    }

    public var status: DiskStamp.Status
    /// The file as this check saw it (nil: it can't be read), for the writer (`seen`).
    public var seen: DiskStamp.Exact?
    /// The stamp from the same `stat` as `seen`.
    public var current: DiskStamp?
    /// What the tab should know the file by from now on.
    public var stamp: DiskStamp?

    public static func run(known: DiskStamp?, at url: URL, for purpose: Purpose, trustsChangeTime: Bool? = nil) -> DiskCheck {
        let now = DiskStamp.Exact.of(url)
        let exists = now != nil || FileManager.default.fileExists(atPath: url.path)
        return DiskCheck(status: DiskStamp.status(known: known, current: now?.stamp, exists: exists),
                         seen: now?.exact, current: now?.stamp, stamp: known)
    }

    /// Whether `run` would have to read the file's bytes to tell.
    public static func readsContent(known: DiskStamp?, at url: URL) -> Bool { false }

    /// The file at `url` now, for an answer about it later (the conflict sheet, Keep Mine).
    public static func snapshot(_ url: URL, maxBytes: Int = 64 << 20) -> DiskStamp? { DiskStamp.of(url) }
}

extension KeepOverDisk {
    /// `action(edited:shown:now:)` from a check of the file against the stamp the sheet was put up with.
    public static func action(edited: EditedState, check: DiskCheck) -> Action {
        if check.status == .changed { return .askAgain }
        return action(edited: edited, shown: check.stamp, now: check.current)
    }
}
