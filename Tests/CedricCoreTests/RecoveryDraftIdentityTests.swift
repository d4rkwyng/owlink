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

    /// astra-881: a file that can't be looked at was called the same by its bookmark, while `canRestore` said no.
    @Test func aFileThatCannotBeLookedAtIsNotKnownToBeTheSame() throws {
        let a = dir.appendingPathComponent("notes.txt")
        try Data("A text".utf8).write(to: a)
        let r = try record(for: a, text: "A draft", savedAt: Date(timeIntervalSinceNow: 60))
        #expect(r.fileMatch(for: a) == .same)
        #expect(r.fileMatch(for: a, identity: { _ in nil }) == .unknown)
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

    /// astra-878 (RULE CHANGE, like astra-829): a record with no identity and no bookmark is no longer matched
    /// by path; it is not offered for the file at its path (its text stays on the launch list for Copy Text).
    @Test func recordWithoutBookmarkIsNotMatchedByPath() throws {
        let a = dir.appendingPathComponent("notes.txt")
        try Data("A text".utf8).write(to: a)
        let r = try record(for: a, text: "A draft", savedAt: Date(timeIntervalSinceNow: 60), bookmark: false)
        let s = store()
        try s.write(r)
        #expect(r.fileMatch(for: a) == .unknown)
        #expect(s.pending(for: a, documentModified: nil) == nil)
        #expect(s.all().map(\.text) == ["A draft"], "kept")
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

    // MARK: astra-829: an unknown identity fails closed (RULE CHANGE: a record with no identity used to be
    // restorable into the file at its path and overwritten in place; it is now neither)

    /// astra-829 RED 2: a record from before identities (none stored) and no bookmark cannot be restored into any file.
    /// (RULE FLIP: this test used to expect `true`, "may restore into the file at its path".)
    @Test func recordWithoutIdentityOrBookmarkIsNeverRestoredIntoAFile() throws {
        let a = dir.appendingPathComponent("notes.txt")
        try Data("A text".utf8).write(to: a)
        let r = try record(for: a, text: "A draft", savedAt: Date(), bookmark: false)
        #expect(r.fileIdentity == nil)
        #expect(r.bookmark == nil)
        #expect(!r.canRestore(into: a))
    }

    /// astra-829, GUARD: no identity but a bookmark that leads to this URL: restorable.
    @Test func recordWithoutIdentityButWithAResolvingBookmarkMayRestore() throws {
        let a = dir.appendingPathComponent("notes.txt")
        try Data("A text".utf8).write(to: a)
        var r = try record(for: a, text: "A draft", savedAt: Date())
        r.fileIdentity = nil
        #expect(r.bookmark != nil)
        #expect(r.canRestore(into: a))
        let other = dir.appendingPathComponent("other.txt")
        try Data("other".utf8).write(to: other)
        #expect(!r.canRestore(into: other), "a bookmark to a different path is no leave to restore here")
    }

    /// astra-829 / Copilot finding, RED: a bookmark follows the path when its file is gone, so it RESOLVES to a different
    /// file there (host evidence, scratch/fix-073-dataloss/pkg/bm/bm.out: every replace case resolves to the same path with
    /// stale = true; an untouched file is stale = false). A draft with no identity must not be restored into it.
    @Test func recordWithoutIdentityIsNotRestoredIntoAFileThatReplacedItsFile() throws {
        enum How: CaseIterable { case deleteAndRecreate, renameOver, replaceItem, moveAwayAndNew }
        for how in How.allCases {
            let sub = dir.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
            let a = sub.appendingPathComponent("notes.txt")
            try Data("A text".utf8).write(to: a)
            var r = try record(for: a, text: "A draft", savedAt: Date())
            r.fileIdentity = nil
            #expect(r.canRestore(into: a), "\(how): the untouched file is restorable (guard)")
            let tmp = sub.appendingPathComponent("tmp.txt")
            switch how {
            case .deleteAndRecreate:
                try FileManager.default.removeItem(at: a)
                try Data("B text".utf8).write(to: a)
            case .renameOver:
                try Data("B text".utf8).write(to: tmp)
                #expect(rename(tmp.path, a.path) == 0)
            case .replaceItem:
                try Data("B text".utf8).write(to: tmp)
                _ = try FileManager.default.replaceItemAt(a, withItemAt: tmp)
            case .moveAwayAndNew:
                try FileManager.default.moveItem(at: a, to: sub.appendingPathComponent("moved.txt"))
                try Data("B text".utf8).write(to: a)
            }
            #expect(!r.canRestore(into: a), "\(how): a different file now sits at the path")
        }
    }

    /// astra-829 RED 1: a 0.7.1 draft (no identity) and a DIFFERENT file at the path: typing in the new file
    /// keeps the legacy draft, set aside and listed, not overwritten in place.
    @Test func typingInAnotherFileKeepsALegacyDraftWithNoIdentity() throws {
        for withBookmark in [false, true] {
            let sub = dir.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
            let a = sub.appendingPathComponent("notes.txt")
            try Data("A text".utf8).write(to: a)
            var legacy = try record(for: a, text: "legacy A draft", savedAt: Date(timeIntervalSinceNow: 60), bookmark: withBookmark)
            legacy.fileIdentity = nil
            let s = RecoveryStore(directory: sub.appendingPathComponent("rec"))
            try s.write(legacy)
            try FileManager.default.moveItem(at: a, to: sub.appendingPathComponent("archive.txt"))
            try Data("B text".utf8).write(to: a)
            let b = try record(for: a, text: "B draft, typed", savedAt: Date(timeIntervalSinceNow: 120))
            #expect(b.fileIdentity != nil)
            try s.write(b)
            #expect(s.read(documentPath: a.standardizedFileURL.path)?.text == "B draft, typed", "bookmark \(withBookmark)")
            #expect(s.foreignDrafts().map(\.record.text) == ["legacy A draft"], "bookmark \(withBookmark): the legacy draft is set aside and listed")
            #expect(s.all().map(\.text) == ["B draft, typed"], "bookmark \(withBookmark): and not offered inline")
        }
    }

    private func nilIdentityRecord(_ path: URL, text: String, at: TimeInterval, writer: String?) -> RecoveryRecord {
        RecoveryRecord(documentPath: path.standardizedFileURL.path, displayName: path.lastPathComponent, bookmark: nil,
                       savedAt: Date(timeIntervalSinceNow: at), text: text, encoding: .utf8, lineEnding: .lf,
                       fileIdentity: nil, writerToken: writer)
    }

    /// astra-829 (HK-47 ruling), RED: a legacy draft with no identity, and a writer whose own identity is nil
    /// (its stat failed): the first write keeps the legacy draft, set aside, not overwritten in place.
    @Test func aWriterWithNoIdentityKeepsALegacyDraftWithNoIdentity() throws {
        let path = dir.appendingPathComponent("gone.txt")
        let s = store()
        try s.write(nilIdentityRecord(path, text: "legacy draft", at: 10, writer: nil))
        try s.write(nilIdentityRecord(path, text: "writer one", at: 20, writer: "writer-1"))
        #expect(s.read(documentPath: path.standardizedFileURL.path)?.text == "writer one")
        #expect(s.foreignDrafts().map(\.record.text) == ["legacy draft"])
    }

    /// astra-829 (HK-47 ruling), GUARD: the same writer writing again and again with a nil identity replaces its own
    /// draft in place, so no further foreign files pile up (the one legacy draft is set aside once).
    @Test func theSameWriterWithNoIdentityDoesNotPileUpForeignFiles() throws {
        let path = dir.appendingPathComponent("gone.txt")
        let s = store()
        try s.write(nilIdentityRecord(path, text: "legacy draft", at: 10, writer: nil))
        for i in 1...5 { try s.write(nilIdentityRecord(path, text: "writer one, write \(i)", at: 20 + Double(i), writer: "writer-1")) }
        #expect(s.read(documentPath: path.standardizedFileURL.path)?.text == "writer one, write 5")
        #expect(s.foreignDrafts().map(\.record.text) == ["legacy draft"], "set aside once, then nothing piles up")
    }

    /// astra-829 (HK-47 ruling), RED: another writer's nil-identity draft is not overwritten in place either.
    @Test func aDifferentWriterWithNoIdentityDoesNotOverwriteInPlace() throws {
        let path = dir.appendingPathComponent("gone.txt")
        let s = store()
        try s.write(nilIdentityRecord(path, text: "writer one", at: 10, writer: "writer-1"))
        try s.write(nilIdentityRecord(path, text: "writer two", at: 20, writer: "writer-2"))
        #expect(s.read(documentPath: path.standardizedFileURL.path)?.text == "writer two")
        #expect(s.foreignDrafts().map(\.record.text) == ["writer one"])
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
