import Foundation
import Testing
@testable import CedricCore

/// What ⌘S may settle without reading a big file on the main thread: a
/// clean tab's comparison left to the background (A), a file that was gone
/// when ⌘S looked (B), and a late touch the writer refuses (C).
@Suite struct SaveWithoutBigReadTests {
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
        #expect(controller.contains("if doc.comparesLater { reloadIfChangedOnDisk(inBackground: true); return true }"))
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
            while DiskStamp.of(url)?.changeTime == known.changeTime { #expect(chmod(url.path, 0o600) == 0) }
            try DiskContent.$willRead.withValue({ reads.count += 1 }) {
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
}
