import Foundation

/// One file or folder in a zip's contents, as the zip view lists it. Built
/// once by `ZipContents`, never changed after.
public final class ZipNode: @unchecked Sendable {
    /// Why an entry can be listed but not extracted.
    public enum Problem: Sendable, Equatable {
        /// Its path is absolute, climbs out with `..`, or is not a usable name.
        case unsafePath
        /// A symbolic link, or another special file: it could point anywhere.
        case link
        case encrypted
        case unsupported
    }

    /// One path component, or the whole raw name when that is unsafe.
    public let name: String
    /// Nil for a folder the zip only implies (`a/b.txt` with no `a/`).
    public fileprivate(set) var entry: ZipArchive.Entry?
    public let isDirectory: Bool
    public let problem: Problem?
    public fileprivate(set) var children: [ZipNode] = []
    /// The size inflated; for a folder, of all it holds.
    public fileprivate(set) var size: Int
    /// Files in it, at any depth; 1 for a file.
    public fileprivate(set) var fileCount: Int
    fileprivate var folders: [String: ZipNode] = [:]

    fileprivate init(name: String, entry: ZipArchive.Entry?, isDirectory: Bool, problem: Problem? = nil) {
        self.name = name
        self.entry = entry
        self.isDirectory = isDirectory
        self.problem = problem
        size = isDirectory ? 0 : entry?.size ?? 0
        fileCount = isDirectory ? 0 : 1
    }
}

/// What is in a zip, as a tree. A name is split into plain components here,
/// once: everything after works with single names, so no path from the zip
/// is ever used as a path on disk.
public struct ZipContents: Sendable {
    /// More entries (or implied folders) than this are not listed.
    public static let maxNodes = 200_000
    static let maxDepth = 100

    public let archive: ZipArchive
    public let roots: [ZipNode]
    public let fileCount: Int
    public let size: Int

    /// Limits for listing any zip: a zip of any size opens, since only its
    /// directory is read; the extractor checks what is written.
    public static var limits: OfficeLimits {
        var l = OfficeLimits()
        l.maxFileBytes = .max
        l.maxEntries = maxNodes
        return l
    }

    public init(url: URL) throws { try self.init(ZipArchive(url: url, limits: Self.limits)) }

    public init(_ archive: ZipArchive, maxNodes: Int = ZipContents.maxNodes) throws {
        self.archive = archive
        guard archive.entries.count <= maxNodes else { throw OfficeLimitError.tooLarge(.entries) }
        let root = ZipNode(name: "", entry: nil, isDirectory: true)
        var nodes = 0
        func add(_ n: ZipNode, to parent: ZipNode) throws {
            nodes += 1
            guard nodes <= maxNodes else { throw OfficeLimitError.tooLarge(.entries) }
            parent.children.append(n)
            if n.isDirectory { parent.folders[n.name] = n }
        }
        for e in archive.entries {
            guard let path = Self.components(e.name) else {
                try add(ZipNode(name: e.name, entry: e, isDirectory: false, problem: .unsafePath), to: root)
                continue
            }
            // The Finder's own metadata, which it hides too.
            if path.first == "__MACOSX" || path.last == ".DS_Store" { continue }
            var parent = root
            for name in path.dropLast() {
                if let folder = parent.folders[name] { parent = folder; continue }
                let folder = ZipNode(name: name, entry: nil, isDirectory: true)
                try add(folder, to: parent)
                parent = folder
            }
            let name = path[path.count - 1]
            if e.isDirectory {
                if let folder = parent.folders[name] { folder.entry = folder.entry ?? e } else {
                    try add(ZipNode(name: name, entry: e, isDirectory: true), to: parent)
                }
            } else {
                try add(ZipNode(name: name, entry: e, isDirectory: false, problem: Self.problem(e)), to: parent)
            }
        }
        Self.finish(root)
        roots = root.children
        fileCount = root.fileCount
        size = root.size
    }

    private static func problem(_ e: ZipArchive.Entry) -> ZipNode.Problem? {
        let type = e.unixMode & 0o170000
        if type != 0, type != 0o100000 { return .link }
        if e.isEncrypted { return .encrypted }
        return e.method == 0 || e.method == 8 ? nil : .unsupported
    }

    /// An entry's name as plain names to nest, or nil when it must not be
    /// followed: absolute, with a `..`, a NUL, nothing in it, or absurdly
    /// deep. A backslash separates too (some Windows zips use it).
    static func components(_ name: String) -> [String]? {
        guard !name.utf8.contains(0) else { return nil }
        let bytes = name.utf8.map { $0 == UInt8(ascii: "\\") ? UInt8(ascii: "/") : $0 }
        guard let first = bytes.first, first != UInt8(ascii: "/") else { return nil }
        var out: [String] = []
        for part in bytes.split(separator: UInt8(ascii: "/")) {
            let s = String(decoding: part, as: UTF8.self)
            if s == "." { continue }
            guard s != "..", out.count < maxDepth else { return nil }
            out.append(s)
        }
        return out.isEmpty ? nil : out
    }

    /// Totals and order (as the Finder sorts names), from the leaves up.
    private static func finish(_ node: ZipNode) {
        node.folders = [:]
        for c in node.children where c.isDirectory { finish(c) }
        for c in node.children {
            let (sum, overflow) = node.size.addingReportingOverflow(c.size)
            node.size = overflow ? .max : sum
            node.fileCount += c.fileCount
        }
        node.children.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
