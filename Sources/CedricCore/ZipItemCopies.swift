import Foundation

/// The copies of files in a zip that viewer tabs show (a picture opened
/// from the zip's list): each in a folder of its own, beside the session,
/// so a tab restored at the next launch still finds its file.
///
/// Text never stays here: it opens as an unsaved tab, so nobody can save
/// into a copy that goes away. A copy is read-only for the same reason
/// (another app opening it has to save elsewhere), and goes when its tab
/// closes; `prune` clears what a crash left.
public struct ZipItemCopies: Sendable {
    public let directory: URL

    public init(session: URL) { directory = session.appendingPathComponent("Zip Items", isDirectory: true) }

    /// A new, empty, private folder to extract one file into.
    public func newFolder() throws -> URL {
        try PrivateDirectory.make(directory)
        let folder = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try PrivateDirectory.make(folder)
        return folder
    }

    /// Only the owner can read it, and nobody writes to it.
    public func protect(_ copy: URL) { chmod(copy.path, 0o400) }

    /// The folder in `directory` that holds `url`; nil for any other file.
    private func folder(of url: URL) -> String? {
        let base = directory.standardizedFileURL.path + "/", path = url.standardizedFileURL.path
        guard path.hasPrefix(base) else { return nil }
        let id = path.dropFirst(base.count).prefix { $0 != "/" }
        return UUID(uuidString: String(id)) == nil ? nil : String(id)
    }

    public func isCopy(_ url: URL) -> Bool { folder(of: url) != nil }

    /// Removes the copy and its folder. Any other file is left alone.
    public func remove(_ url: URL) {
        guard let id = folder(of: url) else { return }
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(id))
    }

    /// Removes the copies no tab in `paths` shows.
    public func prune(keeping paths: [String]) {
        let fm = FileManager.default
        guard let all = try? fm.contentsOfDirectory(atPath: directory.path) else { return }
        let keep = Set(paths.compactMap { folder(of: URL(fileURLWithPath: $0)) })
        for id in all where UUID(uuidString: id) != nil && !keep.contains(id) {
            try? fm.removeItem(at: directory.appendingPathComponent(id))
        }
        if keep.isEmpty { rmdir(directory.path) }
    }
}
