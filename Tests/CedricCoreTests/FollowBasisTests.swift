import Foundation
import Testing
@testable import CedricCore

/// Follow File keeps reading on the assumptions it started with: the tab's
/// file, its encoding, and that the tab is read-only. astra-579 (Allow Editing
/// on a followed tab), astra-587 (Reopen with Encoding), astra-589 and opus-08
/// (Save As, sidebar rename or move) each changed one of them and the tail went
/// on, so its text was mixed with typing, decoded wrongly or taken from the
/// old file. One rule, FileTail.stillValid, says when Follow must stop.
@Suite struct FollowBasisTests {
    final class Events: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [(FileTail.Event, FileTail.Shown)] = []
        func add(_ e: FileTail.Event, _ s: FileTail.Shown) { lock.lock(); list.append((e, s)); lock.unlock() }
        var all: [(FileTail.Event, FileTail.Shown)] { lock.lock(); defer { lock.unlock() }; return list }
    }

    /// A tail on a temp file holding `text`, started as the app starts it.
    static func fixture(_ text: String, encoding: TextEncoding = .utf8, file: String = "log.txt")
        throws -> (dir: URL, url: URL, tail: FileTail, events: Events) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cedric-tests-follow-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(file)
        try Data(text.utf8).write(to: url)
        let (data, stamp) = try FileTail.readStamped(url)
        let events = Events()
        let q = DispatchQueue(label: "cedric.test.follow")
        let t = FileTail(url: url, encoding: encoding, offset: UInt64(data.count), callbackQueue: q, startedFrom: stamp) { e, s in
            events.add(e, s)
        }
        return (dir, url, t, events)
    }

    static func wait(_ ok: () -> Bool) async -> Bool {
        for _ in 0..<100 { if ok() { return true }; try? await Task.sleep(nanoseconds: 50_000_000) }
        return ok()
    }

    // MARK: FIX

    @Test func fixAllowEditingEndsFollow() throws {
        let f = try Self.fixture("one\n")
        defer { try? FileManager.default.removeItem(at: f.dir) }
        var now = f.tail.basis
        now.editable = true
        #expect(!f.tail.stillValid(for: now), "astra-579: a followed tab made editable is no longer a valid follow")
    }

    @Test func fixReopenWithAnotherEncodingEndsFollow() throws {
        let f = try Self.fixture("one\n")
        defer { try? FileManager.default.removeItem(at: f.dir) }
        var now = f.tail.basis
        now.encoding = .latin1
        #expect(!f.tail.stillValid(for: now), "astra-587: a tab reopened in another encoding is no longer a valid follow")
        now.encoding = .utf16LE
        #expect(!f.tail.stillValid(for: now))
    }

    @Test func fixSaveAsOrRenameEndsFollow() throws {
        let f = try Self.fixture("one\n")
        defer { try? FileManager.default.removeItem(at: f.dir) }
        var now = f.tail.basis
        now.url = f.dir.appendingPathComponent("copy.txt")
        #expect(!f.tail.stillValid(for: now), "astra-589: a tab saved under another name is no longer a valid follow")
        now.url = f.dir.appendingPathComponent("sub").appendingPathComponent("log.txt")
        #expect(!f.tail.stillValid(for: now), "opus-08: a tab moved to another folder is no longer a valid follow")
    }

    // MARK: GUARD

    @Test func guardAnUnchangedTabStaysValid() throws {
        let f = try Self.fixture("one\n")
        defer { try? FileManager.default.removeItem(at: f.dir) }
        #expect(f.tail.stillValid(for: f.tail.basis))
        // The same file spelled another way, and a reset's BOM change, are not changes.
        let again = f.dir.appendingPathComponent("x/../log.txt")
        #expect(f.tail.stillValid(for: FollowBasis(url: again, encoding: .utf8BOM, editable: false)))
    }

    @Test func guardPlainFollowStillAppendsAndStopEndsEvents() async throws {
        let f = try Self.fixture("one\n")
        defer { try? FileManager.default.removeItem(at: f.dir) }
        f.tail.start()
        let h = try FileHandle(forWritingTo: f.url)
        try h.seekToEnd(); try h.write(contentsOf: Data("two\n".utf8)); try h.close()
        let got = await Self.wait { f.events.all.contains { if case .appended("two\n") = $0.0 { return true }; return false } }
        #expect(got, "a plain follow on an unchanged tab still appends")
        if let ev = f.events.all.first(where: { if case .appended = $0.0 { return true }; return false }) {
            #expect(ev.1.bytes == 8, "and stands for the whole file")
        }
        f.tail.stop()
        #expect(!f.tail.isWatching)
        let n = f.events.all.count
        let h2 = try FileHandle(forWritingTo: f.url)
        try h2.seekToEnd(); try h2.write(contentsOf: Data("three\n".utf8)); try h2.close()
        f.tail.poll()
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(f.events.all.count == n, "after Stop Follow nothing more arrives")
    }
}

/// The notice that says why Follow stopped: a silent stop looks like Follow broke.
@Suite struct FollowStopNoticeTests {
    @Test func fixEachChangeGivesItsMessage() throws {
        let f = try FollowBasisTests.fixture("one\n")
        defer { try? FileManager.default.removeItem(at: f.dir) }
        var url = f.tail.basis; url.url = f.dir.appendingPathComponent("other.txt")
        #expect(f.tail.stopReason(for: url, urlChange: .savedElsewhere) == .savedElsewhere)
        #expect(f.tail.stopReason(for: url) == .movedOrRenamed)
        var enc = f.tail.basis; enc.encoding = .latin1
        #expect(f.tail.stopReason(for: enc) == .reopenedInEncoding)
        #expect(f.tail.stopReason(for: enc, encodingChange: .encodingChanged) == .encodingChanged)
        var ed = f.tail.basis; ed.editable = true
        #expect(f.tail.stopReason(for: ed) == .madeEditable)
        #expect(FollowStop.savedElsewhere.message == "Follow stopped: the file was saved elsewhere.")
        #expect(FollowStop.movedOrRenamed.message == "Follow stopped: the file was moved or renamed.")
        #expect(FollowStop.reopenedInEncoding.message == "Follow stopped: the file was reopened in another encoding.")
        #expect(FollowStop.lineEndingsChanged.message == "Follow stopped: the line endings were changed.")
        #expect(FollowStop.madeEditable.message == "Follow stopped: the tab was made editable.")
    }

    @Test func guardAnUnchangedBasisGivesNoMessage() throws {
        let f = try FollowBasisTests.fixture("one\n")
        defer { try? FileManager.default.removeItem(at: f.dir) }
        #expect(f.tail.stopReason(for: f.tail.basis) == nil)
        #expect(f.tail.stopReason(for: FollowBasis(url: f.url, encoding: .utf8BOM, editable: false)) == nil)
    }
}
