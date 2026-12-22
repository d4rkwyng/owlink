import Darwin
import Foundation

// Cross-platform: the sidebar copy undo (FolderMove, iOS too) uses it as well as
// Move to Applications (macOS only, AppRelocation.swift).

/// Which file a path named when it was looked at: device, inode and birth
/// time from lstat(2) (not following a symlink). A different item put at
/// the same path (Finder replacing an app, a new download taking a name)
/// has a different identity, so the mover can tell "the app the user was
/// asked about" from "whatever is at that path now".
public struct FileIdentity: Hashable, Sendable {
    public var device: UInt64
    public var inode: UInt64
    public var birthSeconds: Int64
    public var birthNanoseconds: Int64

    public init(device: UInt64, inode: UInt64, birthSeconds: Int64 = 0, birthNanoseconds: Int64 = 0) {
        self.device = device
        self.inode = inode
        self.birthSeconds = birthSeconds
        self.birthNanoseconds = birthNanoseconds
    }

    /// nil when nothing is at `url`.
    public static func of(_ url: URL) -> FileIdentity? {
        var st = stat()
        let rc: Int32 = url.withUnsafeFileSystemRepresentation { p in
            guard let p else { return -1 }
            return lstat(p, &st)
        }
        guard rc == 0 else { return nil }
        return FileIdentity(device: UInt64(bitPattern: Int64(st.st_dev)), inode: UInt64(st.st_ino),
                            birthSeconds: Int64(st.st_birthtimespec.tv_sec),
                            birthNanoseconds: Int64(st.st_birthtimespec.tv_nsec))
    }
}
