import Foundation
import Testing
@testable import CedricCore

/// A save (⌘S, Save As, quit's Save As) counts as done only once the new
/// file and its name are on the disk (Astra 27e #5): the tab then becomes
/// clean and its session buffer removable, so a power loss after the
/// session cleanup reached the disk but before the save did would lose
/// the text. The atomic save flushes its new file before the rename and
/// the folder after it; either flush failing fails the save.
@Suite(.serialized) struct SaveDurabilityTests {
    private let fm = FileManager.default

    private func folder() throws -> URL {
        let d = tempDir()
        try fm.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    private func names(_ dir: URL) throws -> Set<String> { Set(try fm.contentsOfDirectory(atPath: dir.path)) }

    @Test func aFailedFileFlushFailsTheSaveAndKeepsTheOldFile() throws {
        let dir = try folder()
        defer { try? fm.removeItem(at: dir) }
        let doc = dir.appendingPathComponent("doc.txt")
        try Data("old\n".utf8).write(to: doc)
        #expect(throws: (any Error).self) {
            try DocumentWrite.write(Data("new\n".utf8), to: doc, faults: DocumentWrite.Faults(failFileFlush: true))
        }
        #expect(try String(contentsOf: doc, encoding: .utf8) == "old\n", "not renamed over the old file")
        #expect(try names(dir) == ["doc.txt"], "no new file left beside it")
    }

    @Test func aFailedFileFlushFailsSaveAsToANewFile() throws {
        let dir = try folder()
        defer { try? fm.removeItem(at: dir) }
        let doc = dir.appendingPathComponent("new.txt")
        #expect(throws: (any Error).self) {
            try DocumentWrite.write(Data("new\n".utf8), to: doc, faults: DocumentWrite.Faults(failFileFlush: true))
        }
        #expect(try names(dir).isEmpty, "nothing written")
    }

    @Test func aFailedFolderFlushAfterTheRenameFailsTheSave() throws {
        let dir = try folder()
        defer { try? fm.removeItem(at: dir) }
        let doc = dir.appendingPathComponent("new.txt")
        var failure: Error?
        do {
            try DocumentWrite.write(Data("new\n".utf8), to: doc, faults: DocumentWrite.Faults(failFolderFlush: true))
        } catch { failure = error }
        #expect(failure != nil, "the save fails")
        // In place (readers may see it), but not confirmed on the disk:
        // the caller doesn't count it as saved, and the error says the
        // save left this file there (the next ⌘S's sheet: Owlink's own).
        #expect(try names(dir) == ["new.txt"])
        #expect(failure.flatMap(DocumentWrite.fileLeft(by:)) == DiskStamp.of(doc))
    }

    @Test func aSaveWithoutFaultsStillWorks() throws {
        let dir = try folder()
        defer { try? fm.removeItem(at: dir) }
        let doc = dir.appendingPathComponent("doc.txt")
        try Data("old\n".utf8).write(to: doc)
        try DocumentWrite.write(Data("new\n".utf8), to: doc)
        #expect(try String(contentsOf: doc, encoding: .utf8) == "new\n")
        #expect(try names(dir) == ["doc.txt"])
    }

    /// Filled on the test's own thread: the save is synchronous.
    private final class Seen: @unchecked Sendable { var lines: [String] = [] }

    /// astra-245: the flushes themselves, not only what a failed one does: the new file before the rename, the
    /// folder after it.
    @Test func aSaveFlushesTheNewFileThenTheFolder() throws {
        let dir = try folder()
        defer { try? fm.removeItem(at: dir) }
        let doc = dir.appendingPathComponent("doc.txt")
        try Data("old\n".utf8).write(to: doc)
        let seen = Seen()
        let probe = PrivateDirectory.FlushProbe { fd in
            var st = stat()
            let folder = fstat(fd, &st) == 0 && st.st_mode & S_IFMT == S_IFDIR
            let now = (try? String(contentsOf: doc, encoding: .utf8)) ?? "none"
            seen.lines.append("\(folder ? "folder" : "file \(st.st_size)") while doc is \(now)")
        }
        try PrivateDirectory.$flushed.withValue(probe) { try DocumentWrite.write(Data("newer\n".utf8), to: doc) }
        #expect(seen.lines == ["file 6 while doc is old\n", "folder while doc is newer\n"])
    }

    /// sonnet-20: a save made "Date Created" the time of the save, and showed a hidden file again.
    @Test func aSaveKeepsTheCreationDateAndHiddenFlag() throws {
        let dir = try folder()
        defer { try? fm.removeItem(at: dir) }
        let doc = dir.appendingPathComponent("doc.txt")
        let text = Data([0xEF, 0xBB, 0xBF]) + Data("new\r\nline\n".utf8)
        try Data("old\n".utf8).write(to: doc)
        try fm.setAttributes([.creationDate: Date(timeIntervalSince1970: 1_500_000_000)], ofItemAtPath: doc.path)
        #expect(chflags(doc.path, UInt32(UF_HIDDEN | UF_NODUMP)) == 0)
        for round in 1...2 {
            let start = Date().addingTimeInterval(-2)
            let stamp = try DocumentWrite.write(text, to: doc)
            var st = stat()
            #expect(stat(doc.path, &st) == 0)
            #expect(st.st_birthtimespec.tv_sec == 1_500_000_000, "save \(round)")
            #expect(st.st_flags & UInt32(UF_HIDDEN | UF_NODUMP) == UInt32(UF_HIDDEN | UF_NODUMP), "save \(round)")
            // GUARD: the bytes, the modification date and the stamp are the new file's.
            #expect(try Data(contentsOf: doc) == text)
            #expect(Double(st.st_mtimespec.tv_sec) >= start.timeIntervalSince1970.rounded(.down))
            let now = DiskStamp.of(doc)
            #expect(now?.identity == stamp.identity && now?.modified == stamp.modified && now?.size == stamp.size)
        }
        // GUARD: a new file has its own date.
        let new = dir.appendingPathComponent("new.txt")
        try DocumentWrite.write(text, to: new)
        var st = stat()
        #expect(stat(new.path, &st) == 0 && st.st_birthtimespec.tv_sec > 1_600_000_000 && st.st_flags & UInt32(UF_HIDDEN) == 0)
    }
}
