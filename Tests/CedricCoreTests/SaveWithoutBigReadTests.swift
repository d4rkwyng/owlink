import Foundation
import Testing
@testable import CedricCore

/// What ⌘S may settle without reading a big file on the main thread: a
/// clean tab's comparison left to the background (A), a file that was gone
/// when ⌘S looked (B), and a late touch the writer refuses (C).
@Suite(.timeLimit(.minutes(2))) struct SaveWithoutBigReadTests {
    private func scratch(_ body: (URL) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bigread-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try body(dir)
    }

    private func later(_ edited: EditedState = EditedState(), changed: Bool = false, missing: Bool = false, saveFailed: Bool = false,
                       reloadFailed: Bool = false) -> Bool {
        CleanSave.comparesLater(edited: edited, changedOnDisk: changed, missingOnDisk: missing, saveFailed: saveFailed, reloadFailed: reloadFailed)
    }

    // MARK: A

    @Test func aCleanTabLeavesABigComparisonToTheBackground_FIXA() {
        #expect(later())
    }

    @Test func aFailedReloadIsAlwaysChecked_FIXA() { #expect(!later(reloadFailed: true)) }
    @Test func aFailedSaveIsAlwaysChecked_FIXA() { #expect(!later(saveFailed: true)) }
    @Test func aKnownChangeIsAlwaysChecked_FIXA() { #expect(!later(changed: true)) }
    @Test func aMissingFileIsAlwaysChecked_FIXA() { #expect(!later(missing: true)) }

    @Test func unsavedEditsAndKeepMineAreAlwaysChecked_FIXA() {
        var typed = EditedState()
        typed.saved("a" as NSString, breaks: nil, ending: .lf, encoding: .utf8)
        typed.textChanged(to: "ab" as NSString)
        #expect(typed.isDirty && !later(typed))
        // Kept, then the text typed back to what it was.
        var kept = EditedState()
        kept.saved("a" as NSString, breaks: nil, ending: .lf, encoding: .utf8)
        kept.keepMine()
        kept.textChanged(to: "a" as NSString)
        #expect(kept.isDirty && !later(kept))
        var session = EditedState()
        session.forceDirty()
        #expect(!later(session))
    }

    @Test func wiredInTheApp_FIXA() throws {
        let controller = try source("EditorWindowController.swift"), document = try source("EditorDocument.swift")
        #expect(controller.contains("if doc.comparesLater {\n                reloadIfChangedOnDisk(inBackground: true, for: DiskCheck.isEvicted(url) ? .look : .save)\n                return true"))
        #expect(document.contains("saveFailed: failedSaveStamp != nil, reloadFailed: reloadFailed"))
        #expect(document.contains("changedOnDisk: changedOnDisk, missingOnDisk: missingOnDisk,"))
        // Every way a reload can fail: refused, unreadable, and the background's.
        #expect(controller.components(separatedBy: "doc.reloadFailed = true").count == 4)
        #expect(document.contains("func markSaved() {") && document.contains("reloadFailed = false; missingOnDisk = false"))
    }

    private func source(_ name: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent("Sources/CedricApp/\(name)"), encoding: .utf8)
    }

    // MARK: B

    /// Gone when ⌘S looks, back before the write: refused, whatever it
    /// holds. The next ⌘S compares it: the same file saves, another asks.
    @Test(arguments: [true, false]) func aFileThatComesBackBeforeTheWriteIsRefused_FIXB(same: Bool) throws {
        try scratch { dir in
            let url = dir.appendingPathComponent("note.txt"), away = dir.appendingPathComponent("away.txt")
            try Data("theirs\n".utf8).write(to: url)
            let known = try #require(try DocumentRead.read(url).1)
            try FileManager.default.moveItem(at: url, to: away)
            let check = DiskCheck.run(known: known, at: url, for: .save)
            #expect(check.status == .missing && check.seen == nil)
            if same { try FileManager.default.moveItem(at: away, to: url) } else { try Data("THEIRS\n".utf8).write(to: url) }
            let back = try Data(contentsOf: url)
            #expect(throws: (any Error).self) {
                try DocumentWrite.write(Data("mine\n".utf8), to: url, expecting: check.expected, seen: check.seen)
            }
            #expect(try Data(contentsOf: url) == back, "its bytes survive")
            let next = DiskCheck.run(known: known, at: url, for: .save)
            #expect(next.status == (same ? .same : .changed))
            guard same else { return }
            _ = try DocumentWrite.write(Data("mine\n".utf8), to: url, expecting: next.expected, seen: next.seen)
            #expect(try Data(contentsOf: url) == Data("mine\n".utf8))
        }
    }

    /// Still gone: written back, as before.
    @Test func aFileThatStaysGoneIsWritten_GUARDB() throws {
        try scratch { dir in
            let url = dir.appendingPathComponent("note.txt")
            try Data("theirs\n".utf8).write(to: url)
            let known = try #require(try DocumentRead.read(url).1)
            try FileManager.default.removeItem(at: url)
            let check = DiskCheck.run(known: known, at: url, for: .save)
            _ = try DocumentWrite.write(Data("mine\n".utf8), to: url, expecting: check.expected, seen: check.seen)
            #expect(try Data(contentsOf: url) == Data("mine\n".utf8))
        }
    }

    /// The folder is gone too (an unmounted volume): an error, and nothing
    /// is made in its place.
    @Test func aMissingFolderFailsAndMakesNothing_GUARDB() throws {
        try scratch { dir in
            let volume = dir.appendingPathComponent("volume"), url = volume.appendingPathComponent("note.txt")
            try FileManager.default.createDirectory(at: volume, withIntermediateDirectories: true)
            try Data("theirs\n".utf8).write(to: url)
            let known = try #require(try DocumentRead.read(url).1)
            try FileManager.default.moveItem(at: volume, to: dir.appendingPathComponent("unmounted"))
            let check = DiskCheck.run(known: known, at: url, for: .save)
            #expect(check.status == .missing && check.seen == nil)
            #expect(throws: (any Error).self) {
                try DocumentWrite.write(Data("mine\n".utf8), to: url, expecting: check.expected, seen: check.seen)
            }
            #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["unmounted"])
            #expect(try Data(contentsOf: dir.appendingPathComponent("unmounted/note.txt")) == Data("theirs\n".utf8))
        }
    }

    /// The tab keeps its text as unsaved when such a save fails, clean or not.
    @Test func aFailedSaveOfAMissingFileLeavesTheTabUnsaved_FIXB() throws {
        let plan = DiskLossGuard.afterFailedSaveOfMissing()
        #expect(plan.markUnsaved && plan.schedulesSessionSave)
        let controller = try source("EditorWindowController.swift")
        #expect(controller.contains("write(to: url, expecting: check.expected, seen: check.seen)"))
        #expect(controller.contains("if !saved, check.seen == nil { failedToSaveMissing(url) }"))
    }

    // MARK: C

    private final class Reads: @unchecked Sendable { var count = 0 }

    /// Touched after ⌘S looked: refused before its bytes are read. Without
    /// `seen`, the bytes decide, as before.
    @Test func aLateTouchIsRefusedWithoutReadingTheFile_FIXC() throws {
        try scratch { dir in
            let url = dir.appendingPathComponent("note.txt"), reads = Reads()
            try Data("theirs\n".utf8).write(to: url)
            let known = try #require(try DocumentRead.read(url).1)
            let check = DiskCheck.run(known: known, at: url, for: .save)
            #expect(check.status == .same)
            // Another change time, the same bytes (a tag, a chmod).
            let before = try #require(known.changeTime)
            for _ in 0..<1000 where DiskStamp.of(url)?.changeTime == before { #expect(chmod(url.path, 0o600) == 0) }
            try #require(DiskStamp.of(url)?.changeTime != before)
            try DiskContent.$willRead.withValue(DiskContent.WillRead { reads.count += 1 }) {
                #expect(throws: (any Error).self) {
                    try DocumentWrite.write(Data("mine\n".utf8), to: url, expecting: check.expected, seen: check.seen)
                }
                #expect(reads.count == 0)
                #expect(try Data(contentsOf: url) == Data("theirs\n".utf8))
                _ = try DocumentWrite.write(Data("mine\n".utf8), to: url, expecting: check.expected)
                #expect(reads.count == 1)
            }
            #expect(try Data(contentsOf: url) == Data("mine\n".utf8))
        }
    }

    // MARK: The combined review

    /// ⌘S on a big file passes no `later`: the save must not be its argument.
    @Test func theSaveRunsWithoutAnyoneWaitingForIt_FIXR5() throws {
        let controller = try source("EditorWindowController.swift")
        #expect(controller.contains("let saved = self.save(to: url, checked: check)\n                             later?(saved)"))
        #expect(controller.range(of: #"later\?\([^)]*\("#, options: .regularExpression) == nil, "an optional call's argument may never run")
    }

    /// Keep Mine keeps the text over the version seen at the click only.
    @Test func keepMineIsAboutTheVersionAtTheClick_FIXR1() throws {
        try scratch { dir in
            let url = dir.appendingPathComponent("note.txt")
            try Data("theirs\n".utf8).write(to: url)
            let clicked = DiskStamp.of(url)
            #expect(DiskCheck.keeps(clicked: clicked, read: DiskCheck.snapshot(url)))
            try Data("THEIRS, MORE\n".utf8).write(to: url)
            #expect(!DiskCheck.keeps(clicked: clicked, read: DiskCheck.snapshot(url)))
            // The same size and date: the change time tells.
            var read = DiskCheck.snapshot(url)
            let now = DiskStamp.of(url)
            read.changeTime = DiskStamp.ChangeTime(sec: 1, nsec: 1)
            #expect(now == read && !DiskCheck.keeps(clicked: now, read: read))
            #expect(!DiskCheck.keeps(clicked: nil, read: read))
        }
        let change = try source("DiskChange.swift")
        #expect(change.contains("guard DiskCheck.keeps(clicked: clicked, read: stamp) else"))
        // Keep Mine: unsaved before the file is read.
        #expect(change.contains("        let clicked = DiskStamp.of(url)\n        keepTextUnsaved()\n        if let stamp = DiskCheck.snapshotWithoutBigRead(url) {"))
    }

    /// Where the change time says nothing, the look a clean tab's ⌘S leaves
    /// to the background compares the bytes.
    @Test func theDeferredLookComparesOnAnyVolume_FIXR6() throws {
        try scratch { dir in
            let url = dir.appendingPathComponent("note.txt")
            try Data("theirs\n".utf8).write(to: url)
            let known = try #require(try DocumentRead.read(url).1)
            #expect(DiskCheck.quickLook(known: known, at: url, for: .save, trustsChangeTime: false) == nil)
            #expect(DiskCheck.quickLook(known: known, at: url, for: .save, trustsChangeTime: true)?.status == .same)
            #expect(DiskCheck.quickLook(known: known, at: url, trustsChangeTime: false)?.status == .same, "noticing a change reads nothing")
        }
    }

    /// Tagged while the conflict sheet's snapshot reads it: read again.
    @Test func aSnapshotOfATouchedFileHasItsDigest_FIXR8() throws {
        try scratch { dir in
            let url = dir.appendingPathComponent("note.txt"), reads = Reads()
            try Data("theirs\n".utf8).write(to: url)
            let shown = DiskContent.$willRead.withValue(DiskContent.WillRead {
                reads.count += 1
                if reads.count == 1 { _ = chmod(url.path, 0o600) }
            }) { DiskCheck.snapshot(url) }
            #expect(reads.count == 2 && shown.digest == ContentHasher.digest(of: Data("theirs\n".utf8)))
            #expect(DiskCheck.run(known: shown, at: url, for: .save).status == .same)
        }
    }

    /// A fix within one line records no bookmarks: its undo leaves alone
    /// the ones set since.
    @Test func anEditWithinALineNeedsNoBookmarkRecord_FIXR9() throws {
        #expect(!Bookmarks.canMove(replacing: "teh", with: "the") && !Bookmarks.canMove(replacing: "", with: ""))
        #expect(Bookmarks.canMove(replacing: "a\nb", with: "a b") && Bookmarks.canMove(replacing: "a b", with: "a\nb"))
        #expect(try source("EditingFeatures.swift").contains("(bookmarks ?? (!moves ? nil"))
    }

    /// A link pointed at a big file and back, with Follow on and off in
    /// between: the stamp is the same again, the text was replaced since.
    /// The read of the other file must not be taken (in the app:
    /// CEDRIC_CHECK=diskconflict).
    @Test func aReadFromBeforeTheTextWasReplacedIsDropped_FIXR7() throws {
        try scratch { dir in
            let a = dir.appendingPathComponent("a.txt"), b = dir.appendingPathComponent("b.txt"), link = dir.appendingPathComponent("link.txt")
            try Data("first\n".utf8).write(to: a)
            try Data("other\n".utf8).write(to: b)
            func point(at target: URL) throws {
                try? FileManager.default.removeItem(at: link)
                try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
            }
            try point(at: a)
            let before = try #require(DiskStamp.of(link))
            let ticket = DiskCheck.Ticket(url: link, stamp: before, replacements: 3)
            try point(at: b)
            #expect(!ticket.holds(url: link, stamp: try #require(DiskStamp.of(link)), replacements: 3))
            try point(at: a)
            let back = try #require(DiskStamp.of(link))
            #expect(back.isExactly(before) && ticket.holds(url: link, stamp: back, replacements: 3))
            #expect(!ticket.holds(url: link, stamp: back, replacements: 4))
        }
        let controller = try source("EditorWindowController.swift")
        #expect(controller.components(separatedBy: "replacements: doc.bufferReplacements)").count == 3)
        #expect(controller.components(separatedBy: "ticket.holds(url: self.doc.fileURL, stamp: self.doc.diskStamp, replacements: self.doc.bufferReplacements) else { return }").count == 3)
    }

    // MARK: The second review

    /// A small file written again while Keep Mine reads it: the read is of
    /// the newer version, which nobody has seen.
    @Test func keepMineOnASmallFileIsAboutTheClickToo_FIXS1A() throws {
        try scratch { dir in
            let url = dir.appendingPathComponent("note.txt"), reads = Reads()
            try Data("theirs\n".utf8).write(to: url)
            let clicked = DiskStamp.of(url)
            let read = DiskContent.$willRead.withValue(DiskContent.WillRead {
                reads.count += 1
                if reads.count == 1 { try? Data("newer, longer\n".utf8).write(to: url) }
            }) { DiskCheck.snapshotWithoutBigRead(url) }
            let stamp = try #require(read)
            #expect(reads.count >= 1 && !DiskCheck.keeps(clicked: clicked, read: stamp))
            // Gone at the click and still gone: kept, as before.
            try FileManager.default.removeItem(at: url)
            #expect(DiskCheck.keeps(clicked: DiskStamp.of(url), read: DiskCheck.snapshot(url)))
            try Data("back\n".utf8).write(to: url)
            #expect(!DiskCheck.keeps(clicked: nil, read: DiskCheck.snapshot(url)))
        }
        let change = try source("DiskChange.swift")
        #expect(change.contains("if let stamp = DiskCheck.snapshotWithoutBigRead(url) {\n            guard DiskCheck.keeps(clicked: clicked, read: stamp) else"))
        #expect(change.components(separatedBy: "guard DiskCheck.keeps(clicked: clicked, read: stamp) else").count == 3)
    }

    /// What the app tells EditedState about a missing file (the decision
    /// itself: EditedIndicatorTests).
    @Test func wiredInTheApp_FIXS3S5() throws {
        let document = try source("EditorDocument.swift"), change = try source("DiskChange.swift"), controller = try source("EditorWindowController.swift")
        // The conflict sheet's Keep, before anything can fail; Keep Open; a save that failed.
        #expect(change.contains("keepTextUnsaved()\n        guard let check = DiskCheck.runWithoutBigRead(known: shown, at: url, for: .save) else {"))
        #expect(change.contains("(Self.missingKeep, { [weak self] in\n                if !held { self?.doc.keepTextOfMissing() }\n"))
        #expect(controller.contains("if !saved, doc.missingOnDisk { doc.keepTextOfMissing() }"))
        // The look says which file is back.
        #expect(controller.contains("if doc.missingOnDisk { fileCameBack(unchanged: true) }"))
        #expect(controller.contains("if doc.missingOnDisk { fileCameBack(unchanged: false, refresh: false) }"))
        #expect(document.contains("updateEdited { $0.fileIsBack(unchanged: unchanged) }"))
    }

    /// A tab with edits is marked too when its file goes: nothing in the app skips it. Only a
    /// held binary file's tab is left out (astra-580): it is read-only, so it has no edits.
    @Test func wiredInTheApp_FIXM6() throws {
        let document = try source("EditorDocument.swift"), change = try source("DiskChange.swift")
        #expect(document.contains("func markDirtyForMissing() -> Bool {\n        var became = false\n        updateEdited { became = $0.fileWentMissing() }\n"))
        #expect(change.contains("doc.missingOnDisk = true\n        showMissingBar()\n"))
        #expect(change.contains("let held = binaryBlocksSave\n        if !held, doc.markDirtyForMissing() {\n"))
        // Allow Editing: the shown text is the tab's own from then on, so it is marked then.
        let controller = try source("EditorWindowController.swift")
        #expect(controller.contains("if oldValue != nil, binary == .editable, doc.missingOnDisk { showMissingBar() }"))
    }

    /// A plain look that saw nothing doesn't drop a save's comparison that
    /// is still running; one that saw something does.
    @Test func aWeakerLookLeavesASavesComparisonAlone_FIXS4B() throws {
        #expect(!DiskCheck.counts(.same, for: .look, during: .save))
        #expect(DiskCheck.counts(.changed, for: .look, during: .save) && DiskCheck.counts(.missing, for: .look, during: .save))
        #expect(DiskCheck.counts(.same, for: .save, during: .save))
        #expect(DiskCheck.counts(.same, for: .look, during: .look) && DiskCheck.counts(.same, for: .look, during: nil))
        let controller = try source("EditorWindowController.swift")
        #expect(controller.contains("guard doc.missingOnDisk || DiskCheck.counts(quick.status, for: purpose, during: comparingFor) else { return }\n                diskLooks += 1"))
        #expect(controller.contains("comparingFor = purpose\n") && controller.contains("self.comparingFor = nil\n"))
    }
}
