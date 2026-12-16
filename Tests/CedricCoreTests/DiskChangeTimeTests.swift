import Foundation
import Testing
@testable import CedricCore

/// pat-01, astra-593: another program writes an open file in place, keeps
/// its size and puts its date back (`touch -r`, `rsync -t --inplace`, a
/// restore). Date, size and inode then match the tab's stamp, and ⌘S or
/// Replace in Files wrote over the edit without a word. The change time
/// gives it away; since a chmod or a Finder tag moves that too, the bytes
/// decide. Real files; the save below is the app's (EditorWindowController.save).
@Suite(.timeLimit(.minutes(2))) struct DiskChangeTimeTests {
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
            // The session itself carries both: a lost change time is caught by DiskStamp.restored too, which would hide it here.
            #expect(known.changeTime != nil && known.digest != nil && restored.isExactly(known))
            #expect(DiskStamp.restored(restored, for: url).isExactly(known))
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
        let tail = FileTail(url: url, offset: UInt64(data.count), callbackQueue: queue, startedFrom: start, started: ShownBytes(data),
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

    // MARK: Big files: off the main thread

    /// The main thread's check gives up (nil) exactly when the bytes of a big file would be read.
    @Test func aBigFileIsNeverReadByTheMainThreadsCheck() throws {
        try scratch { dir in
            let limit = Int(DiskReloadPolicy.backgroundThreshold)
            for (size, big) in [(limit - 1, false), (limit, true), (limit + 1, true)] {
                let url = dir.appendingPathComponent("\(size).txt")
                try Data(repeating: 0x61, count: size).write(to: url)
                let known = try #require(try DocumentRead.read(url).1)
                func quick(_ p: DiskCheck.Purpose, _ trusted: Bool, _ k: DiskStamp? = nil) -> DiskStamp.Status? {
                    DiskCheck.runWithoutBigRead(known: k ?? known, at: url, for: p, trustsChangeTime: trusted)?.status
                }
                // Untouched, change time reliable: the fields decide, whatever the size.
                #expect(quick(.save, true) == .same && quick(.look, true) == .same && quick(.look, false) == .same)
                // A save where it isn't: the bytes.
                #expect(quick(.save, false) == (big ? nil : .same), "\(size)")
                try apply(.xattr, to: url)
                #expect(quick(.save, true) == (big ? nil : .same), "\(size)")
                #expect(quick(.look, true) == (big ? nil : .same), "\(size)")
                // Nothing to compare with, or another size: no read needed to ask.
                var unhashed = known
                unhashed.digest = nil
                #expect(quick(.save, true, unhashed) == .changed)
                #expect((DiskCheck.snapshotWithoutBigRead(url) == nil) == big, "\(size)")
                if !big { #expect(DiskCheck.snapshotWithoutBigRead(url)?.digest == known.digest) }
                // Off the main thread: the answer, and the stamp the next check needs no read for.
                let full = DiskCheck.run(known: known, at: url, for: .save)
                #expect(full.status == .same && quick(.save, true, full.stamp) == .same)
                try Data("short\n".utf8).write(to: url)
                #expect(quick(.save, true) == .changed && quick(.save, false) == .changed)
            }
        }
    }

    /// Reading a file iCloud has evicted downloads it: never on the main thread, however small.
    @Test func anEvictedFileIsNeverReadByTheMainThreadsCheck() throws {
        try scratch { dir in
            let url = try file(dir)
            let known = try #require(try DocumentRead.read(url).1)
            func status(_ p: DiskCheck.Purpose, main: Bool, trusted: Bool = true) -> DiskStamp.Status? {
                DiskCheck.check(known, at: url, for: p, readingBelow: main ? DiskReloadPolicy.backgroundThreshold : nil, nil, trusted, dataless: { _ in true })?.status
            }
            #expect(status(.save, main: true) == .same, "nothing moved: no read")
            #expect(status(.save, main: true, trusted: false) == nil)
            // Evicting moves the change time and nothing else.
            try apply(.xattr, to: url)
            #expect(status(.save, main: true) == nil)
            #expect(status(.save, main: false) == .same, "off the main thread: read")
            #expect(status(.look, main: true) == .same, "a look never downloads it")
            try Data("longer than it was before\n".utf8).write(to: url)
            #expect(status(.save, main: true) == .changed, "changed: asked without a read")
        }
    }

    /// A result is used only for the tab as it was when its check started.
    @Test func aResultForATabThatMovedOnIsDropped() throws {
        try scratch { dir in
            let url = try file(dir)
            let stamp = try #require(try DocumentRead.read(url).1)
            let ticket = DiskCheck.Ticket(url: url, stamp: stamp)
            #expect(ticket.holds(url: url, stamp: stamp))
            #expect(!ticket.holds(url: dir.appendingPathComponent("other.txt"), stamp: stamp), "saved elsewhere")
            #expect(!ticket.holds(url: nil, stamp: stamp))
            // The same date, size and file, so equal as stamps, but another read or save.
            var later = stamp
            later.changeTime = nil
            #expect(later == stamp && !ticket.holds(url: url, stamp: later))
            later = stamp
            later.digest = ContentHasher.digest(of: Data("x".utf8))
            #expect(later == stamp && !ticket.holds(url: url, stamp: later))
        }
    }

    /// The panel's bar follows the read, and Cancel stops it part way.
    @Test func aBigReadReportsProgressAndStopsWhenCancelled() throws {
        try scratch { dir in
            let url = dir.appendingPathComponent("big.txt"), size = 5 << 20
            try Data(repeating: 0x61, count: size).write(to: url)
            let whole = LoadProgress()
            let digest = try #require(DiskCheck.snapshot(url, progress: whole).digest)
            #expect(digest == ContentHasher.digest(of: Data(repeating: 0x61, count: size)))
            #expect(whole.bytesDone == size && whole.bytesTotal == size)
            let cut = LoadProgress()
            cut.onAdvanceForTests = { [weak cut] done, _ in if done >= 2 << 20 { cut?.cancel() } }
            #expect(DiskCheck.snapshot(url, progress: cut).digest == nil)
            #expect(cut.isCancelled && cut.bytesDone == 2 << 20)
        }
    }

    // MARK: The writer's last look

    /// Only "no such file" means there is none: a look that failed never lets a save through.
    @Test func aLastLookThatFailedIsNoPermission() throws {
        try scratch { dir in
            let url = try file(dir)
            let known = try #require(try DocumentRead.read(url).1)
            let fd = open(dir.path, O_RDONLY | O_DIRECTORY)
            defer { close(fd) }
            #expect(DiskContent.holds(known, name: "note.txt", in: fd, trusted: true) == true)
            #expect(DiskContent.holds(known, name: "none.txt", in: fd, trusted: true) == nil)
            #expect(Darwin.chmod(dir.path, 0) == 0)
            let blind = DiskContent.holds(known, name: "note.txt", in: fd, trusted: true)
            #expect(Darwin.chmod(dir.path, 0o755) == 0)
            #expect(blind == false)
        }
    }

    /// Keep over a file whose stamp has no digest, saved in place: an edit
    /// during the space checks, date put back, isn't written over.
    @Test func anEditDuringTheInPlaceSavesSpaceChecksIsSeen() throws {
        try scratch { dir in
            let url = try file(dir)
            let shown = try #require(DiskStamp.of(url))
            #expect(shown.digest == nil)
            #expect(Darwin.chmod(dir.path, 0o555) == 0)
            var faults = DocumentWrite.Faults()
            faults.beforeSpaceChecks = { self.editKeepingDate(url, Self.theirs) }
            #expect(throws: (any Error).self) { try DocumentWrite.write(Data("my edit\n".utf8), to: url, faults: faults, expecting: shown) }
            #expect(try Data(contentsOf: url) == Data(Self.theirs.utf8))
            let now = try #require(DiskStamp.of(url))
            _ = try DocumentWrite.write(Data("my edit\n".utf8), to: url, expecting: now)
            #expect(try Data(contentsOf: url) == Data("my edit\n".utf8), "nothing in between: written")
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

    /// A stamp with no change time is compared as before; what a session from before 0.7.5 gets is in RestoredStampTests.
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
