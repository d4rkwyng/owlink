import Foundation
import Testing
@testable import CedricCore

/// Follow File on a file too long to read again on every append (astra-471):
/// an edit in its middle, between the first 8 MiB and the last 64 KiB, must
/// never end up under a stamp that lets ⌘S write the old text over it. The
/// app (not linkable from tests) asks `FollowCheck.changed` in `save()`; the
/// `wired` test reads its source for that.
@Suite(.serialized) struct FollowLongFileTests {
    final class Got: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [(FileTail.Event, FileTail.Shown)] = []
        func add(_ e: FileTail.Event, _ s: FileTail.Shown) { lock.lock(); list.append((e, s)); lock.unlock() }
        var all: [(FileTail.Event, FileTail.Shown)] { lock.lock(); defer { lock.unlock() }; return list }
    }

    /// A followed 20 MB file, started as the app starts it. `cap`: how much
    /// is read again when only the date moved (0: never all of it, as in a
    /// file over ShownBytes.fullCap).
    struct Rig {
        let dir: URL, url: URL, data: Data, stamp: DiskStamp, tail: FileTail
        let got = Got()
        let callbacks = DispatchQueue(label: "t471")
        static let size = 20 << 20, middle = 12 << 20

        init(cap: UInt64 = ShownBytes.fullCap, size: Int = Rig.size) throws {
            dir = tempDir()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            url = dir.appendingPathComponent("long.log")
            try Data(String(repeating: String(repeating: "x", count: 63) + "\n", count: size / 64).utf8).write(to: url)
            (data, stamp) = try FileTail.readStamped(url)
            let got = got
            tail = FileTail(url: url, offset: UInt64(data.count), callbackQueue: callbacks, startedFrom: stamp,
                            startBytes: data, stamped: { got.add($0, $1) })
            tail.fullCheckCap = cap
        }

        func settle() { tail.poll(); _ = tail.isWatching; callbacks.sync {} }
        func done() { tail.stop(); try? FileManager.default.removeItem(at: dir) }

        func overwrite(at offset: Int, _ s: String) throws {
            let fh = try FileHandle(forWritingTo: url)
            try fh.seek(toOffset: UInt64(offset))
            try fh.write(contentsOf: Data(s.utf8))
            try fh.close()
        }
        func append(_ s: String) throws {
            let fh = try FileHandle(forWritingTo: url)
            try fh.seekToEnd()
            try fh.write(contentsOf: Data(s.utf8))
            try fh.close()
        }
        /// The bytes the tab shows after the events.
        var shown: Data {
            got.all.reduce(data) { text, e in
                switch e.0 {
                case .reset(let t): return Data(t.utf8)
                case .appended(let t): return text + Data(t.utf8)
                }
            }
        }
        /// What ⌘S is told about the file.
        var asks: Bool {
            let last = got.all.last?.1
            return FollowCheck.changed(known: last?.stamp ?? stamp, check: last?.followCheck, current: DiskStamp.of(url), at: url)
        }
    }

    // MARK: FIX

    /// Nothing appended: the text shown is the file's again.
    @Test func aMiddleEditAloneIsAReset_FIX471() throws {
        let r = try Rig()
        defer { r.done() }
        r.tail.start()
        r.settle()
        try r.overwrite(at: Rig.middle, "EDIT")
        r.settle()
        #expect(r.got.all.count == 1 && r.got.all.first.map { FileTailTests.isReset($0.0) } == true)
        let onDisk = try Data(contentsOf: r.url)
        #expect(r.shown == onDisk, "the edit shows")
        #expect(!r.asks)
    }

    /// Then an append, which compares only the start and end: ⌘S asks.
    @Test func aMiddleEditThenAnAppendMakesSaveAsk_FIX471() throws {
        let r = try Rig(cap: 0)
        defer { r.done() }
        r.tail.start()
        r.settle()
        try r.overwrite(at: Rig.middle, "EDIT")
        r.settle()
        try r.append("more\n")
        r.settle()
        let onDisk = try Data(contentsOf: r.url)
        try #require(r.got.all.map(\.0) == [.appended("more\n")] && r.shown != onDisk, "the text shown lacks the edit")
        #expect(r.asks, "so ⌘S must not write it")
    }

    /// Rewritten (same size) after the read shown and before the tail's
    /// first look, at any length: the file is compared with the bytes shown.
    @Test(arguments: [64, Rig.size]) func aRewriteBeforeTheFirstLookIsAReset_FIX472(size: Int) throws {
        let r = try Rig(size: size)
        defer { r.done() }
        try r.overwrite(at: size / 2, "EDIT")
        r.tail.start()
        r.settle()
        let onDisk = try Data(contentsOf: r.url)
        #expect(r.shown == onDisk, "the rewrite shows")
        try r.append("more\n")
        r.settle()
        let grown = try Data(contentsOf: r.url)
        #expect(r.shown == grown && !r.asks)
    }

    /// The same with the date put back, and with an append already there.
    @Test func aRewriteBeforeTheFirstLookIsSeenWhateverTheDate_FIX472() throws {
        let dated = try Rig(size: 64)
        defer { dated.done() }
        try dated.overwrite(at: 8, "EDIT")
        try FileManager.default.setAttributes([.modificationDate: dated.stamp.modified!], ofItemAtPath: dated.url.path)
        dated.tail.start()
        dated.settle()
        #expect(try dated.shown == Data(contentsOf: dated.url))

        // Long, and grown before the first look: only the start and end are
        // compared, and ⌘S asks.
        let grown = try Rig()
        defer { grown.done() }
        try grown.overwrite(at: Rig.middle, "EDIT")
        try grown.append("more\n")
        grown.tail.start()
        grown.settle()
        let onDisk = try Data(contentsOf: grown.url)
        #expect(grown.shown == onDisk || grown.asks, "never the old text under a stamp ⌘S trusts")
    }

    /// An event still queued when Follow stops is never delivered: the next
    /// tail has read its text already.
    @Test func noEventAfterStop_FIX472() throws {
        let r = try Rig(size: 64)
        defer { r.done() }
        r.tail.start()
        r.settle()
        r.callbacks.suspend()
        try r.append("more\n")
        r.tail.poll()
        _ = r.tail.isWatching
        r.tail.stop()
        r.callbacks.resume()
        r.callbacks.sync {}
        #expect(r.got.all.isEmpty)
    }

    /// The path gone while ⌘S looks, then back: the writer refuses the file
    /// the open check was about, and still writes one that stays gone.
    @Test func aFileGoneWhileAskedIsNotTrusted_GUARD471() throws {
        let r = try Rig()
        defer { r.done() }
        let unsettled = r.stamp.showing(nil)
        #expect(throws: (any Error).self) { try DocumentWrite.write(Data("old".utf8), to: r.url, expecting: unsettled) }
        #expect(try Data(contentsOf: r.url) == r.data)
        try FileManager.default.removeItem(at: r.url)
        _ = try DocumentWrite.write(Data("kept\n".utf8), to: r.url, expecting: unsettled)
        #expect(try Data(contentsOf: r.url) == Data("kept\n".utf8))
    }

    // MARK: GUARD

    /// A file that only grew before the first look is an append.
    @Test func grownBeforeTheFirstLookIsAnAppend_GUARD472() throws {
        for size in [64, Rig.size] {
            let r = try Rig(size: size)
            defer { r.done() }
            try r.append("more\n")
            r.tail.start()
            r.settle()
            #expect(r.got.all.map(\.0) == [.appended("more\n")])
            #expect(!r.asks)
        }
    }

    /// Appends to a long file are followed, never reset, and ⌘S doesn't ask.
    @Test func plainAppendsStillFollow_GUARD471() throws {
        let r = try Rig()
        defer { r.done() }
        r.tail.start()
        r.settle()
        for s in ["one\n", "two\n", "three\n"] {
            try r.append(s)
            r.settle()
        }
        #expect(!r.got.all.contains { FileTailTests.isReset($0.0) })
        let onDisk = try Data(contentsOf: r.url)
        #expect(r.shown == onDisk)
        #expect(!r.asks, "no false conflict")
    }

    /// A date that moves with nothing rewritten (`touch`) is no reset.
    @Test func aTouchedLongFileStays_GUARD471() throws {
        let r = try Rig()
        defer { r.done() }
        r.tail.start()
        r.settle()
        #expect(utimes(r.url.path, nil) == 0)
        r.settle()
        #expect(r.got.all.isEmpty)
    }

    /// An append costs the append, not the file: what is left to read is
    /// handed on, and only past the first 8 MiB.
    @Test func onlyALongFileLeavesACheck_GUARD471() throws {
        var short = ShownBytes(Data(repeating: 1, count: Int(ShownBytes.headCap) - 1))
        #expect(short.followCheck == nil)
        short.add(Data([1]))
        #expect(short.followCheck == nil)
        short.add(Data([1]))
        #expect(short.followCheck?.bytes == ShownBytes.headCap + 1)
        // In pieces or at once: the same bytes.
        #expect(short.followCheck == ShownBytes(Data(repeating: 1, count: Int(ShownBytes.headCap) + 1)).followCheck)
    }

    /// Byte for byte through follow, append and save; and an edit landing
    /// between ⌘S's check and the write is refused, the file kept.
    @Test func followedThenSavedByteForByte_GUARD471() throws {
        let r = try Rig()
        defer { r.done() }
        r.tail.start()
        r.settle()
        try r.append("more\n")
        r.settle()
        let last = try #require(r.got.all.last?.1)
        let seen = try #require(DiskStamp.Exact.of(r.url))
        #expect(!FollowCheck.changed(known: last.stamp, check: last.followCheck, current: seen.stamp, at: r.url))
        let mine = r.shown + Data("typed\n".utf8)
        try r.overwrite(at: Rig.middle, "EDIT")
        let edited = try Data(contentsOf: r.url)
        #expect(throws: (any Error).self) { try DocumentWrite.write(mine, to: r.url, expecting: last.stamp, seen: seen.exact) }
        #expect(try Data(contentsOf: r.url) == edited, "the rejected save changed nothing")

        // Without the edit: exactly the text shown and typed.
        let again = try Rig()
        defer { again.done() }
        again.tail.start()
        again.settle()
        try again.append("more\n")
        again.settle()
        let stamp = try #require(again.got.all.last?.1.stamp)
        _ = try DocumentWrite.write(again.shown + Data("typed\n".utf8), to: again.url, expecting: stamp,
                                    seen: DiskStamp.Exact.of(again.url)?.exact)
        #expect(try Data(contentsOf: again.url) == again.data + Data("more\ntyped\n".utf8))
    }

    /// The app keeps the check beside the stamp and asks it before writing.
    @Test func wiredInTheApp_FIX471() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        func source(_ name: String) throws -> String {
            try String(contentsOf: root.appendingPathComponent("Sources/CedricApp/\(name)"), encoding: .utf8)
        }
        #expect(try source("EditorTools.swift").contains("doc.noteDisk(shown.stamp, followCheck: shown.followCheck)"))
        let controller = try source("EditorWindowController.swift")
        #expect(controller.contains("FollowCheck.changed(known: doc.diskStamp, check: doc.followCheck"))
        #expect(try source("EditorTools.swift").contains("startBytes: data)"), "the tail starts from the bytes shown (astra-472)")
        #expect(controller.contains("settleFollowCheck(url)"), "Stop Follow checks the rest")
        #expect(controller.contains("doc.isDirty || seen == nil { doc.settleFollowCheck(holds: !changed && seen != nil) }"),
                "a file not there isn't checked, with edits or without")
        // A session saved before the check is done must not trust the stamp.
        #expect(try source("AppDelegate.swift").contains("fileSize: d.sessionStamp.size"))
        #expect(try source("ClosedTabs.swift").contains("fileSize: d.sessionStamp.size"))
    }
}
