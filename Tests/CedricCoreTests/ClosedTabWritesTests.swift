import Foundation
import Testing
@testable import CedricCore

/// astra-520: a closed-tab "Save Now" notice acts only on the tab it was made for.
/// astra-521: closing a Saved-As tab journals the copy's path with its buffer.
/// FIX tests fail on the old behavior, GUARD tests pass on both.
@Suite struct ClosedTabWritesTests {
    private let fm = FileManager.default
    private let a = "/tmp/A.txt", b = "/tmp/B.txt"

    // MARK: astra-520, the notice

    @Test func fixANoticeRefusesATabThatKeptTheIdButSavedAsAnotherFile() {
        let id = UUID(), token = UUID()
        let notice = ClosedNoticeBinding(tabID: id, path: a, token: token)
        // A was reopened (same id), then Save As B.txt: the open tab is B now.
        let t = ClosedNoticeRules.target(for: notice, currentToken: token, open: [(id: id, path: b)], closed: [])
        #expect(t == .refuse)
    }

    @Test func fixANoticeFromAnEarlierCloseOfTheSameTabIsRefused() {
        let id = UUID(), old = UUID(), now = UUID()
        let notice = ClosedNoticeBinding(tabID: id, path: a, token: old)
        #expect(ClosedNoticeRules.target(for: notice, currentToken: now, open: [(id: id, path: a)], closed: []) == .refuse)
        #expect(ClosedNoticeRules.target(for: notice, currentToken: now, open: [], closed: [(id: id, path: a)]) == .refuse)
    }

    @Test func fixANoticeNeverReopensAClosedEntryOnAnotherFile() {
        let id = UUID(), token = UUID()
        let notice = ClosedNoticeBinding(tabID: id, path: a, token: token)
        #expect(ClosedNoticeRules.target(for: notice, currentToken: token, open: [], closed: [(id: id, path: b)]) == .refuse)
    }

    @Test func guardSaveNowOnAClosedTabReopensAndSavesIt() {
        let id = UUID(), token = UUID()
        let notice = ClosedNoticeBinding(tabID: id, path: a, token: token)
        let other = UUID()
        let t = ClosedNoticeRules.target(for: notice, currentToken: token, open: [(id: other, path: b)], closed: [(id: id, path: a)])
        #expect(t == .reopenClosedAndSave)
    }

    @Test func guardSaveNowOnATabReopenedWithoutSaveAsSavesThatTab() {
        let id = UUID(), token = UUID(), other = UUID()
        let notice = ClosedNoticeBinding(tabID: id, path: a, token: token)
        let t = ClosedNoticeRules.target(for: notice, currentToken: token,
                                         open: [(id: other, path: b), (id: id, path: "/tmp/../tmp/A.txt")], closed: [])
        #expect(t == .saveOpenTab(index: 1))
    }

    @Test func guardSaveNowWithNothingLeftDoesNothing() {
        let id = UUID(), token = UUID()
        let notice = ClosedNoticeBinding(tabID: id, path: a, token: token)
        #expect(ClosedNoticeRules.target(for: notice, currentToken: token, open: [], closed: []) == .refuse)
    }

    // MARK: astra-521, the closing write

    @Test func fixClosingASavedAsTabRecoversTheCopyOnTheCopysPath() throws {
        let dir = tempDir()
        defer { try? fm.removeItem(at: dir) }
        let first = SessionStore(directory: dir)
        let tab = SessionTab(path: a, hasBuffer: true)
        try first.writeBuffer(tab.id, text: "original, unsaved", path: a)
        try first.save(Session(windows: [SessionWindow(tabs: [tab])]))
        // Save As B.txt, edit, close (the close's write), then the commit fails and the app dies.
        try first.writeClosingBuffer(tab.id, text: "COPY ONLY", filePath: b)

        let relaunch = SessionStore(directory: dir)
        guard case .session(let s, _) = relaunch.loadForLaunch() else { Issue.record("a readable session"); return }
        #expect(s.allTabs.first { $0.id == tab.id }?.path == b)
    }

