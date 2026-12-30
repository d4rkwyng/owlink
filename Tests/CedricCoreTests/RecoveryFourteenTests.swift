import Foundation
import Testing
@testable import CedricCore

/// Mac recovery batch 14 (astra-597, 595, 586, 594, 287, 588): the user's text is
/// always on disk in its own file or in a buffer attached to the right document.
/// FIX tests fail on the old behavior, GUARD tests pass on both.
@Suite struct RecoveryFourteenTests {
    private let fm = FileManager.default
    private let a = "/tmp/A.txt", b = "/tmp/B.txt"

    private func stamp(_ t: TimeInterval, size: Int = 10) -> DiskStamp {
        DiskStamp(modified: Date(timeIntervalSince1970: t), size: size)
    }
    private func clean() -> EditedState { EditedState(savedText: "text") }

    // MARK: astra-597: Keep What's in This Tab after the file was renamed away

    @Test func fixKeepAsksAgainWhenTheShownFileIsGone() {
        let s = stamp(100)
        #expect(KeepOverDisk.action(edited: clean(), shown: s, now: nil) == .askAgain)
    }

    @Test func guardKeepStillWritesWhenThereWasNoFileToShow() {
        // A sheet for a path with no stamp (never read or written): nothing to compare.
        #expect(KeepOverDisk.action(edited: clean(), shown: nil, now: nil) == .write(expecting: nil))
    }

    // MARK: astra-586 / 595: a tab with text the file does not hold is never clean, and saves a buffer

    @Test func fixAFailedReloadOfACleanTabMarksItUnsavedAndSchedulesTheBuffer() {
        let p = DiskLossGuard.afterFailedReload(isDirty: false)
        #expect(p.markUnsaved)
        #expect(p.schedulesSessionSave)
    }

    @Test func fixKeepMineSchedulesASessionSave() {
        let p = DiskLossGuard.afterKeepMine()
        #expect(p.markUnsaved)
        #expect(p.schedulesSessionSave)
    }

    @Test func guardAFailedReloadOfAnUnsavedTabKeepsItUnsaved() {
        #expect(DiskLossGuard.afterFailedReload(isDirty: true).markUnsaved)
    }

    @Test func guardAnUnsavedOrMissingTabStillNeedsABuffer() {
        #expect(SessionBufferPolicy.needsBuffer(isDirty: true, hasFile: true, isEmpty: false, fileMissing: false))
        #expect(SessionBufferPolicy.needsBuffer(isDirty: false, hasFile: true, isEmpty: false, fileMissing: true))
        #expect(!SessionBufferPolicy.needsBuffer(isDirty: false, hasFile: true, isEmpty: false, fileMissing: false))
    }

    // MARK: astra-594: Reopen Closed Tab with the file open elsewhere

    private func closedWithBuffer(_ store: SessionStore) throws -> SessionTab {
        var closed = SessionTab(path: a, hasBuffer: true)
        closed.closed = Date()
        try store.writeBuffer(closed.id, text: "draft", open: false)
        try store.save(Session(windows: [], closedTabs: [closed]))
        return closed
    }

    @Test func fixADetachedReopenReplaysWithoutTheClosedEntrysPath() throws {
        let dir = tempDir()
        defer { try? fm.removeItem(at: dir) }
        let first = SessionStore(directory: dir)
        let closed = try closedWithBuffer(first)
        // The file was open in another tab: the draft came back untitled; the app dies before a commit.
        try first.noteReopened(closed.id, detached: true)

        let relaunch = SessionStore(directory: dir)
        guard case .session(let s, _) = relaunch.loadForLaunch() else { Issue.record("a readable session"); return }
        let back = s.allTabs.first { $0.id == closed.id }
        #expect(back != nil)
        #expect(back?.path == nil)
        #expect(back?.hasBuffer == true)
        #expect(relaunch.readBuffer(closed.id) == "draft")
    }

    @Test func guardAnOrdinaryReopenReplaysOnItsOwnPath() throws {
        let dir = tempDir()
        defer { try? fm.removeItem(at: dir) }
        let first = SessionStore(directory: dir)
        let closed = try closedWithBuffer(first)
        try first.noteReopened(closed.id)

        let relaunch = SessionStore(directory: dir)
        guard case .session(let s, _) = relaunch.loadForLaunch() else { Issue.record("a readable session"); return }
        #expect(s.allTabs.first { $0.id == closed.id }?.path == a)
        #expect(relaunch.readBuffer(closed.id) == "draft")
    }

