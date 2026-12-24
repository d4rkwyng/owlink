import Foundation

/// A file that is already open by another name: through a symbolic link, or
/// with other capitals on a volume that ignores case. Two tabs on one file
/// would each hold their own text and save over each other.
public enum SameFile {
    /// Which of `open` (each tab's file, and which file it was when last read
    /// or written) is the file at `url`.
    ///
    /// One `stat` of `url`; only a tab with that very identity is looked at
    /// further, so a tab on a drive that is away is never touched. Hard links
    /// are two files here, each with its own path: an atomic save parts them.
    public static func index(of url: URL, among open: [(url: URL?, identity: DiskStamp.FileID?)]) -> Int? {
        guard open.contains(where: { $0.identity != nil }), let id = DiskStamp.of(url)?.identity else { return nil }
        var path: String?
        for (i, tab) in open.enumerated() where tab.identity == id {
            guard let other = tab.url else { continue }
            if path == nil { path = realPath(url) }
            guard let path else { return nil }
            if realPath(other) == path { return i }
        }
        return nil
    }

    /// Links followed, and each name as the disk spells it.
    private static func realPath(_ url: URL) -> String? {
        guard let p = realpath(url.path, nil) else { return nil }
        defer { free(p) }
        return String(cString: p)
    }
}