    /// astra-530: the close itself couldn't write the text, a later session
    /// save did, and then its commit failed.
    @Test func fixAClosedTabsLateWriteRecoversOnTheCopysPath() throws {
        let dir = tempDir()
        defer { try? fm.removeItem(at: dir) }
        let first = SessionStore(directory: dir)
        let tab = SessionTab(path: a, hasBuffer: true)
        try first.writeBuffer(tab.id, text: "original, unsaved", path: a)
        try first.save(Session(windows: [SessionWindow(tabs: [tab])]))
        var closed = tab
        closed.path = b
        try first.writeClosedBuffer(closed, text: "COPY ONLY", sequence: 1)

        let relaunch = SessionStore(directory: dir)
        guard case .session(let s, _) = relaunch.loadForLaunch() else { Issue.record("a readable session"); return }
        #expect(relaunch.readBuffer(tab.id) == "COPY ONLY")
        #expect(s.allTabs.first { $0.id == tab.id }?.path == b, "the copy's text is not put on the original")
    }

    /// GUARD: a closed tab still on its own file, and one that never had a file.
    @Test func guardAClosedTabsLateWriteKeepsItsOwnFile() throws {
        for path in [a, nil] as [String?] {
            let dir = tempDir()
            defer { try? fm.removeItem(at: dir) }
            let first = SessionStore(directory: dir)
            let tab = SessionTab(path: path, hasBuffer: true)
            try first.writeBuffer(tab.id, text: "before", path: path)
            try first.save(Session(windows: [SessionWindow(tabs: [tab])]))
            try first.writeClosedBuffer(tab, text: "after", sequence: 1)

            let relaunch = SessionStore(directory: dir)
            guard case .session(let s, _) = relaunch.loadForLaunch() else { Issue.record("a readable session"); return }
            #expect(relaunch.readBuffer(tab.id) == "after")
            #expect(s.allTabs.first { $0.id == tab.id }?.path == path)
        }
    }