    // MARK: astra-287: Reopen Closed Tab on a temporarily missing buffer

    @Test func fixAMissingBufferIsHeldAndTheEntryKept() {
        guard case .holdAndKeepEntry = ClosedTabRestore.action(forBufferRead: .missing) else {
            Issue.record("a missing buffer must be held with its entry kept"); return
        }
    }

    @Test func guardAReadableBufferReopensAndAnUnreadableOneIsHeld() {
        #expect(ClosedTabRestore.action(forBufferRead: .text("x")) == .reopen("x"))
        #expect(ClosedTabRestore.action(forBufferRead: .unreadable("denied")) == .holdAndKeepEntry(why: "denied"))
    }

    @Test func guardAHeldBufferComesBackAndSurvivesAPrune() throws {
        let dir = tempDir()
        defer { try? fm.removeItem(at: dir) }
        let store = SessionStore(directory: dir)
        let closed = try closedWithBuffer(store)
        let url = store.bufferURL(closed.id)
        let moved = dir.appendingPathComponent("moved-aside")
        try fm.moveItem(at: url, to: moved)
        store.holdBuffer(closed.id)
        try fm.moveItem(at: moved, to: url)
        store.pruneBuffers(keeping: [])
        #expect(store.readBuffer(closed.id) == "draft")
    }

    // MARK: astra-588: a failed buffer write must not leave the Save As path journaled

    /// Makes the buffer's rename fail: a non-empty folder stands where the file goes.
    private func blockBuffer(_ store: SessionStore, _ id: UUID) throws -> () throws -> Void {
        let url = store.bufferURL(id)
        let saved = url.deletingLastPathComponent().appendingPathComponent("old-buffer-copy")
        try fm.moveItem(at: url, to: saved)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: url.appendingPathComponent("x"))
        return {
            try self.fm.removeItem(at: url)
            try self.fm.moveItem(at: saved, to: url)
        }
    }

    @Test func fixAFailedSaveAsBufferWriteDoesNotAttachTheOldBufferToTheCopy() throws {
        let dir = tempDir()
        defer { try? fm.removeItem(at: dir) }
        let first = SessionStore(directory: dir)
        let tab = SessionTab(path: a, hasBuffer: true)
        try first.writeBuffer(tab.id, text: "A's draft", path: a)
        try first.save(Session(windows: [SessionWindow(tabs: [tab])]))
        let restore = try blockBuffer(first, tab.id)
        // Save As B.txt: the journal is written first, then the buffer write fails.
        #expect(throws: (any Error).self) { try first.writeBuffer(tab.id, text: "B's text", path: b) }
        try restore()

        let relaunch = SessionStore(directory: dir)
        guard case .session(let s, _) = relaunch.loadForLaunch() else { Issue.record("a readable session"); return }
        #expect(s.allTabs.first { $0.id == tab.id }?.path == a)
        #expect(relaunch.readBuffer(tab.id) == "A's draft")
    }

    /// hunt30-12: the app goes after the journal names the copy and before its text is written.
    @Test(arguments: [false, true]) func fixACrashBeforeTheBufferIsWrittenKeepsTheOlderDraftOnItsFile(savedAsBefore: Bool) throws {
        let dir = tempDir()
        defer { try? fm.removeItem(at: dir) }
        let first = SessionStore(directory: dir)
        let tab = SessionTab(path: a, hasBuffer: true)
        try first.writeBuffer(tab.id, text: "A's draft", path: a)
        try first.save(Session(windows: [SessionWindow(tabs: [tab])]))
        let earlier = "/tmp/earlier.txt"
        if savedAsBefore { try first.writeBuffer(tab.id, text: "Earlier draft", path: earlier) }
        first.stopBeforeBuffer = true
        #expect(throws: (any Error).self) { try first.writeBuffer(tab.id, text: "B's text", path: b) }

        // A second crash before the next commit changes nothing.
        for _ in 0..<2 {
            let relaunch = SessionStore(directory: dir)
            guard case .session(let s, _) = relaunch.loadForLaunch() else { Issue.record("a readable session"); return }
            #expect(s.allTabs.first { $0.id == tab.id }?.path == (savedAsBefore ? earlier : a))
            #expect(relaunch.readBuffer(tab.id) == (savedAsBefore ? "Earlier draft" : "A's draft"))
            try relaunch.writeBuffer(UUID(), text: "another tab")
        }
    }

    /// hunt30-13: a damaged draft is held as it is, never shown with replacement characters and saved over.
    @Test func fixADamagedBufferIsUnreadable() throws {
        let dir = tempDir()
        defer { try? fm.removeItem(at: dir) }
        let store = SessionStore(directory: dir)
        let id = UUID()
        try store.writeBuffer(id, text: "caf\u{E9}, e\u{301} \u{FFFD} \u{FEFF}")
        #expect(store.readBufferResult(id) == .text("caf\u{E9}, e\u{301} \u{FFFD} \u{FEFF}"))
        try Data([0x61, 0xE9, 0x62]).write(to: store.bufferURL(id))
        guard case .unreadable = store.readBufferResult(id) else { Issue.record("a damaged draft was read"); return }
        #expect(store.readBuffer(id) == nil)
    }

    /// astra-615: the journal's correction fails too. The next write of any tab puts it right.
    @Test func fixTheNextWriteCorrectsAPathLeftByTwoFailedWrites() throws {
        let dir = tempDir()
        defer { try? fm.removeItem(at: dir) }
        let first = SessionStore(directory: dir)
        let tab = SessionTab(path: a, hasBuffer: true), other = UUID()
        try first.writeBuffer(tab.id, text: "A's draft", path: a)
        try first.save(Session(windows: [SessionWindow(tabs: [tab])]))
        try first.writeBuffer(other, text: "other")
        let restore = try blockBuffer(first, tab.id)
        first.failUnjournal = true
        #expect(throws: (any Error).self) { try first.writeBuffer(tab.id, text: "B's text", path: b) }
        first.failUnjournal = false
        try restore()
        try first.writeBuffer(other, text: "other, typed on")

        let relaunch = SessionStore(directory: dir)
        guard case .session(let s, _) = relaunch.loadForLaunch() else { Issue.record("a readable session"); return }
        #expect(s.allTabs.first { $0.id == tab.id }?.path == a)
        #expect(relaunch.readBuffer(tab.id) == "A's draft")
        #expect(relaunch.readBuffer(other) == "other, typed on")
    }

    @Test func guardASuccessfulSaveAsBufferWriteFollowsTheCopy() throws {
        let dir = tempDir()
        defer { try? fm.removeItem(at: dir) }
        let first = SessionStore(directory: dir)
        let tab = SessionTab(path: a, hasBuffer: true)
        try first.writeBuffer(tab.id, text: "A's draft", path: a)
        try first.save(Session(windows: [SessionWindow(tabs: [tab])]))
        try first.writeBuffer(tab.id, text: "B's text", path: b)

        let relaunch = SessionStore(directory: dir)
        guard case .session(let s, _) = relaunch.loadForLaunch() else { Issue.record("a readable session"); return }
        #expect(s.allTabs.first { $0.id == tab.id }?.path == b)
        #expect(relaunch.readBuffer(tab.id) == "B's text")
    }
}

