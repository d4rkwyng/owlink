import XCTest
@testable import CedricCore

/// iOS recovery drafts (astra-04, 552, 421, 551): a draft is cleared only when
/// its text is known to be on disk, and it is matched to a file by identity.
final class RecoveryDraftIdentityTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("owl-draft-id-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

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
    func testLaunchKeepsDraftWhenFileIsNewerButHoldsOtherText() throws {
        let f = dir.appendingPathComponent("note.txt")
        try Data("remote correction".utf8).write(to: f)
        let r = try record(for: f, text: "local interview notes", savedAt: Date(timeIntervalSinceNow: -3600))
        let s = store()
        try s.write(r)
        XCTAssertTrue(s.settleAtLaunch(r, at: f), "still to be offered")
        XCTAssertNotNil(s.read(documentPath: r.documentPath), "the draft is still on disk")
    }

    /// GUARD: the file's text is the draft's text: nothing left to offer, the draft goes.
    func testLaunchClearsDraftWhoseTextIsOnDisk() throws {
        let f = dir.appendingPathComponent("note.txt")
        try Data("same text".utf8).write(to: f)
        let r = try record(for: f, text: "same text", savedAt: Date(timeIntervalSinceNow: -3600))
        let s = store()
        try s.write(r)
        XCTAssertFalse(s.settleAtLaunch(r, at: f))
        XCTAssertNil(s.read(documentPath: r.documentPath))
    }

    /// GUARD: a draft newer than the file is offered, and kept.
    func testLaunchOffersDraftNewerThanFile() throws {
        let f = dir.appendingPathComponent("note.txt")
        try Data("old".utf8).write(to: f)
        let r = try record(for: f, text: "new", savedAt: Date(timeIntervalSinceNow: 60))
        let s = store()
        try s.write(r)
        XCTAssertTrue(s.settleAtLaunch(r, at: f))
        XCTAssertNotNil(s.read(documentPath: r.documentPath))
    }

    // MARK: identity (astra-421, astra-551)

    /// FIX: the draft's file moved and another file now sits at the old path:
    /// the record is not offered for that file, and stays.
    func testDraftIsNotOfferedForADifferentFileAtTheOldPath() throws {
        let a = dir.appendingPathComponent("notes.txt")
        try Data("A text".utf8).write(to: a)
        let r = try record(for: a, text: "A draft", savedAt: Date(timeIntervalSinceNow: 60))
        let s = store()
        try s.write(r)
        let moved = dir.appendingPathComponent("archive.txt")
        try FileManager.default.moveItem(at: a, to: moved)
        try Data("B text".utf8).write(to: a)
        XCTAssertEqual(r.fileMatch(for: a), .different)
        XCTAssertNil(s.pending(for: a, documentModified: nil), "no Restore into the other file")
        XCTAssertNotNil(s.read(documentPath: r.documentPath), "the draft is kept")
    }

    /// GUARD: the same file (still at its path) gets its draft.
    func testDraftIsOfferedForTheSameFile() throws {
        let a = dir.appendingPathComponent("notes.txt")
        try Data("A text".utf8).write(to: a)
        let r = try record(for: a, text: "A draft", savedAt: Date(timeIntervalSinceNow: 60))
        let s = store()
        try s.write(r)
        XCTAssertNotEqual(r.fileMatch(for: a), .different)
        XCTAssertEqual(s.pending(for: a, documentModified: nil)?.text, "A draft")
    }

    /// GUARD: a record with no bookmark is matched by path, as before.
    func testRecordWithoutBookmarkIsMatchedByPath() throws {
        let a = dir.appendingPathComponent("notes.txt")
        try Data("A text".utf8).write(to: a)
        let r = try record(for: a, text: "A draft", savedAt: Date(timeIntervalSinceNow: 60), bookmark: false)
        let s = store()
        try s.write(r)
        XCTAssertEqual(r.fileMatch(for: a), .unknown)
        XCTAssertEqual(s.pending(for: a, documentModified: nil)?.text, "A draft")
    }
}
