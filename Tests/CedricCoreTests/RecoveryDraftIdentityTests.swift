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
    /// the record is not offered for that file, and stays.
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
        #expect(s.read(documentPath: r.documentPath) != nil, "the draft is kept")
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

    // MARK: shared fixture: file A's draft, then another file B at A's path (astra-559, 650, 647)

    /// How B comes to sit at A's path.
    private enum Replacement: CaseIterable {
        /// A moved elsewhere; B written new at the old path (in place).
        case moved
        /// A moved elsewhere; B written new at the old path atomically (a new inode, as iCloud does).
        case movedThenAtomic
        /// A is replaced by B in one step: B's bytes written atomically over A's path (A's inode is gone).
        case replacedAtomically
    }

    private struct Fixture {
        let a: URL
        let aDraft: RecoveryRecord
        let store: RecoveryStore
        let movedTo: URL?
    }

    /// File A with a draft in the store; then `how` puts B at the same path.
    private func fixtureWithBAtPath(_ how: Replacement) throws -> (Fixture, bText: String) {
        // One folder per scenario: the tests loop over every replacement.
        let sub = dir.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let a = sub.appendingPathComponent("notes.txt")
        try Data("A text".utf8).write(to: a)
        let aDraft = try record(for: a, text: "A draft, unsaved", savedAt: Date(timeIntervalSinceNow: 60))
        let s = RecoveryStore(directory: sub.appendingPathComponent("rec"))
        try s.write(aDraft)
        var moved: URL?
        switch how {
        case .moved, .movedThenAtomic:
            let m = sub.appendingPathComponent("archive.txt")
            try FileManager.default.moveItem(at: a, to: m)
            moved = m
            try Data("B text".utf8).write(to: a, options: how == .moved ? [] : .atomic)
        case .replacedAtomically:
            try Data("B text".utf8).write(to: a, options: .atomic)
        }
        return (Fixture(a: a, aDraft: aDraft, store: s, movedTo: moved), "B text")
    }

    /// B's draft, as the editor on B writes it at its first edit.
    private func bDraft(_ f: Fixture) throws -> RecoveryRecord {
        try record(for: f.a, text: "B draft, typed", savedAt: Date(timeIntervalSinceNow: 120))
    }

    /// astra-559, FIX: a draft for another file at the same path is never overwritten: its text stays recoverable.
    @Test func writeForAnotherFileKeepsTheFirstFilesDraft() throws {
        for how in Replacement.allCases {
            let (f, _) = try fixtureWithBAtPath(how)
            let b = try bDraft(f)
            #expect(RecoveryRecord.identity(of: f.a) != f.aDraft.fileIdentity, "\(how): B is another file")
            try f.store.write(b)
            #expect(f.store.read(documentPath: f.a.standardizedFileURL.path)?.text == "B draft, typed", "\(how): B's draft is live")
            let kept = f.store.foreignDrafts().map(\.record.text)
            #expect(kept == ["A draft, unsaved"], "\(how): A's draft is kept, not overwritten: \(kept)")
        }
    }

    /// astra-559, GUARD: the same file's next draft replaces its earlier one, as before (no set-aside).
    @Test func writeForTheSameFileReplacesItsDraft() throws {
        let a = dir.appendingPathComponent("notes.txt")
        try Data("A text".utf8).write(to: a)
        let s = store()
        try s.write(try record(for: a, text: "first", savedAt: Date(timeIntervalSinceNow: 10)))
        try s.write(try record(for: a, text: "second", savedAt: Date(timeIntervalSinceNow: 20)))
        #expect(s.read(documentPath: a.standardizedFileURL.path)?.text == "second")
        #expect(s.foreignDrafts().isEmpty)
    }

    /// astra-650 (1), GUARD: a file atomically rewritten by another app (new inode, same path) cannot be told
    /// from another file (a bookmark resolves to the old path either way, checked on the Mac), so its draft is
    /// not restored into it; but the record stays in the live list, which the launch scan offers (Copy Text).
    @Test func atomicallyRewrittenFilesDraftStaysOnTheLaunchList() throws {
        let a = dir.appendingPathComponent("notes.txt")
        try Data("A text".utf8).write(to: a)
        let r = try record(for: a, text: "A draft", savedAt: Date(timeIntervalSinceNow: 60))
        let s = store()
        try s.write(r)
        try Data("A text, edited elsewhere".utf8).write(to: a, options: .atomic)
        #expect(RecoveryRecord.identity(of: a) != r.fileIdentity, "precondition: the inode changed")
        #expect(!r.canRestore(into: a))
        #expect(s.all().map(\.text) == ["A draft"])
    }

    /// astra-650 (1), GUARD: a moved file with another one at its old path is still `.different`.
    @Test func movedFileWithAnotherAtItsOldPathIsStillDifferent() throws {
        for how in [Replacement.moved, .movedThenAtomic] {
            let (f, _) = try fixtureWithBAtPath(how)
            #expect(f.aDraft.fileMatch(for: f.a) == .different, "\(how)")
            #expect(f.aDraft.fileMatch(for: try #require(f.movedTo)) != .different, "\(how): A is where it moved")
        }
    }

    /// astra-650 (2), FIX: a draft set aside as another file's is listed, with its text, so the user can reach it;
    /// the live list (`all()`) does not include it.
    @Test func setAsideDraftIsListedForTheUser() throws {
        let (f, _) = try fixtureWithBAtPath(.movedThenAtomic)
        try f.store.write(try bDraft(f))
        let listed = f.store.foreignDrafts()
        #expect(listed.count == 1)
        #expect(listed.first?.record.text == "A draft, unsaved")
        #expect(listed.first?.record.documentPath == f.aDraft.documentPath)
        #expect(f.store.all().map(\.text) == ["B draft, typed"], "the live list holds only B's draft")
    }

    /// astra-650 (2), GUARD: an unreadable file set aside is not a draft to list.
    @Test func unreadableSetAsideFileIsNotListedAsADraft() throws {
        let s = store()
        try Data("x".utf8).write(to: dir.appendingPathComponent("x.txt"))
        try s.write(try record(for: dir.appendingPathComponent("x.txt"), text: "t", savedAt: Date()))
        let live = s.fileURL(forDocumentPath: dir.appendingPathComponent("x.txt").standardizedFileURL.path)
        try Data("not a plist".utf8).write(to: live)
        _ = s.all()
        #expect(s.foreignDrafts().isEmpty)
    }

    // astra-647: the same fixture, from the user's side.

    /// astra-647 (1), FIX: typing in B does not destroy A's draft: B is not offered A's draft, B's first write
    /// goes through, and A's draft bytes are still recoverable.
    @Test func typingInBKeepsAsDraftRecoverable() throws {
        for how in Replacement.allCases {
            let (f, _) = try fixtureWithBAtPath(how)
            let path = f.a.standardizedFileURL.path
            // Opening B at the path: A's draft is not offered for it (moved cases), then B is typed in.
            if how != .replacedAtomically {
                #expect(f.store.settleAtReopen(for: f.a, documentModified: nil, loadedText: "B text") == nil, "\(how)")
            }
            try f.store.write(try bDraft(f))
            #expect(f.store.read(documentPath: path)?.text == "B draft, typed", "\(how)")
            let all = (f.store.all() + f.store.foreignDrafts().map(\.record)).map(\.text)
            #expect(all.contains("A draft, unsaved"), "\(how): A's draft bytes survive: \(all)")
        }
    }

    /// astra-647 (2), FIX: a launch Restore never puts A's draft into B: only the file the draft was made for
    /// may take it.
    @Test func restoreNeverWritesAsDraftIntoB() throws {
        for how in Replacement.allCases {
            let (f, _) = try fixtureWithBAtPath(how)
            #expect(!f.aDraft.canRestore(into: f.a), "\(how): B sits at the path")
            if let m = f.movedTo { #expect(f.aDraft.canRestore(into: m), "\(how): A itself is fine") }
        }
    }

    /// astra-647 (2), GUARD: a record from before identities (none stored) may restore into the file at its path.
    @Test func recordWithoutIdentityMayRestoreIntoItsPath() throws {
        let a = dir.appendingPathComponent("notes.txt")
        try Data("A text".utf8).write(to: a)
        let r = try record(for: a, text: "A draft", savedAt: Date(), bookmark: false)
        #expect(r.fileIdentity == nil)
        #expect(r.canRestore(into: a))
    }

    /// GUARD (new API): discarding a set-aside draft deletes that file only; B's live draft stays.
    @Test func discardingASetAsideDraftLeavesTheLiveOne() throws {
        let (f, _) = try fixtureWithBAtPath(.replacedAtomically)
        try f.store.write(try bDraft(f))
        let d = try #require(f.store.foreignDrafts().first)
        f.store.discard(d)
        #expect(f.store.foreignDrafts().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: d.url.path))
        #expect(f.store.read(documentPath: f.a.standardizedFileURL.path)?.text == "B draft, typed")
    }
}
