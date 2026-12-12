import Foundation
import Testing
@testable import CedricCore

/// Temp tree of empty files. Parent folders are created as needed.
private func astra344Tree(_ files: [String]) throws -> URL {
    let root = tempDir()
    let fm = FileManager.default
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    for path in files {
        let url = root.appendingPathComponent(path)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: url)
    }
    return root
}

/// astra-344: a non-recursive refresh never walked a subfolder the first
/// walk had already named but not entered, so freeing room under the file
/// cap left that folder out of the index.
@Suite struct Astra344FileIndexRefreshTests {
    // FIX: limit 3 reaches `a-reached` and stops before its sibling `z-missed`.
    // Deleting the root's files and refreshing the root must index the sibling.
    @Test func astra344RefreshIndexesUnreachedSiblingFolder() throws {
        let root = try astra344Tree(["a.txt", "b.txt", "a-reached/c.txt", "z-missed/d.txt"])
        defer { try? FileManager.default.removeItem(at: root) }
        var idx = FileIndex.build(root: root, showHidden: false, limit: 3)
        #expect(Set(idx.paths) == ["a.txt", "b.txt", "a-reached/c.txt"])
        #expect(idx.truncated && idx.fileCount == 3)
        let fm = FileManager.default
        try fm.removeItem(at: root.appendingPathComponent("a.txt"))
        try fm.removeItem(at: root.appendingPathComponent("b.txt"))
        idx.refresh("", recursive: false)
        #expect(Set(idx.paths) == ["a-reached/c.txt", "z-missed/d.txt"])
        #expect(idx.fileCount == 2)
    }

    // FIX: the unreached folder is two levels down (`outer/inner`), not a
    // direct child. Refreshing the root walks into it once there is room.
    @Test func astra344RefreshIndexesUnreachedFolderTwoLevelsDeep() throws {
        let root = try astra344Tree(["a.txt", "b.txt", "c.txt", "outer/inner/deep.txt"])
        defer { try? FileManager.default.removeItem(at: root) }
        var idx = FileIndex.build(root: root, showHidden: false, limit: 3)
        #expect(Set(idx.paths) == ["a.txt", "b.txt", "c.txt"])
        #expect(!idx.paths.contains("outer/inner/deep.txt"))
        let fm = FileManager.default
        try fm.removeItem(at: root.appendingPathComponent("a.txt"))
        try fm.removeItem(at: root.appendingPathComponent("b.txt"))
        idx.refresh("", recursive: false)
        #expect(Set(idx.paths) == ["c.txt", "outer/inner/deep.txt"])
        #expect(idx.fileCount == 2)
    }

    // FIX: once the skipped folder fits exactly under the limit, truncated
    // is cleared. The cap is full (3) and every file is indexed.
    @Test func astra344TruncatedIsFalseOnceTheTreeFits() throws {
        let root = try astra344Tree(["a.txt", "b.txt", "c.txt", "missed/d.txt"])
        defer { try? FileManager.default.removeItem(at: root) }
        var idx = FileIndex.build(root: root, showHidden: false, limit: 3)
        #expect(idx.truncated && idx.fileCount == 3)
        #expect(Set(idx.paths) == ["a.txt", "b.txt", "c.txt"])
        try FileManager.default.removeItem(at: root.appendingPathComponent("a.txt"))
        idx.refresh("", recursive: false)
        #expect(Set(idx.paths) == ["b.txt", "c.txt", "missed/d.txt"])
        #expect(idx.fileCount == 3)
        #expect(idx.truncated == false)
    }

    // GUARD: a subfolder created after the build is still indexed.
    @Test func astra344RefreshIndexesANewSubfolder() throws {
        let root = try astra344Tree(["a.txt"])
        defer { try? FileManager.default.removeItem(at: root) }
        var idx = FileIndex.build(root: root, showHidden: false, limit: 10)
        let fm = FileManager.default
        try fm.createDirectory(at: root.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try Data().write(to: root.appendingPathComponent("sub/new.txt"))
        idx.refresh("", recursive: false)
        #expect(Set(idx.paths) == ["a.txt", "sub/new.txt"])
        #expect(idx.fileCount == 2)
        #expect(idx.truncated == false)
    }

    // GUARD: deleting a folder and refreshing its parent forgets its files.
    @Test func astra344RefreshForgetsFilesWhenAFolderIsDeleted() throws {
        let root = try astra344Tree(["a.txt", "gone/b.txt"])
        defer { try? FileManager.default.removeItem(at: root) }
        var idx = FileIndex.build(root: root, showHidden: false, limit: 10)
        #expect(Set(idx.paths) == ["a.txt", "gone/b.txt"])
        try FileManager.default.removeItem(at: root.appendingPathComponent("gone"))
        idx.refresh("", recursive: false)
        #expect(Set(idx.paths) == ["a.txt"])
        #expect(idx.fileCount == 1)
        #expect(idx.truncated == false)
    }

    // GUARD: with more files than the limit after the refresh, truncated
    // stays true and the count never passes the limit. `extra` stays out.
    @Test func astra344TruncatedStaysTrueWhileTheLimitIsStillExceeded() throws {
        let root = try astra344Tree(["a.txt", "b.txt", "c.txt", "d.txt", "extra/e.txt"])
        defer { try? FileManager.default.removeItem(at: root) }
        var idx = FileIndex.build(root: root, showHidden: false, limit: 3)
        #expect(idx.truncated && idx.fileCount == 3)
        #expect(!idx.paths.contains("extra/e.txt"))
        try FileManager.default.removeItem(at: root.appendingPathComponent("d.txt"))
        idx.refresh("", recursive: false)
        #expect(idx.truncated == true)
        #expect(idx.fileCount == 3)
        #expect(idx.fileCount <= idx.limit)
        #expect(!idx.paths.contains("extra/e.txt"))
        #expect(Set(idx.paths).isSubset(of: ["a.txt", "b.txt", "c.txt", "d.txt"]))
    }
}
