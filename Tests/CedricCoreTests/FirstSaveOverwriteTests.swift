import Foundation
import Testing
@testable import CedricCore

/// Astra round 2, item 22: ⌘S on a tab that never read or wrote its file
/// (a new tab for a path that did not exist, a restored never-saved
/// draft) overwrote a file that appeared at that path since, without
/// asking. The tab's stamp for such a tab has no date (`DiskStamp(modified: nil)`,
/// EditorDocument's starting value).
@Suite struct FirstSaveOverwriteTests {
    let fm = FileManager.default

    func folder() throws -> URL {
        let u = fm.temporaryDirectory.appendingPathComponent("first-save-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    func text(_ u: URL) -> String? { try? String(contentsOf: u, encoding: .utf8) }

    @Test func fileAppearingBeforeTheFirstSaveIsAChange() throws {
        let dir = try folder(); defer { try? fm.removeItem(at: dir) }
        let url = dir.appendingPathComponent("notes.txt")
        let neverSaved = DiskStamp(modified: nil)
        // Nothing at the path yet: the first ⌘S just writes.
        #expect(!DiskStamp.changed(known: neverSaved, current: DiskStamp.of(url)))
        #expect(DiskStamp.status(known: neverSaved, at: url) == .same)
        // Another app creates the file in the meantime.
        try Data("theirs\n".utf8).write(to: url)
        #expect(DiskStamp.changed(known: neverSaved, current: DiskStamp.of(url)), "the file that appeared is a change: ⌘S must ask")
        #expect(DiskStamp.status(known: neverSaved, at: url) == .changed)
    }

    @Test func restoredNeverSavedDraftSeesTheFileThatAppeared() throws {
        let dir = try folder(); defer { try? fm.removeItem(at: dir) }
        let url = dir.appendingPathComponent("draft.txt")
        try Data("theirs\n".utf8).write(to: url)
        let restored = DiskStamp.restored(DiskStamp(modified: nil), for: url)
        #expect(DiskStamp.changed(known: restored, current: DiskStamp.of(url)))
    }

    @Test func writerRefusesAFileThatAppearedSinceTheNeverSavedCheck() throws {
        let dir = try folder(); defer { try? fm.removeItem(at: dir) }
        let url = dir.appendingPathComponent("notes.txt")
        // ⌘S saw no file (no `seen`), then one appeared before the write.
        try Data("theirs\n".utf8).write(to: url)
        #expect(throws: (any Error).self) {
            try DocumentWrite.write(Data("mine\n".utf8), to: url, expecting: DiskStamp(modified: nil), seen: nil)
        }
        #expect(text(url) == "theirs\n", "their file is untouched")
    }

    @Test func firstSaveToAFreePathStillWrites() throws {
        let dir = try folder(); defer { try? fm.removeItem(at: dir) }
        let url = dir.appendingPathComponent("new.txt")
        let neverSaved = DiskStamp(modified: nil)
        #expect(!DiskStamp.changed(known: neverSaved, current: DiskStamp.of(url)))
        let stamp = try DocumentWrite.write(Data("mine\n".utf8), to: url, expecting: neverSaved, seen: nil)
        #expect(text(url) == "mine\n")
        #expect(stamp.modified != nil)
        // The tab now knows the file: a second ⌘S is not a change.
        #expect(!DiskStamp.changed(known: stamp, current: DiskStamp.of(url)))
    }

    /// Save As passes neither `expecting` nor `seen`: the system's own
    /// Replace dialog already asked, so the write goes through.
    @Test func confirmedSaveAsOverAnExistingFileStillWrites() throws {
        let dir = try folder(); defer { try? fm.removeItem(at: dir) }
        let url = dir.appendingPathComponent("chosen.txt")
        try Data("theirs\n".utf8).write(to: url)
        try DocumentWrite.write(Data("mine\n".utf8), to: url, expecting: nil, seen: nil)
        #expect(text(url) == "mine\n")
    }
}