    @Test func fixTheCopysTextIsNeverOnTheOriginalsTab() throws {
        let dir = tempDir()
        defer { try? fm.removeItem(at: dir) }
        let first = SessionStore(directory: dir)
        let tab = SessionTab(path: a, hasBuffer: false)
        try first.save(Session(windows: [SessionWindow(tabs: [tab])]))
        try first.writeClosingBuffer(tab.id, text: "COPY ONLY", filePath: b)

        let relaunch = SessionStore(directory: dir)
        guard case .session(let s, _) = relaunch.loadForLaunch() else { Issue.record("a readable session"); return }
        for t in s.allTabs where t.path == a && t.hasBuffer { #expect(relaunch.readBuffer(t.id) != "COPY ONLY") }
        #expect(s.allTabs.first?.hasBuffer == true)
    }

    @Test func guardClosingATabOnItsOwnFileKeepsItsPathAndText() throws {
        let dir = tempDir()
        defer { try? fm.removeItem(at: dir) }
        let first = SessionStore(directory: dir)
        let tab = SessionTab(path: a, hasBuffer: false)
        try first.save(Session(windows: [SessionWindow(tabs: [tab])]))
        try first.writeClosingBuffer(tab.id, text: "edited", filePath: a)

        let relaunch = SessionStore(directory: dir)
        guard case .session(let s, _) = relaunch.loadForLaunch() else { Issue.record("a readable session"); return }
        let t = s.allTabs.first { $0.id == tab.id }
        #expect(t?.path == a)
        #expect(t?.hasBuffer == true)
        #expect(relaunch.readBuffer(tab.id) == "edited")
    }

    @Test func guardClosingAnUntitledTabWithTextStillComesBack() throws {
        let dir = tempDir()
        defer { try? fm.removeItem(at: dir) }
        let first = SessionStore(directory: dir)
        let id = UUID()
        try first.writeClosingBuffer(id, text: "scratch", filePath: nil)
        guard case .session(_, let recovered) = SessionStore(directory: dir).loadForLaunch() else {
            // No session committed yet: the buffer alone is what is on disk.
            #expect(SessionStore(directory: dir).readBuffer(id) == "scratch"); return
        }
        #expect(recovered == [id])
    }

    // MARK: quit's Save As on a closed tab

    @Test func fixQuitSaveAsRefusesATabThatKeptTheIdOnAnotherFile() {
        let id = UUID()
        // The closed entry named A.txt when chosen; the id is open now on B.txt.
        #expect(ClosedNoticeRules.quitTarget(id: id, path: a, open: [(id: id, path: b)], closed: []) == .refuse)
        #expect(ClosedNoticeRules.quitTarget(id: id, path: a, open: [], closed: [(id: id, path: b)]) == .refuse)
        #expect(ClosedNoticeRules.quitTarget(id: id, path: nil, open: [(id: id, path: b)], closed: []) == .refuse)
    }

    @Test func guardQuitSaveAsOfAClosedTabStillReopensIt() {
        let id = UUID(), other = UUID()
        #expect(ClosedNoticeRules.quitTarget(id: id, path: a, open: [(id: other, path: b)], closed: [(id: id, path: a)]) == .reopenClosedAndSave)
        #expect(ClosedNoticeRules.quitTarget(id: id, path: nil, open: [], closed: [(id: id, path: nil)]) == .reopenClosedAndSave)
    }

    @Test func guardQuitSaveAsOfATabReopenedOnTheSameFileSavesThatTab() {
        let id = UUID()
        #expect(ClosedNoticeRules.quitTarget(id: id, path: a, open: [(id: id, path: a)], closed: []) == .saveOpenTab(index: 0))
    }

    // MARK: astra-521 end to end: Save As, close, the commit fails, relaunch

    @Test func fixAClosedSavedAsTabAfterAFailedCommitDoesNotAttachToTheOriginal() throws {
        let dir = tempDir()
        defer { try? fm.removeItem(at: dir) }
        let first = SessionStore(directory: dir)
        // original.txt is open with an unsaved buffer, committed.
        let tab = SessionTab(path: a, hasBuffer: true)
        try first.writeBuffer(tab.id, text: "original, unsaved", path: a)
        try first.save(Session(windows: [SessionWindow(tabs: [tab])]))
        // Save As copy.txt, an edit, then close at once: the close's write. The
        // commit that would list it closed under copy.txt never lands.
        try first.writeClosingBuffer(tab.id, text: "COPY ONLY", filePath: b)

        let relaunch = SessionStore(directory: dir)
        guard case .session(let s, _) = relaunch.loadForLaunch() else { Issue.record("a readable session"); return }
        for t in s.allTabs + (s.closedTabs ?? []) where t.id == tab.id {
            #expect(t.path == b)
            if t.path == a { #expect(relaunch.readBuffer(t.id) != "COPY ONLY") }
        }
        #expect(relaunch.readBuffer(tab.id) == "COPY ONLY")
    }

    @Test func fixAReopenedClosedTabSavedAsThenClosedAfterAFailedCommitFollowsTheCopy() throws {
        let dir = tempDir()
        defer { try? fm.removeItem(at: dir) }
        let first = SessionStore(directory: dir)
        // original.txt was closed with unsaved text and that is committed (closed list, buffer).
        var closed = SessionTab(path: a, hasBuffer: true)
        closed.closed = Date()
        try first.writeBuffer(closed.id, text: "original, unsaved")
        try first.save(Session(windows: [], closedTabs: [closed]))
        // Reopened (journaled), Save As copy.txt, edited, closed again; the commit never lands.
        try first.noteReopened(closed.id)
        try first.writeClosingBuffer(closed.id, text: "COPY ONLY", filePath: b)

        let relaunch = SessionStore(directory: dir)
        guard case .session(let s, _) = relaunch.loadForLaunch() else { Issue.record("a readable session"); return }
        let back = s.allTabs.first { $0.id == closed.id }
        #expect(back?.path == b)
        #expect(relaunch.readBuffer(closed.id) == "COPY ONLY")
    }

    @Test func guardAReopenedClosedTabClosedAgainOnItsOwnFileKeepsItsPath() throws {
        let dir = tempDir()
        defer { try? fm.removeItem(at: dir) }
        let first = SessionStore(directory: dir)
        var closed = SessionTab(path: a, hasBuffer: true)
        closed.closed = Date()
        try first.writeBuffer(closed.id, text: "original, unsaved")
        try first.save(Session(windows: [], closedTabs: [closed]))
        try first.noteReopened(closed.id)
        try first.writeClosingBuffer(closed.id, text: "more edits", filePath: a)

        let relaunch = SessionStore(directory: dir)
        guard case .session(let s, _) = relaunch.loadForLaunch() else { Issue.record("a readable session"); return }
        #expect(s.allTabs.first { $0.id == closed.id }?.path == a)
        #expect(relaunch.readBuffer(closed.id) == "more edits")
    }
}
