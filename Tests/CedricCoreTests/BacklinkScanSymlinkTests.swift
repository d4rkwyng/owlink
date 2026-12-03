import Foundation
import Testing
@testable import CedricCore

/// The Mac's backlink scan (BacklinkScan.update with no `read:`) reads every
/// note beneath the folder, never through a symbolic link: a link in a cloned
/// vault must not make it read past the size cap or outside the folder.
@Suite struct BacklinkScanSymlinkTests {
    func tree(_ files: [String: String]) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("backlink-symlink-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for (f, text) in files {
            let u = root.appendingPathComponent(f)
            try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: u)
        }
        return root
    }

    func scan(_ root: URL, _ paths: [String]) -> BacklinkScan {
        var s = BacklinkScan(root: root)
        s.update(notes: paths, dirty: nil)
        return s
    }

    @Test func symlinkToBigFileIsNotReadPastTheCap() throws {
        let big = String(repeating: "[[Alpha]] ", count: BacklinkScan.maxFileBytes / 10 + 10)
        let root = try tree(["Alpha.md": "a\n"])
        let outside = try tree(["Big.txt": big])
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: outside) }
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("Link.md"),
                                                   withDestinationURL: outside.appendingPathComponent("Big.txt"))
        let s = scan(root, ["Alpha.md", "Link.md"])
        #expect(s.files["Link.md"] == nil, "a symlinked note past the cap was read")
        #expect(s.isPartial)
    }

    @Test func symlinkToANoteOutsideTheFolderIsSkipped() throws {
        let root = try tree(["Alpha.md": "a\n"])
        let outside = try tree(["Secret.md": "[[Alpha]]\n"])
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: outside) }
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("Link.md"),
                                                   withDestinationURL: outside.appendingPathComponent("Secret.md"))
        let s = scan(root, ["Alpha.md", "Link.md"])
        #expect(s.files["Link.md"] == nil)
        #expect(s.isPartial)
    }

    @Test func noteReachedThroughAFolderLinkOutIsSkipped() throws {
        let root = try tree(["Alpha.md": "a\n"])
        let outside = try tree(["Note.md": "[[Alpha]]\n"])
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: outside) }
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("Out"), withDestinationURL: outside)
        let s = scan(root, ["Alpha.md", "Out/Note.md"])
        #expect(s.files["Out/Note.md"] == nil)
        #expect(s.isPartial)
    }

    @Test func regularNotesAreStillReadAndNotPartial() throws {
        let root = try tree(["Alpha.md": "a\n", "Sub/Beta.md": "see [[Alpha]]\n"])
        defer { try? FileManager.default.removeItem(at: root) }
        let s = scan(root, ["Alpha.md", "Sub/Beta.md"])
        #expect(s.files["Sub/Beta.md"]?.refs.isEmpty == false)
        #expect(s.files["Alpha.md"] != nil)
        #expect(!s.isPartial)
    }

    /// A FIFO named like a note never blocks the scan; it is skipped.
    @Test func fifoNoteIsSkippedWithoutBlocking() throws {
        let root = try tree(["Alpha.md": "a\n"])
        defer { try? FileManager.default.removeItem(at: root) }
        let fifo = root.appendingPathComponent("Pipe.md").path
        #expect(mkfifo(fifo, 0o600) == 0)
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var result: BacklinkScan?
        DispatchQueue.global().async {
            var s = BacklinkScan(root: root)
            s.update(notes: ["Alpha.md", "Pipe.md"], dirty: nil)
            result = s
            done.signal()
        }
        let finished = done.wait(timeout: .now() + 20) == .success
        if !finished { let fd = open(fifo, O_WRONLY | O_NONBLOCK); if fd >= 0 { close(fd) } }
        #expect(finished)
        if finished { #expect(result?.files["Pipe.md"] == nil && result?.isPartial == true) }
    }
}
