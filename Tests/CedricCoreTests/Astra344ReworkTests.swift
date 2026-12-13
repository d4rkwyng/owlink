import Foundation
import Testing
@testable import CedricCore

/// Temp tree of empty files. Parent folders are created as needed.
private func astra344ReworkTree(_ files: [String]) throws -> URL {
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

/// Paths Quick Open would show for `query` (empty: every indexed file).
private func astra344ReworkHits(_ idx: FileIndex, _ query: String) -> [String] {
    let match = FileMatchIndex(paths: idx.paths)
    return match.rank(query).map { match.paths[$0] }
}

/// Astra 344 rework: clearing the limited-results note must not depend on
/// a pending subfolder, and a refresh that stores nothing must not rescan
/// the whole index. An unreadable child is not readable content the cap
/// left out, so it does not keep the note.
@Suite struct Astra344ReworkTests {
    // FIX: a root of only files, built at the cap so the last file is cut.
    // Delete one file and refresh. Quick Open must return every file now
    // under the cap, hide "The folder has more files than Open Quickly
    // lists.", and a later refresh must still index a new file.
    @Test func clippedFilesOnlyRefreshShowsEveryFileAndClearsLimitNoteFIX() throws {
        let root = try astra344ReworkTree(["a.txt", "b.txt", "c.txt", "d.txt"])
        defer { try? FileManager.default.removeItem(at: root) }
        var idx = FileIndex.build(root: root, showHidden: false, limit: 3)
        #expect(Set(idx.paths) == ["a.txt", "b.txt", "c.txt"])
        #expect(idx.truncated, "the build stops at the cap and shows the results-limited note")
        #expect(astra344ReworkHits(idx, "d").isEmpty, "the clipped file is not in search results yet")

        try FileManager.default.removeItem(at: root.appendingPathComponent("a.txt"))
        idx.refresh("", recursive: false)

        #expect(Set(astra344ReworkHits(idx, "")) == ["b.txt", "c.txt", "d.txt"],
                "Quick Open returns every file now within the cap")
        #expect(astra344ReworkHits(idx, "d") == ["d.txt"],
                "search finds the file the cap had cut")
        #expect(!idx.truncated,
                "results-limited note is still shown: “The folder has more files than Open Quickly lists.”")

        try FileManager.default.removeItem(at: root.appendingPathComponent("b.txt"))
        try Data().write(to: root.appendingPathComponent("later.txt"))
        idx.refresh("", recursive: false)
        #expect(Set(astra344ReworkHits(idx, "")) == ["c.txt", "d.txt", "later.txt"],
                "a further refresh still indexes")
        #expect(astra344ReworkHits(idx, "later") == ["later.txt"],
                "search finds the file the further refresh indexed")
        #expect(!idx.truncated,
                "results-limited note is still shown after the further refresh")
    }

    // GUARD: a child folder that cannot be read stays out of search.
    // Refreshing the root twice still returns the readable file and does not crash.
    @Test func unreadableChildRefreshTwiceStaysCorrectGUARD() throws {
        let root = try astra344ReworkTree(["visible.txt"])
        let sealed = root.appendingPathComponent("sealed", isDirectory: true)
        defer {
            chmod(sealed.path, 0o755)
            try? FileManager.default.removeItem(at: root)
        }
        try FileManager.default.createDirectory(at: sealed, withIntermediateDirectories: true)
        try Data().write(to: sealed.appendingPathComponent("hidden.txt"))
        #expect(chmod(sealed.path, 0o000) == 0)
        var couldList = false
        if (try? FileManager.default.contentsOfDirectory(at: sealed, includingPropertiesForKeys: nil)) != nil {
            couldList = true
        }
        #expect(!couldList, "the child folder cannot be listed")

        var idx = FileIndex.build(root: root, showHidden: false, limit: 10)
        #expect(astra344ReworkHits(idx, "visible") == ["visible.txt"])
        #expect(!idx.paths.contains("sealed/hidden.txt"), "the unreadable folder's file is not indexed")
        #expect(!idx.truncated, "an unreadable child does not by itself show the results-limited note")

        idx.refresh("", recursive: false)
        idx.refresh("", recursive: false)
        #expect(Set(astra344ReworkHits(idx, "")) == ["visible.txt"],
                "two refreshes leave the readable file in Quick Open")
        #expect(!idx.paths.contains("sealed/hidden.txt"),
                "two refreshes still leave the unreadable folder's file out")
        #expect(astra344ReworkHits(idx, "visible") == ["visible.txt"],
                "search still finds the readable file after two refreshes")
        #expect(!idx.truncated)
        #expect(idx.fileCount == 1)
    }

    // FIX: the cap stops the build before an unreadable child (`sealed`).
    // Deleting one readable file brings the rest under the cap. The child
    // still cannot be listed, and that must not keep "The folder has more
    // files than Open Quickly lists." The note is only for readable files
    // the cap left out.
    @Test func unreadableChildClearsLimitNoteWhenReadableFilesFitFIX() throws {
        let root = try astra344ReworkTree(["a.txt", "b.txt", "c.txt"])
        let sealed = root.appendingPathComponent("sealed", isDirectory: true)
        defer {
            chmod(sealed.path, 0o755)
            try? FileManager.default.removeItem(at: root)
        }
        try FileManager.default.createDirectory(at: sealed, withIntermediateDirectories: true)
        try Data().write(to: sealed.appendingPathComponent("hidden.txt"))
        #expect(chmod(sealed.path, 0o000) == 0)
        var couldList = false
        if (try? FileManager.default.contentsOfDirectory(at: sealed, includingPropertiesForKeys: nil)) != nil {
            couldList = true
        }
        #expect(!couldList, "the child folder cannot be listed")

        var idx = FileIndex.build(root: root, showHidden: false, limit: 3)
        #expect(idx.truncated, "the build stops at the cap")
        #expect(Set(idx.paths) == ["a.txt", "b.txt", "c.txt"])
        #expect(!idx.paths.contains("sealed/hidden.txt"))

        try FileManager.default.removeItem(at: root.appendingPathComponent("a.txt"))
        idx.refresh("", recursive: false)

        #expect(idx.truncated == false)
        #expect(Set(astra344ReworkHits(idx, "")) == ["b.txt", "c.txt"],
                "Quick Open returns the readable files now under the cap")
        #expect(!idx.paths.contains("sealed/hidden.txt"),
                "the unreadable folder's file stays out of the index")
        #expect(idx.fileCount == 2)
    }
}
