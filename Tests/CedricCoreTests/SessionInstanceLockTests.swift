import Foundation
import Testing
import Darwin
@testable import CedricCore

/// astra-286: two Owlink copies and the session folder.
#if os(macOS)
@Suite(.offPool) struct SessionInstanceLockTests {
    func tempDir() -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("inst-\(UUID().uuidString)/Cedric/Session", isDirectory: true)
        try! FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    /// Another process holding the lock on `dir`, until it is killed.
    func holder(of dir: URL) -> Process {
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        p.arguments = ["-c", "import fcntl,sys,time\nf=open(sys.argv[1],'a')\nfcntl.flock(f, fcntl.LOCK_EX)\nprint('locked', flush=True)\ntime.sleep(60)",
                       dir.appendingPathComponent(SessionInstanceLock.lockFileName).path]
        let pipe = Pipe()
        p.standardOutput = pipe
        try! p.run()
        _ = pipe.fileHandleForReading.availableData
        return p
    }

    @Test func secondCopyCannotLockAFolderAnotherProcessHolds() {
        let dir = tempDir()
        let other = holder(of: dir)
        defer { other.terminate() }
        let lock = SessionInstanceLock()
        #expect(!lock.tryLock(directory: dir))
        #expect(!lock.isHeld)
    }

    @Test func lockIsFreeOnceTheOtherProcessIsGone() {
        let dir = tempDir()
        let other = holder(of: dir)
        other.terminate()
        other.waitUntilExit()
        let lock = SessionInstanceLock()
        #expect(lock.tryLock(directory: dir))
        #expect(lock.isHeld)
    }

    @Test func secondaryFoldersSitBesideTheMainOne() {
        let main = URL(fileURLWithPath: "/tmp/x/Cedric/Session", isDirectory: true)
        let own = SessionInstanceLock.newSecondaryDirectory(for: main)
        #expect(own.deletingLastPathComponent().path == "/tmp/x/Cedric/Session.instances")
        #expect(SessionInstanceLock.newSecondaryDirectory(for: main) != own)
    }

    @Test func leftSecondCopySessionIsMovedOverAndItsWindowsClaimed() throws {
        let main = tempDir()
        let second = SessionInstanceLock.newSecondaryDirectory(for: main)
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
        let draft = UUID(), unlisted = UUID()
        try "second copy draft".write(to: second.appendingPathComponent("\(draft.uuidString).txt"), atomically: true, encoding: .utf8)
        try "written, not committed".write(to: second.appendingPathComponent("\(unlisted.uuidString).txt"), atomically: true, encoding: .utf8)
        let session = Session(windows: [SessionWindow(tabs: [SessionTab(id: draft, untitledName: "Untitled", hasBuffer: true)])])
        try JSONEncoder().encode(session).write(to: second.appendingPathComponent("session.json"))

        let store = SessionStore(directory: main)
        let claimed = SessionInstanceLock.claimLeftSessions(into: store)
        #expect(claimed.count == 1)
        #expect(claimed.first?.windows.first?.tabs.first?.id == draft)
        #expect(claimed.first?.unlisted == [unlisted])
        #expect(store.readBuffer(draft) == "second copy draft")
        #expect(store.readBuffer(unlisted) == "written, not committed")
        #expect(!FileManager.default.fileExists(atPath: second.path))
        // Journaled: a crash before the next commit still brings them back.
        switch store.loadForLaunch() {
        case .session(_, let recovered): #expect(Set(recovered).isSuperset(of: [draft, unlisted]))
        case .recover(_, let buffers): #expect(Set(buffers).isSuperset(of: [draft, unlisted]))
        case .none: Issue.record("claimed buffers not found at launch")
        }
    }

    @Test func runningSecondCopyIsLeftAlone() throws {
        let main = tempDir()
        let second = SessionInstanceLock.newSecondaryDirectory(for: main)
        let other = holder(of: second)
        defer { other.terminate() }
        let id = UUID()
        try "still open".write(to: second.appendingPathComponent("\(id.uuidString).txt"), atomically: true, encoding: .utf8)
        let store = SessionStore(directory: main)
        #expect(SessionInstanceLock.claimLeftSessions(into: store).isEmpty)
        #expect(FileManager.default.fileExists(atPath: second.appendingPathComponent("\(id.uuidString).txt").path))
        #expect(store.readBuffer(id) == nil)
    }

    @Test func claimNeverOverwritesAMainBuffer() throws {
        let main = tempDir()
        let store = SessionStore(directory: main)
        let id = UUID()
        try store.writeBuffer(id, text: "main copy")
        let second = SessionInstanceLock.newSecondaryDirectory(for: main)
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
        try "other".write(to: second.appendingPathComponent("\(id.uuidString).txt"), atomically: true, encoding: .utf8)
        _ = SessionInstanceLock.claimLeftSessions(into: store)
        #expect(store.readBuffer(id) == "main copy")
    }
}

#endif

/// astra-30: a dirty large tab no longer turns off the leading save for every tab.
@Suite struct LeadingSaveDeferralTests {
    @Test func dirtyLargeTabBeingTypedInNoLongerBlocksTheLeadingSave() {
        let tabs: [SessionSaveTiming.TabState] = [.init(isLarge: true, isDirty: true, writtenCurrent: false),
                                                  .init(isLarge: false, isDirty: true, writtenCurrent: false)]
        #expect(SessionSaveTiming.allowsLeadingSave(tabs: tabs))
    }

    @Test func leadingSaveLeavesAnUnwrittenLargeTabToTheTrailingSave() {
        #expect(SessionSaveTiming.defersInLeadingSave(isLarge: true, writtenCurrent: false))
        #expect(!SessionSaveTiming.defersInLeadingSave(isLarge: true, writtenCurrent: true))
        #expect(!SessionSaveTiming.defersInLeadingSave(isLarge: false, writtenCurrent: false))
    }
}

/// astra-53: coming back to Owlink checks the tabs on screen only.
@Suite struct ActivationReloadTests {
    @Test func shownTabIsCheckedWhenTheAppComesBack() {
        #expect(ActivationReload.action(isShown: true) == .checkNow)
    }

    @Test func hiddenTabWaitsUntilItIsShown() {
        #expect(ActivationReload.action(isShown: false) == .deferUntilShown)
    }
}
