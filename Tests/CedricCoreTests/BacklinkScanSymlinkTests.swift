import Foundation
import Testing
@testable import CedricCore

/// The Mac's backlink scan (BacklinkScan.update with no `read:`) reads every
/// note beneath the folder, never through a symbolic link: a link in a cloned
/// vault must not make it read past the size cap or outside the folder.
@Suite(.offPool) struct BacklinkScanSymlinkTests {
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

    /// A folder whose name starts with a combining mark: Swift sees the
    /// slash and the mark as one character, so a text split missed the
    /// folder and its notes were left out (and the pane said "Partial").
    @Test func notesInAFolderStartingWithACombiningMarkAreRead() throws {
        let paths = ["Alpha.md", "\u{301}m/One.md", "sub/\u{301}n/Two.md"]
        let root = try tree([paths[0]: "a\n", paths[1]: "[[Alpha]]\n", paths[2]: "[[Alpha]]\n"])
        defer { try? FileManager.default.removeItem(at: root) }
        let s = scan(root, paths)
        #expect(s.files.count == 3)
        #expect(!s.isPartial)
    }

    @Test func regularNotesAreStillReadAndNotPartial() throws {
        let root = try tree(["Alpha.md": "a\n", "Sub/Beta.md": "see [[Alpha]]\n"])
        defer { try? FileManager.default.removeItem(at: root) }
        let s = scan(root, ["Alpha.md", "Sub/Beta.md"])
        #expect(s.files["Sub/Beta.md"]?.refs.isEmpty == false)
        #expect(s.files["Alpha.md"] != nil)
        #expect(!s.isPartial)
    }

    /// Runs `work` on a thread of its own and returns how long it took, measured in the thread
    /// (so a slow start on a busy runner does not count), or nil if it had not finished after
    /// `cap` seconds. Not DispatchQueue.global(): on a 3-core CI runner its blocks starve behind
    /// other tests' CPU work (the macOS 15 job lost 45 s of one run that way, PR 82; see also
    /// ReadOnlyFileTests.aFIFOInTheCheckedFilesPlaceDoesntHangTheSave).
    func timed(cap: TimeInterval = 20, unblock: () -> Void, _ work: @escaping @Sendable () -> Void) -> TimeInterval? {
        final class Box: @unchecked Sendable { var seconds: TimeInterval? }
        let box = Box()
        let done = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            let t0 = ProcessInfo.processInfo.systemUptime
            work()
            box.seconds = ProcessInfo.processInfo.systemUptime - t0
            done.signal()
        }
        if done.wait(timeout: .now() + cap) != .success {
            unblock() // let a stuck open finish so the test process can exit
            return nil
        }
        return box.seconds
    }

    /// A FIFO named like a note never blocks the scan; it is skipped. The real check is how long
    /// the scan itself takes (about 2 s at most; it takes milliseconds); the 20 s cap only
    /// keeps a regression from hanging the run.
    @Test func fifoNoteIsSkippedWithoutBlocking() throws {
        let root = try tree(["Alpha.md": "a\n"])
        defer { try? FileManager.default.removeItem(at: root) }
        let fifo = root.appendingPathComponent("Pipe.md").path
        #expect(mkfifo(fifo, 0o600) == 0)
        final class Holder: @unchecked Sendable { var scan: BacklinkScan? }
        let result = Holder()
        let took = timed(unblock: { let fd = open(fifo, O_WRONLY | O_NONBLOCK); if fd >= 0 { close(fd) } }) {
            var s = BacklinkScan(root: root)
            s.update(notes: ["Alpha.md", "Pipe.md"], dirty: nil)
            result.scan = s
        }
        let seconds = try #require(took, "the scan did not finish within 20 s")
        #expect(seconds < 2, "the scan took \(seconds) s")
        #expect(result.scan?.files["Pipe.md"] == nil && result.scan?.isPartial == true)
        #expect(result.scan?.files["Alpha.md"] != nil)
    }

    /// `readBeneath` itself (what the iOS scan calls): a FIFO with no writer is skipped at once,
    /// whether it is opened first or its type is looked at first; a link to one is skipped too.
    @Test func readBeneathSkipsAFIFOWithoutOpeningItBlocking() throws {
        let root = try tree(["Alpha.md": "a\n"])
        defer { try? FileManager.default.removeItem(at: root) }
        let fifo = root.appendingPathComponent("Pipe.md").path
        #expect(mkfifo(fifo, 0o600) == 0)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("ToPipe.md"),
                                                   withDestinationURL: URL(fileURLWithPath: fifo))
        let dir = open(root.path, O_RDONLY | O_DIRECTORY)
        defer { close(dir) }
        for name in ["Pipe.md", "ToPipe.md"] {
            final class Holder: @unchecked Sendable { var read: BacklinkScan.NoteRead? }
            let result = Holder()
            let took = timed(unblock: { let fd = open(fifo, O_WRONLY | O_NONBLOCK); if fd >= 0 { close(fd) } }) {
                result.read = BacklinkScan.readBeneath(name, root: dir)
            }
            let seconds = try #require(took, "readBeneath(\(name)) did not return within 20 s")
            #expect(seconds < 2, "readBeneath(\(name)) took \(seconds) s")
            if case .skipped? = result.read {} else { Issue.record("\(name): expected skipped, got \(String(describing: result.read))") }
        }
        if case .read = BacklinkScan.readBeneath("Alpha.md", root: dir) {} else { Issue.record("a regular note was not read") }
    }
}
