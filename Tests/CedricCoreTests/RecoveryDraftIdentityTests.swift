import Foundation
import Testing
@testable import CedricCore

/// iOS recovery drafts (astra-04, 552, 421, 551): a draft is cleared only when
/// its text is known to be on disk, and it is matched to a file by identity.
@Suite final class RecoveryDraftIdentityTests {
    private let dir: URL

    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("owl-draft-id-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: dir) }

    private func record(for url: URL, text: String, savedAt: Date, bookmark: Bool = true) throws -> RecoveryRecord {
        RecoveryRecord(documentPath: url.standardizedFileURL.path, displayName: url.lastPathComponent,
                       bookmark: bookmark ? try url.bookmarkData(options: .minimalBookmark) : nil,
                       savedAt: savedAt, text: text, encoding: .utf8, lineEnding: .lf,
                       fileIdentity: bookmark ? RecoveryRecord.identity(of: url) : nil)
    }

    private func store() -> RecoveryStore { RecoveryStore(directory: dir.appendingPathComponent("rec")) }

    // MARK: launch scan (astra-04, astra-552)

    /// FIX: the file was saved later (elsewhere, or by another device) with different text:
    /// the draft is not deleted and is still offered.
    @Test func launchKeepsDraftWhenFileIsNewerButHoldsOtherText() throws {
        let f = dir.appendingPathComponent("note.txt")
        try Data("remote correction".utf8).write(to: f)
        let r = try record(for: f, text: "local interview notes", savedAt: Date(timeIntervalSinceNow: -3600))
        let s = store()
        try s.write(r)
        #expect(s.settleAtLaunch(r, at: f), "still to be offered")
        #expect(s.read(documentPath: r.documentPath) != nil, "the draft is still on disk")
    }

    /// GUARD: the file's text is the draft's text: nothing left to offer, the draft goes.
    @Test func launchClearsDraftWhoseTextIsOnDisk() throws {
        let f = dir.appendingPathComponent("note.txt")
        try Data("same text".utf8).write(to: f)
        let r = try record(for: f, text: "same text", savedAt: Date(timeIntervalSinceNow: -3600))
        let s = store()
        try s.write(r)
        #expect(!s.settleAtLaunch(r, at: f))
        #expect(s.read(documentPath: r.documentPath) == nil)
    }

    /// GUARD: a draft newer than the file is offered, and kept.
    @Test func launchOffersDraftNewerThanFile() throws {
        let f = dir.appendingPathComponent("note.txt")
        try Data("old".utf8).write(to: f)
        let r = try record(for: f, text: "new", savedAt: Date(timeIntervalSinceNow: 60))
        let s = store()
        try s.write(r)
        #expect(s.settleAtLaunch(r, at: f))
        #expect(s.read(documentPath: r.documentPath) != nil)
    }

    // MARK: identity (astra-421, astra-551)

    /// FIX: the draft's file moved and another file now sits at the old path:
    /// the record is not offered for that file, and is set aside (kept as a foreign- file).
    @Test func draftIsNotOfferedForADifferentFileAtTheOldPath() throws {
        let a = dir.appendingPathComponent("notes.txt")
        try Data("A text".utf8).write(to: a)
        let r = try record(for: a, text: "A draft", savedAt: Date(timeIntervalSinceNow: 60))
        let s = store()
        try s.write(r)
        let moved = dir.appendingPathComponent("archive.txt")
        try FileManager.default.moveItem(at: a, to: moved)
        try Data("B text".utf8).write(to: a)
        #expect(r.fileMatch(for: a) == .different)
        #expect(s.pending(for: a, documentModified: nil) == nil, "no Restore into the other file")
        #expect(s.read(documentPath: r.documentPath) == nil, "set aside, no longer under the path key")
        #expect(try foreignDrafts(in: s).map(\.text) == ["A draft"], "the draft's bytes are kept, not deleted")
    }

    /// GUARD: the same file (still at its path) gets its draft.
    @Test func draftIsOfferedForTheSameFile() throws {
        let a = dir.appendingPathComponent("notes.txt")
        try Data("A text".utf8).write(to: a)
        let r = try record(for: a, text: "A draft", savedAt: Date(timeIntervalSinceNow: 60))
        let s = store()
        try s.write(r)
        #expect(r.fileMatch(for: a) != .different)
        #expect(s.pending(for: a, documentModified: nil)?.text == "A draft")
    }

    /// GUARD: a record with no bookmark is matched by path, as before.
    @Test func recordWithoutBookmarkIsMatchedByPath() throws {
        let a = dir.appendingPathComponent("notes.txt")
        try Data("A text".utf8).write(to: a)
        let r = try record(for: a, text: "A draft", savedAt: Date(timeIntervalSinceNow: 60), bookmark: false)
        let s = store()
        try s.write(r)
        #expect(r.fileMatch(for: a) == .unknown)
        #expect(s.pending(for: a, documentModified: nil)?.text == "A draft")
    }
}
