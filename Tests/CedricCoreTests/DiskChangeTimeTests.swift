import Foundation
import Testing
@testable import CedricCore

/// pat-01, astra-593: another program writes an open file in place, keeps
/// its size and puts its date back (`touch -r`, `rsync -t --inplace`, a
/// restore). Date, size and inode then match the tab's stamp, and ⌘S or
/// Replace in Files wrote over the edit without a word. The change time
/// gives it away; since a chmod or a Finder tag moves that too, the bytes
/// decide. Real files; the save below is the app's (EditorWindowController.save).
@Suite struct DiskChangeTimeTests {
    static let mine = "line one\nline two\n", theirs = "LINE ONE\nLINE TWO\n"   // 18 bytes each

    private func scratch(_ body: (URL) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ctime-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { _ = chmod(dir.path, 0o755); try? FileManager.default.removeItem(at: dir) }
        try body(dir)
    }

    private func file(_ dir: URL, _ text: String = mine) throws -> URL {
        let url = dir.appendingPathComponent("note.txt")
        try Data(text.utf8).write(to: url)
        return url
    }

    /// Writes `text` over the start of the file in place, then puts the date back to the nanosecond.
    private func editKeepingDate(_ url: URL, _ text: String) {
        var before = stat(), after = stat()
        #expect(stat(url.path, &before) == 0)
        let fd = open(url.path, O_WRONLY | O_CLOEXEC)
        #expect(fd >= 0)
        let bytes = Array(text.utf8)
        #expect(pwrite(fd, bytes, bytes.count, 0) == bytes.count)
        close(fd)
        var times = [before.st_atimespec, before.st_mtimespec]
        #expect(utimensat(AT_FDCWD, url.path, &times, 0) == 0)
        #expect(stat(url.path, &after) == 0)
        #expect(after.st_ino == before.st_ino && after.st_size == before.st_size
                && after.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec && after.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec,
                "only the change time tells")
    }

    private enum Outcome: Equatable { case asked, saved(DiskStamp), refused }

    /// ⌘S as the app does it: the check, then the writer with what the check saw.
    private func save(_ text: String, to url: URL, known: DiskStamp?) -> Outcome {
        let check = DiskCheck.run(known: known, at: url, for: .save)
        if check.status == .changed { return .asked }
        do { return .saved(try DocumentWrite.write(Data(text.utf8), to: url, expecting: check.stamp, seen: check.seen)) } catch { return .refused }
    }

    private func names(_ dir: URL) throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted() }

    // MARK: Must be seen

    @Test func aSaveAsksAboutAnInPlaceEditThatPutTheDateBack() throws {
        try scratch { dir in
            let url = try file(dir)
            let (_, known) = try DocumentRead.read(url)
            editKeepingDate(url, Self.theirs)
            #expect(DiskCheck.run(known: known, at: url, for: .look).status == .changed, "the window becoming key sees it too")
            #expect(save("my edit\n", to: url, known: known) == .asked)
            #expect(try Data(contentsOf: url) == Data(Self.theirs.utf8), "their bytes are still there")
        }
    }

    /// The writer on its own, given only the tab's stamp (no ⌘S check before it).
    @Test func theWriterRefusesAnInPlaceEditThatPutTheDateBack() throws {
        try scratch { dir in
            let url = try file(dir)
            let (_, known) = try DocumentRead.read(url)
            editKeepingDate(url, Self.theirs)
            var thrown: Error?
            do { try DocumentWrite.write(Data("my edit\n".utf8), to: url, expecting: known) } catch { thrown = error }
            #expect(thrown.map { SaveFailure.cause(of: $0) == .changedWhileSaving } == true, "\(String(describing: thrown))")
            #expect(try Data(contentsOf: url) == Data(Self.theirs.utf8))
            #expect(try names(dir) == ["note.txt"], "no temporary file left")
        }
    }

    /// The edit lands after the stamp was taken but before the tab is shown:
    /// the stamp must name the bytes read, not whatever is there by ⌘S.
    @Test func anEditLandingBetweenTheStampAndTheSaveIsSeen() throws {
        try scratch { dir in
            let url = try file(dir)
            let hooks = TextCodec.ReadHooks(after: { u in self.editKeepingDate(u, Self.theirs) })
            let (d, known) = try DocumentRead.read(url, hooks: hooks)
            #expect(d.text == Self.mine, "the tab shows the bytes from before the edit")
            #expect(save("my edit\n", to: url, known: known) == .asked)
            #expect(try Data(contentsOf: url) == Data(Self.theirs.utf8))
        }
    }

    @Test func anEditAfterOurOwnSaveIsSeen() throws {
        try scratch { dir in
            let url = try file(dir)
            let (_, known) = try DocumentRead.read(url)
            guard case .saved(let stamp) = save(Self.mine, to: url, known: known) else { Issue.record("first save"); return }
            editKeepingDate(url, Self.theirs)
            #expect(save("my edit\n", to: url, known: stamp) == .asked)
            #expect(try Data(contentsOf: url) == Data(Self.theirs.utf8))
        }
    }

    /// Unsaved text restored after a relaunch or by Reopen Closed Tab.
    @Test func anEditMadeWhileTheAppWasClosedIsSeen() throws {
        try scratch { dir in
            let url = try file(dir)
            let known = try #require(try DocumentRead.read(url).1)
            let tab = SessionTab(path: url.path, hasBuffer: true, fileModified: known.modified, fileSize: known.size, fileID: known.identity,
                                 fileChangeTime: known.changeTime, fileDigest: known.digest)
            let restored = try JSONDecoder().decode(SessionTab.self, from: JSONEncoder().encode(tab)).diskStamp
            #expect(DiskCheck.run(known: restored, at: url, for: .save).status == .same)
            editKeepingDate(url, Self.theirs)
            #expect(save("my edit\n", to: url, known: DiskStamp.restored(restored, for: url)) == .asked)
            #expect(try Data(contentsOf: url) == Data(Self.theirs.utf8))
        }
    }

    /// The conflict sheet is up (its answer is about the file it saw), and Keep Mine.
    @Test func anEditAfterTheSheetOrKeepMineIsSeen() throws {
        try scratch { dir in
            let url = try file(dir)
            let shown = DiskCheck.snapshot(url)
            editKeepingDate(url, Self.theirs)
            let check = DiskCheck.run(known: shown, at: url, for: .save)
            #expect(KeepOverDisk.action(edited: EditedState(), check: check) == .askAgain)
            // Too big to hash for the sheet: nothing to compare the bytes with, so it asks.
            let unhashed = DiskCheck.snapshot(url, maxBytes: 4)
            #expect(unhashed.digest == nil)
            editKeepingDate(url, Self.mine)
            #expect(DiskCheck.run(known: unhashed, at: url, for: .save).status == .changed)
        }
    }

    /// After Follow stops, the tab's stamp covers what it read and every append.
    @Test func anEditUnderAFollowedTabIsSeen() throws {
        try scratch { dir in
            let url = try file(dir)
            let stamp = try followed(url, appending: "line three\n")
            let check = DiskCheck.run(known: stamp, at: url, for: .save)
            #expect(check.status == .same)
            editKeepingDate(url, Self.theirs)
            #expect(save("my edit\n", to: url, known: stamp) == .asked)
            #expect(try Data(contentsOf: url) == Data((Self.theirs + "line three\n").utf8))
        }
    }

    /// Follows `url` from a read, appends, and returns the stamp the append came with.
    private func followed(_ url: URL, appending more: String, first: () -> Void = {}) throws -> DiskStamp {
        final class Got: @unchecked Sendable { var stamp: DiskStamp? }
        let got = Got()
        let queue = DispatchQueue(label: "ctime-follow")
        let (data, start) = try FileTail.readStamped(url)
        var hash = ContentHasher()
        hash.update(data)
        let tail = FileTail(url: url, offset: UInt64(data.count), callbackQueue: queue, startedFrom: start, startedHash: hash,
                            stamped: { _, shown in got.stamp = shown.stamp })
        first()
        let h = try FileHandle(forWritingTo: url)
        try h.seekToEnd(); try h.write(contentsOf: Data(more.utf8)); try h.close()
        tail.start()
        defer { tail.stop() }
        tail.poll()
        _ = tail.isWatching   // waits for the poll
        queue.sync {}
        return try #require(got.stamp, "the append arrived")
    }

    /// astra-593 as reported: the hash was checked once, before the backups.
    @Test func replaceInFilesLeavesAnEditMadeDuringTheBackupAlone() throws {
        try scratch { dir in
            let url = try file(dir, "owl one\n")
            let q = ReplaceQuery(query: "owl", template: "cat")
            let plan = try FileReplace.plan(q, root: dir, candidates: [.init(url: url, relativePath: "note.txt", searchStamp: DiskStamp.of(url))])
            let store = ReplaceUndoStore(root: dir.appendingPathComponent(".undo"))
            let report = FileReplace.apply(plan.files, query: q, root: dir, store: store, progress: { p in
                if p.stage == .backingUp { self.editKeepingDate(url, "OWL TWO\n") }
            })
            #expect(report.written.isEmpty && report.skipped.map(\.reason) == [.changedSincePreview])
            #expect(try Data(contentsOf: url) == Data("OWL TWO\n".utf8))
        }
    }

    @Test func replaceInFilesLeavesAnEditMadeJustBeforeTheRenameAlone() throws {
        try scratch { dir in
            let url = try file(dir, "owl one\n")
            let q = ReplaceQuery(query: "owl", template: "cat")
            let plan = try FileReplace.plan(q, root: dir, candidates: [.init(url: url, relativePath: "note.txt", searchStamp: DiskStamp.of(url))])
            let store = ReplaceUndoStore(root: dir.appendingPathComponent(".undo"))
            let report = FileReplace.apply(plan.files, query: q, root: dir, store: store, betweenWriteAndRename: { u in
                self.editKeepingDate(u, "OWL TWO\n")
            })
            #expect(report.written.isEmpty && report.skipped.map(\.reason) == [.changedSincePreview])
            #expect(try Data(contentsOf: url) == Data("OWL TWO\n".utf8))
            #expect(try names(dir) == [".undo", "note.txt"])
        }
    }

    /// A volume whose change time can't be relied on (FAT, SMB, HFS+'s whole
    /// seconds): a save compares the bytes even when every field matches.
    @Test func aVolumeWithoutAReliableChangeTimeComparesTheBytesBeforeASave() throws {
        try scratch { dir in
            let url = try file(dir)
            var known = try #require(try DocumentRead.read(url).1)
            editKeepingDate(url, Self.theirs)
            known.changeTime = DiskStamp.of(url)?.changeTime
            #expect(DiskCheck.run(known: known, at: url, for: .save, trustsChangeTime: false).status == .changed)
            known.digest = ContentHasher.digest(of: Data(Self.theirs.utf8))
            #expect(DiskCheck.run(known: known, at: url, for: .save, trustsChangeTime: false).status == .same)
        }
    }

    /// A middle edit the fingerprint doesn't cover, then an append: the
    /// append's stamp must not vouch for the bytes Follow didn't read again.
    @Test func anAppendUnderFollowDoesNotHideAnEarlierEdit() throws {
        try scratch { dir in
            let url = try file(dir, String(repeating: "x", count: 10 << 20))
            let stamp = try followed(url, appending: "more\n") {
                let fd = open(url.path, O_WRONLY | O_CLOEXEC)
                #expect(pwrite(fd, "Y", 1, 9 << 20) == 1)
                close(fd)
            }
            #expect(stamp.size == (10 << 20) + 5)
            #expect(save("my edit\n", to: url, known: stamp) == .asked)
        }
    }

    /// The same volume: the writer compares the bytes itself, last thing before the rename.
    @Test func theWriterComparesTheBytesWhereTheChangeTimeSaysNothing() throws {
        try scratch { dir in
            let url = try file(dir)
            var known = try #require(try DocumentRead.read(url).1)
            var faults = DocumentWrite.Faults()
            faults.distrustChangeTime = true
            editKeepingDate(url, Self.theirs)
            known.changeTime = DiskStamp.of(url)?.changeTime
            #expect(throws: (any Error).self) { try DocumentWrite.write(Data("my edit\n".utf8), to: url, faults: faults, expecting: known) }
            #expect(try Data(contentsOf: url) == Data(Self.theirs.utf8))
            #expect(try names(dir) == ["note.txt"], "no temporary file left")
            known.digest = ContentHasher.digest(of: Data(Self.theirs.utf8))
            _ = try DocumentWrite.write(Data("my edit\n".utf8), to: url, faults: faults, expecting: known)
            #expect(try Data(contentsOf: url) == Data("my edit\n".utf8))
            // Nothing to compare the bytes with there: never written over.
            var unhashed = try #require(DiskStamp.of(url))
            #expect(unhashed.digest == nil && unhashed.changeTime != nil)
            #expect(DiskCheck.run(known: unhashed, at: url, for: .save, trustsChangeTime: false).status == .changed)
            #expect(throws: (any Error).self) { try DocumentWrite.write(Data("again\n".utf8), to: url, faults: faults, expecting: unhashed) }
            unhashed.changeTime = nil   // an older session's stamp: as before
            #expect(DiskCheck.run(known: unhashed, at: url, for: .save, trustsChangeTime: false).status == .same)
            #expect(try Data(contentsOf: url) == Data("my edit\n".utf8))
            // Keep there: the sheet's stamp has a digest whatever the size.
            #expect(DiskCheck.snapshot(url, maxBytes: 4, trustsChangeTime: false).digest != nil)
        }
    }

    /// The in-place save compares the bytes it is about to write over, whatever the times say.
    @Test func theInPlaceSaveRefusesBytesTheTabNeverHad() throws {
        try scratch { dir in
            let url = try file(dir)
            var known = try #require(try DocumentRead.read(url).1)
            editKeepingDate(url, Self.theirs)
            known.changeTime = DiskStamp.of(url)?.changeTime
            #expect(Darwin.chmod(dir.path, 0o555) == 0)
            #expect(throws: (any Error).self) { try DocumentWrite.write(Data("my edit\n".utf8), to: url, expecting: known) }
            #expect(try Data(contentsOf: url) == Data(Self.theirs.utf8))
            // A save's stamp never vouches for the time after its write.
            known.digest = ContentHasher.digest(of: Data(Self.theirs.utf8))
            let saved = try DocumentWrite.write(Data("my edit\n".utf8), to: url, expecting: known)
            #expect(saved.changeTime != DiskStamp.of(url)?.changeTime)
            #expect(DiskCheck.run(known: saved, at: url, for: .save).status == .same)
        }
    }

    /// The conflict sheet came up with no file there; one that appears before Keep is asked about.
    @Test func aFileThatAppearedUnderTheSheetIsAskedAbout() throws {
        try scratch { dir in
            let url = dir.appendingPathComponent("note.txt")
            let shown = DiskCheck.snapshot(url)
            let gone = KeepOverDisk.action(edited: EditedState(), check: DiskCheck.run(known: shown, at: url, for: .save))
            #expect(gone == .write(expecting: shown), "still nothing there: written")
            _ = try file(dir, Self.theirs)
            #expect(KeepOverDisk.action(edited: EditedState(), check: DiskCheck.run(known: shown, at: url, for: .save)) == .askAgain)
            #expect(throws: (any Error).self) { try DocumentWrite.write(Data("my edit\n".utf8), to: url, expecting: shown) }
            #expect(try Data(contentsOf: url) == Data(Self.theirs.utf8))
        }
    }

    /// The folder moved aside just before the rename: the check looks where the rename writes, not at the path.
    @Test func replaceInFilesChecksTheFileInTheFolderItRenamesIn() throws {
        try scratch { dir in
            let sub = dir.appendingPathComponent("sub"), aside = dir.appendingPathComponent("aside")
            try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
            let url = try file(sub, "owl one\n")
            let q = ReplaceQuery(query: "owl", template: "cat")
            let plan = try FileReplace.plan(q, root: dir, candidates: [.init(url: url, relativePath: "sub/note.txt", searchStamp: DiskStamp.of(url))])
            let store = ReplaceUndoStore(root: dir.appendingPathComponent(".undo"))
            let report = FileReplace.apply(plan.files, query: q, root: dir, store: store, betweenWriteAndRename: { u in
                #expect(rename(sub.path, aside.path) == 0 && mkdir(sub.path, 0o755) == 0)
                let moved = aside.appendingPathComponent("note.txt")
                #expect(rename(moved.path, u.path) == 0)
                try? Data("someone else's\n".utf8).write(to: moved)
            })
            #expect(report.written.isEmpty)
            #expect(try Data(contentsOf: aside.appendingPathComponent("note.txt")) == Data("someone else's\n".utf8))
        }
    }

    /// A big file's check on the main thread never reads it.
    @Test func aQuickLookSaysWhenTheBytesMustBeRead() throws {
        try scratch { dir in
            let url = try file(dir)
            let known = try #require(try DocumentRead.read(url).1)
            #expect(DiskCheck.quickLook(known: known, at: url)?.status == .same)
            try apply(.xattr, to: url)
            #expect(DiskCheck.quickLook(known: known, at: url) == nil)
            #expect(DiskCheck.quickLook(known: DiskCheck.run(known: known, at: url, for: .look).stamp, at: url)?.status == .same)
            try Data("longer than it was before\n".utf8).write(to: url)
            #expect(DiskCheck.quickLook(known: known, at: url)?.status == .changed)
            try FileManager.default.removeItem(at: url)
            #expect(DiskCheck.quickLook(known: known, at: url)?.status == .missing)
        }
    }

    // MARK: Must not ask

    enum Touch: String, CaseIterable, Sendable { case nothing, xattr, finderTag, chmod, sameBytesRewritten, movedAwayAndBack, hardLinked }

    private func apply(_ t: Touch, to url: URL) throws {
        switch t {
        case .nothing: break
        case .xattr: #expect(setxattr(url.path, "org.owlink.test", "v", 1, 0, 0) == 0)
        case .finderTag:
            let tags = try PropertyListSerialization.data(fromPropertyList: ["Red\n6"], format: .binary, options: 0)
            #expect(tags.withUnsafeBytes { setxattr(url.path, "com.apple.metadata:_kMDItemUserTags", $0.baseAddress, $0.count, 0, 0) } == 0)
        case .chmod: #expect(Darwin.chmod(url.path, 0o600) == 0)
        case .sameBytesRewritten: editKeepingDate(url, String(decoding: try Data(contentsOf: url), as: UTF8.self))
        case .movedAwayAndBack:
            let away = url.deletingLastPathComponent().appendingPathComponent("away.txt")
            #expect(rename(url.path, away.path) == 0 && rename(away.path, url.path) == 0)
        case .hardLinked:
            let other = url.deletingLastPathComponent().appendingPathComponent("link.txt")
            #expect(link(url.path, other.path) == 0 && unlink(other.path) == 0)
        }
    }

    /// Each moves the change time and no byte: ⌘S just saves, byte for byte, after a read and after our own save.
    @Test(arguments: Touch.allCases)
    func aChangeTimeThatMovedAloneIsNoConflict(_ touch: Touch) throws {
        try scratch { dir in
            let url = try file(dir)
            var known = try DocumentRead.read(url).1
            for text in ["first é\n", "second\r\nline\n"] {
                try apply(touch, to: url)
                let look = DiskCheck.run(known: known, at: url, for: .look)
                #expect(look.status == .same && look.stamp == known)
                guard case .saved(let stamp) = save(text, to: url, known: known) else { Issue.record("\(touch): the save asked or failed"); return }
                known = stamp
                #expect(try Data(contentsOf: url) == Data(text.utf8))
            }
            let (d, _) = try DocumentRead.read(url)
            #expect(d.text == "second\nline\n" && d.mixedLineEndings, "read back as saved")
        }
    }

    /// The in-place save (a folder that refuses new files) too.
    @Test func ourOwnInPlaceSaveIsNoConflict() throws {
        try scratch { dir in
            let url = try file(dir)
            var known = try DocumentRead.read(url).1
            #expect(Darwin.chmod(dir.path, 0o555) == 0)
            for text in ["a longer text than before, saved in place\n", "short\n"] {
                guard case .saved(let stamp) = save(text, to: url, known: known) else { Issue.record("the save asked or failed"); return }
                known = stamp
                #expect(try Data(contentsOf: url) == Data(text.utf8))
            }
        }
    }

    @Test func replaceInFilesStillWritesAFileThatOnlyGotATag() throws {
        try scratch { dir in
            let url = try file(dir, "owl one\n")
            let q = ReplaceQuery(query: "owl", template: "cat")
            let plan = try FileReplace.plan(q, root: dir, candidates: [.init(url: url, relativePath: "note.txt", searchStamp: DiskStamp.of(url))])
            let store = ReplaceUndoStore(root: dir.appendingPathComponent(".undo"))
            let report = FileReplace.apply(plan.files, query: q, root: dir, store: store, betweenWriteAndRename: { u in
                #expect(setxattr(u.path, "org.owlink.test", "v", 1, 0, 0) == 0)
            })
            #expect(report.written == [url] && report.skipped.isEmpty)
            #expect(try Data(contentsOf: url) == Data("cat one\n".utf8))
        }
    }

    /// A session from before 0.7.5 has no change time: compared as before, never asked about for that.
    @Test func aStampWithoutAChangeTimeIsComparedAsBefore() throws {
        try scratch { dir in
            let url = try file(dir)
            let s = try #require(DiskStamp.of(url))
            let old = DiskStamp(modified: s.modified, size: s.size, identity: s.identity)
            try apply(.xattr, to: url)
            #expect(DiskCheck.run(known: old, at: url, for: .save).status == .same)
            #expect(DiskCheck.run(known: nil, at: url, for: .save).status == .same)
            try FileManager.default.removeItem(at: url)
            #expect(DiskCheck.run(known: old, at: url, for: .save).status == .missing)
        }
    }
}
