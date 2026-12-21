import Foundation
import Testing
@testable import CedricCore

/// An unsaved tab from a session saved before 0.7.5, whose stamp has no
/// change time: ⌘S asks if the file was touched after the session was
/// saved (or the tab closed), and says nothing if it wasn't.
@Suite(.timeLimit(.minutes(2))) struct RestoredStampTests {
    private func scratch(_ body: (URL) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("restored-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try body(dir)
    }

    /// Writes `text` over the file in place and puts its date back.
    private func editKeepingDate(_ url: URL, _ text: String) {
        var before = stat()
        #expect(stat(url.path, &before) == 0)
        let fd = open(url.path, O_WRONLY | O_CLOEXEC), bytes = Array(text.utf8)
        #expect(fd >= 0 && pwrite(fd, bytes, bytes.count, 0) == bytes.count)
        close(fd)
        var times = [before.st_atimespec, before.st_mtimespec]
        #expect(utimensat(AT_FDCWD, url.path, &times, 0) == 0)
    }

    private func tag(_ url: URL) { #expect(setxattr(url.path, "org.owlink.test", "v", 1, 0, 0) == 0) }

    /// The tab as 0.7.4 saved it: no change time, no digest.
    private func oldTab(_ url: URL, digest: Data? = nil) throws -> SessionTab {
        let s = try #require(DiskStamp.of(url))
        return SessionTab(path: url.path, hasBuffer: true, fileModified: s.modified, fileSize: s.size, fileID: s.identity, fileDigest: digest)
    }

    /// What the app does with a saved tab: AppDelegate.restoreTab, reopenClosedTab.
    private func stamp(_ t: SessionTab, _ url: URL) -> DiskStamp {
        DiskStamp.restored(t.diskStamp, for: url, knownAt: t.fileKnownAt ?? t.closed)
    }

    private func status(_ known: DiskStamp, _ url: URL) -> DiskStamp.Status { DiskCheck.run(known: known, at: url, for: .save).status }

    /// Saves `session` in `dir`, runs `then`, and loads it as a launch does.
    private func relaunched(_ session: Session, in dir: URL, _ then: () throws -> Void = {}) throws -> Session {
        try SessionStore(directory: dir).save(session)
        try then()
        guard case .session(let s, _) = SessionStore(directory: dir).loadForLaunch() else { throw CocoaError(.fileReadCorruptFile) }
        return s
    }

    private func note(_ dir: URL) throws -> (url: URL, session: URL) {
        let url = dir.appendingPathComponent("note.txt")
        try Data("mine\n".utf8).write(to: url)
        return (url, dir.appendingPathComponent("session"))
    }

    @Test func aFileTouchedAfterTheSessionWasSavedIsAskedAbout_FIXR2() throws {
        try scratch { dir in
            let (url, store) = try note(dir)
            let s = try relaunched(Session(windows: [SessionWindow(tabs: [oldTab(url)])]), in: store) { editKeepingDate(url, "them\n") }
            let known = stamp(try #require(s.allTabs.first), url)
            #expect(status(known, url) == .changed)
            // The writer by itself refuses too.
            #expect(throws: (any Error).self) { try DocumentWrite.write(Data("edit\n".utf8), to: url, expecting: known) }
            #expect(try Data(contentsOf: url) == Data("them\n".utf8))
        }
    }

    @Test func anUntouchedFileIsNotAskedAbout_GUARDR2() throws {
        try scratch { dir in
            let (url, store) = try note(dir)
            let s = try relaunched(Session(windows: [SessionWindow(tabs: [oldTab(url)])]), in: store)
            let known = stamp(try #require(s.allTabs.first), url)
            #expect(status(known, url) == .same)
            _ = try DocumentWrite.write(Data("edit\n".utf8), to: url, expecting: known)
            #expect(try Data(contentsOf: url) == Data("edit\n".utf8))
        }
    }

    /// Its change time is taken over, so an edit after the launch is seen.
    @Test func anEditAfterTheLaunchIsAskedAbout_FIXR2() throws {
        try scratch { dir in
            let (url, store) = try note(dir)
            let s = try relaunched(Session(windows: [SessionWindow(tabs: [oldTab(url)])]), in: store)
            let known = stamp(try #require(s.allTabs.first), url)
            #expect(known.changeTime == DiskStamp.of(url)?.changeTime)
            editKeepingDate(url, "them\n")
            #expect(status(known, url) == .changed)
        }
    }

    @Test func withNoUsableTimeItAsks_FIXR2() throws {
        try scratch { dir in
            let (url, _) = try note(dir)
            let old = try oldTab(url).diskStamp
            #expect(status(DiskStamp.restored(old, for: url, knownAt: nil), url) == .changed)
            #expect(status(DiskStamp.restored(old, for: url, knownAt: Date() + 3600), url) == .changed, "a clock that was wrong")
            #expect(status(DiskStamp.restored(old, for: url, knownAt: Date()), url) == .same)
        }
    }

    /// With the bytes' digest there is something to compare: a tag asks nothing.
    @Test func aDigestDecidesWhenThereIsOne_FIXR2() throws {
        try scratch { dir in
            let (url, store) = try note(dir)
            let tab = try oldTab(url, digest: ContentHasher.digest(of: Data("mine\n".utf8)))
            let s = try relaunched(Session(windows: [SessionWindow(tabs: [tab])]), in: store) { tag(url) }
            let known = stamp(try #require(s.allTabs.first), url)
            #expect(status(known, url) == .same)
            editKeepingDate(url, "them\n")
            #expect(status(known, url) == .changed)
        }
    }

    /// A closed tab, or one not rebuilt yet, is saved again by this version:
    /// the time stays the older session's, not the new file's.
    @Test func theTimeSurvivesAnotherSave_FIXR2() throws {
        try scratch { dir in
            let (url, store) = try note(dir)
            var closed = try oldTab(url)
            closed.closed = Date()
            let first = try relaunched(Session(windows: [SessionWindow(tabs: [oldTab(url)])], closedTabs: [closed]), in: store)
            editKeepingDate(url, "them\n")
            let again = try relaunched(first, in: store)
            #expect(again.allTabs.first?.fileKnownAt != nil && again.allTabs.first?.fileKnownAt == first.allTabs.first?.fileKnownAt)
            for t in again.allTabs + (again.closedTabs ?? []) { #expect(status(stamp(t, url), url) == .changed) }
        }
    }

    /// Not there at launch (an ejected disk): asked about once it is back.
    @Test func aFileMissingAtLaunchIsAskedAboutWhenItIsBack_FIXR2() throws {
        try scratch { dir in
            let (url, _) = try note(dir)
            let away = dir.appendingPathComponent("away.txt"), old = try oldTab(url).diskStamp
            try FileManager.default.moveItem(at: url, to: away)
            let known = DiskStamp.restored(old, for: url, knownAt: Date())
            #expect(status(known, url) == .missing)
            try FileManager.default.moveItem(at: away, to: url)
            #expect(status(known, url) == .changed)
        }
    }

    /// Where the change time can't be relied on, an untouched file is silent as before.
    @Test func anUntouchedFileOnAnotherVolumeIsNotAskedAbout_GUARDR2() throws {
        try scratch { dir in
            let (url, _) = try note(dir)
            let known = DiskStamp.restored(try oldTab(url).diskStamp, for: url, knownAt: Date(), trustsChangeTime: false)
            #expect(DiskCheck.run(known: known, at: url, for: .save, trustsChangeTime: false).status == .same)
        }
    }

    /// Tabs that need no time get none, so nothing else in a session moves.
    @Test func onlyAStampWithoutAChangeTimeGetsATime_GUARDR2() throws {
        try scratch { dir in
            let (url, store) = try note(dir)
            let now = try #require(DiskStamp.of(url))
            let new = SessionTab(path: url.path, hasBuffer: true, fileModified: now.modified, fileSize: now.size, fileID: now.identity, fileChangeTime: now.changeTime)
            let s = try relaunched(Session(windows: [SessionWindow(tabs: [new, SessionTab(untitledName: "Untitled", hasBuffer: true)])]), in: store)
            #expect(s.allTabs.count == 2 && s.allTabs.allSatisfy { $0.fileKnownAt == nil })
            #expect(stamp(new, url).isExactly(new.diskStamp))
        }
    }

    // MARK: The second review

    /// A link pointed at another file when the tab is restored: that file's
    /// change time says nothing about the one the tab was read from.
    @Test func aLinkPointedElsewhereAtLaunchIsAskedAbout_FIXS2A() throws {
        try scratch { dir in
            let a = dir.appendingPathComponent("a.txt"), b = dir.appendingPathComponent("b.txt"), link = dir.appendingPathComponent("link.txt")
            try Data("other file\n".utf8).write(to: b)
            try Data("mine\n".utf8).write(to: a)
            func point(at target: URL) throws {
                try? FileManager.default.removeItem(at: link)
                try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
            }
            try point(at: a)
            let old = try oldTab(link).diskStamp, savedAt = Date()
            editKeepingDate(a, "them\n")
            try point(at: b)
            for trusted in [false, true] {
                let known = DiskStamp.restored(old, for: link, knownAt: savedAt, trustsChangeTime: trusted)
                #expect(known.changeTime == .unknown)
                try point(at: a)
                #expect(status(known, link) == .changed)
                try point(at: b)
            }
        }
    }

    /// A closing date still to come is settled at launch, for good: once it
    /// has passed it says nothing about edits made before.
    @Test func aClosingDateStillToComeIsSettledAtLaunch_FIXS2B() throws {
        try scratch { dir in
            let (url, store) = try note(dir)
            var closed = try oldTab(url)
            closed.closed = Date() + 3600
            let s = try relaunched(Session(windows: [], closedTabs: [closed]), in: store)
            let t = try #require(s.closedTabs?.first)
            #expect(t.fileChangeTime == .unknown)
            editKeepingDate(url, "them\n")
            let known = DiskStamp.restored(t.diskStamp, for: url, knownAt: t.fileKnownAt ?? t.closed, now: Date() + 7200)
            #expect(status(known, url) == .changed)
            // And it is saved that way.
            #expect(try relaunched(s, in: store).closedTabs?.first?.fileChangeTime == .unknown)
        }
    }

    /// The first edit of a clean tab, journaled, then a crash before the
    /// session that names it: the file nobody touched isn't asked about.
    @Test func aFirstEditBroughtBackByTheJournalAsksNothing_FIXS4A() throws {
        try scratch { dir in
            let (url, folder) = try note(dir)
            var tab = try oldTab(url)
            tab.hasBuffer = false
            let store = SessionStore(directory: folder)
            try store.save(Session(windows: [SessionWindow(tabs: [tab])]))
            try store.writeBuffer(tab.id, text: "my edit\n", path: url.path)
            guard case .session(let s, _) = SessionStore(directory: folder).loadForLaunch() else { throw CocoaError(.fileReadCorruptFile) }
            let t = try #require(s.allTabs.first)
            #expect(t.hasBuffer)
            #expect(status(stamp(t, url), url) == .same)
            editKeepingDate(url, "them\n")
            #expect(status(stamp(t, url), url) == .changed)
        }
    }

    @Test func wiredInTheApp_FIXR2() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for file in ["AppDelegate.swift", "ClosedTabs.swift"] {
            let s = try String(contentsOf: root.appendingPathComponent("Sources/CedricApp/\(file)"), encoding: .utf8)
            #expect(s.contains("DiskStamp.restored(st.diskStamp, for: $0, knownAt: st.fileKnownAt ?? st.closed)"))
        }
    }
}
