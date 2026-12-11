import Foundation
import Testing
@testable import CedricCore

/// astra-878: the iOS reopen-last-document path (settleAtReopen, pending(for:)) must apply the same rule as the
/// launch Restore (canRestore, astra-829): a draft with no file identity is offered only for a file that a
/// non-stale bookmark still leads to. Otherwise the draft is kept (Copy Text at the next launch), never offered
/// for whatever file now sits at its path.
@Suite final class RecoveryReopenGuardTests {
    private let dir: URL

    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("owl-reopen-guard-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: dir) }

    /// The ways a record can be without identity: no bookmark, or a bookmark whose file was replaced (stale).
    private enum Legacy: CaseIterable, CustomStringConvertible {
        case noBookmark, staleBookmark
        var description: String { self == .noBookmark ? "no bookmark" : "stale bookmark" }
    }

    private struct Fixture {
        let store: RecoveryStore
        let record: RecoveryRecord
        let url: URL
    }

    /// A legacy draft (no identity) for notes.txt, then a different file B at that path.
    private func fixture(_ how: Legacy) throws -> Fixture {
        let sub = dir.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let a = sub.appendingPathComponent("notes.txt")
        try Data("A text".utf8).write(to: a)
        let r = RecoveryRecord(documentPath: a.standardizedFileURL.path, displayName: "notes.txt",
                               bookmark: how == .staleBookmark ? try a.bookmarkData(options: .minimalBookmark) : nil,
                               savedAt: Date(timeIntervalSinceNow: 60), text: "A draft", encoding: .utf8,
                               lineEnding: .lf, fileIdentity: nil)
        let s = RecoveryStore(directory: sub.appendingPathComponent("rec"))
        try s.write(r)
        if how == .staleBookmark {
            try FileManager.default.removeItem(at: a)
            try Data("B text".utf8).write(to: a)
        }
        return Fixture(store: s, record: r, url: a)
    }

    private func modified(_ url: URL) throws -> Date? {
        try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    /// RED (reopen): no identity and no bookmark, or a stale bookmark: nothing restorable is offered, and the
    /// draft stays on disk.
    @Test func reopenOffersNoDraftWithoutIdentityOrAFreshBookmark() throws {
        for how in Legacy.allCases {
            let f = try fixture(how)
            let offered = f.store.settleAtReopen(for: f.url, documentModified: try modified(f.url), loadedText: "B text")
            #expect(offered == nil, "\(how): the reopen must not offer the draft for this file")
            #expect(f.store.read(documentPath: f.record.documentPath)?.text == "A draft", "\(how): the draft is kept")
        }
    }

    /// RED (pending(for:)): the same two cases.
    @Test func pendingForOffersNoDraftWithoutIdentityOrAFreshBookmark() throws {
        for how in Legacy.allCases {
            let f = try fixture(how)
            #expect(f.store.pending(for: f.url, documentModified: nil) == nil, "\(how)")
            #expect(f.store.read(documentPath: f.record.documentPath)?.text == "A draft", "\(how): the draft is kept")
        }
    }

    /// RED (fileMatch): neither case is `.same`; both are exactly `.unknown` (not `.different`: the bookmark,
    /// if any, still leads to this path).
    @Test func fileMatchIsNotSameWithoutIdentityOrAFreshBookmark() throws {
        for how in Legacy.allCases {
            let f = try fixture(how)
            #expect(f.record.fileMatch(for: f.url) == .unknown, "\(how)")
        }
    }

    /// Entry points, one assertion each of the same rule: the browser launch list (canRestore, and the record
    /// stays on `all()` so the launch scan offers Copy Text), the Restore callback (`resolve`, which is canRestore),
    /// and the reopen (settleAtReopen) all refuse the draft for the file at the path.
    @Test func everyRestoreEntryPointAppliesTheSameNoIdentityRule() throws {
        for how in Legacy.allCases {
            let f = try fixture(how)
            // Browser launch list.
            #expect(!f.record.canRestore(into: f.url), "\(how): launch Restore")
            #expect(f.store.all().map(\.text) == ["A draft"], "\(how): still listed at launch, for Copy Text")
            // Reopen.
            #expect(f.store.settleAtReopen(for: f.url, documentModified: nil, loadedText: "B text") == nil, "\(how): reopen")
            // Restore callback (ios/Owlink/SaveSafetyUI.swift resolve(_:) returns a URL only if canRestore).
            #expect(f.store.pending(for: f.url, documentModified: nil) == nil, "\(how): pending(for:)")
        }
    }

    /// GUARD: no identity but a fresh bookmark to the untouched file at its path: still offered at reopen.
    @Test func reopenStillOffersANoIdentityDraftForTheUntouchedFile() throws {
        let a = dir.appendingPathComponent("untouched.txt")
        try Data("A text".utf8).write(to: a)
        let r = RecoveryRecord(documentPath: a.standardizedFileURL.path, displayName: "untouched.txt",
                               bookmark: try a.bookmarkData(options: .minimalBookmark),
                               savedAt: Date(timeIntervalSinceNow: 60), text: "A draft", encoding: .utf8,
                               lineEnding: .lf, fileIdentity: nil)
        let s = RecoveryStore(directory: dir.appendingPathComponent("rec-untouched"))
        try s.write(r)
        #expect(r.canRestore(into: a))
        #expect(r.fileMatch(for: a) == .same)
        #expect(s.settleAtReopen(for: a, documentModified: try modified(a), loadedText: "A text")?.text == "A draft")
        #expect(s.pending(for: a, documentModified: nil)?.text == "A draft")
    }
}