/// astra-614: "Remove from Reopen list" on a held closed tab's notice.
@Suite struct RemoveHeldEntryTests {
    private let fm = FileManager.default

    @Test func fixRemovingAnEntryDropsOnlyItAndTouchesNoFile() throws {
        let dir = tempDir()
        defer { try? fm.removeItem(at: dir) }
        let store = SessionStore(directory: dir)
        var held = SessionTab(path: "/tmp/A.txt", hasBuffer: true)
        held.closed = Date()
        var other = SessionTab(path: "/tmp/B.txt", hasBuffer: true)
        other.closed = Date()
        try store.writeBuffer(held.id, text: "draft", open: false)
        store.holdBuffer(held.id)

        let r = ClosedTabRestore.removeEntry(held.id, from: [held, other])
        #expect(r.remaining.map(\.id) == [other.id])
        #expect(!r.deletesBufferFile)
        // A buffer file at that path is untouched, and pruning keeps it while held.
        store.pruneBuffers(keeping: Set(r.remaining.map(\.id)))
        #expect(store.readBuffer(held.id) == "draft")
    }

    @Test func guardWithoutTheActionTheEntryStays() {
        var held = SessionTab(path: "/tmp/A.txt", hasBuffer: true)
        held.closed = Date()
        // A different id (or no action at all): the list is as it was.
        let r = ClosedTabRestore.removeEntry(UUID(), from: [held])
        #expect(r.remaining.map(\.id) == [held.id])
        #expect(!r.deletesBufferFile)
    }
}
