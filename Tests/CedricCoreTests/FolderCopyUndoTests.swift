import Foundation
import Testing
@testable import CedricCore

/// astra-27 undo round: Undo Copy trashes only what the copy created. Each
/// copied item is recorded with its file identity (device, inode, birth time)
/// when it is made; undo checks it and, on any mismatch, leaves that item alone.
@Suite(.offPool) struct FolderCopyUndoTests {
    private static func tempDir() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("cedric-copyundo-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    private static func file(_ dir: URL, _ name: String, _ text: String) throws -> URL {
        let u = dir.appendingPathComponent(name)
        try Data(text.utf8).write(to: u)
        return u
    }

    /// (a) Copy, rename a finished item, put a different file at its old name,
    /// then Undo Copy: the new file is not among the items to trash, and the
    /// check names what it left alone. The renamed item is left alone too:
    /// undo never follows a moved item by path.
    @Test func undoCopyLeavesAReplacedNameAlone_FIX() async throws {
        let fm = FileManager.default
        let root = try Self.tempDir()
        defer { try? fm.removeItem(at: root) }
        let src = root.appendingPathComponent("src", isDirectory: true)
        let dst = root.appendingPathComponent("dst", isDirectory: true)
        try fm.createDirectory(at: src, withIntermediateDirectories: true)
        try fm.createDirectory(at: dst, withIntermediateDirectories: true)
        let a = FolderMove.Step(source: try Self.file(src, "a.txt", "copied a"), destination: dst.appendingPathComponent("a.txt"), isDirectory: false)
        let b = FolderMove.Step(source: try Self.file(src, "b.txt", "copied b"), destination: dst.appendingPathComponent("b.txt"), isDirectory: false)
        let rec = await FolderMove.copyRecorded([a, b])
        #expect(rec.created.map(\.step) == [a, b])
        try fm.moveItem(at: a.destination, to: dst.appendingPathComponent("a-renamed.txt"))
        let intruder = try Self.file(dst, "a.txt", "somebody else's file")
        let check = FolderMove.verifyForUndo(rec.created)
        #expect(check.safe.map(\.step) == [b], "safe to trash: \(check.safe.map(\.step.destination.lastPathComponent))")
        #expect(check.leftAlone == [FolderMove.LeftAlone(step: a, reason: .replaced)])
        #expect(try Data(contentsOf: intruder) == Data("somebody else's file".utf8))
    }

    /// (b) A step whose destination something else filled before the step
    /// started is not ours: it is not recorded, not reported as a partial, and
    /// its content is untouched, whether the batch is cancelled or not.
    @Test func aDestinationFilledByAnotherIsNotOurPartial_FIX() async throws {
        let fm = FileManager.default
        let root = try Self.tempDir()
        defer { try? fm.removeItem(at: root) }
        let src = root.appendingPathComponent("src", isDirectory: true)
        let dst = root.appendingPathComponent("dst", isDirectory: true)
        try fm.createDirectory(at: src, withIntermediateDirectories: true)
        try fm.createDirectory(at: dst, withIntermediateDirectories: true)
        let step = FolderMove.Step(source: try Self.file(src, "report.txt", "mine"), destination: dst.appendingPathComponent("report.txt"), isDirectory: false)
        let other = try Self.file(dst, "report.txt", "someone else's report")

        let task = Task {
            while !Task.isCancelled { await Task.yield() }   // cancelled before copyRecorded starts, always
            return await FolderMove.copyRecorded([step])
        }
        task.cancel()
        let cancelled = await task.value
        #expect(cancelled.outcome.cancelled == [step])
        #expect(cancelled.created.isEmpty, "recorded as ours: \(cancelled.created.count)")
        #expect(FolderMove.partials(of: cancelled).isEmpty)

        let plain = await FolderMove.copyRecorded([step])
        #expect(plain.outcome.done.isEmpty && plain.outcome.firstError != nil)
        #expect(plain.created.isEmpty)
        #expect(try Data(contentsOf: other) == Data("someone else's report".utf8))
    }

    /// (c) A copy cut off midway (the folder was closed) is reported as a
    /// partial from our own record, with the identity of the folder it made,
    /// and Undo Copy can still check and trash exactly that folder.
    /// The cancel comes from the copy's item counter, not a timer.
    @Test func aCopyCutOffMidwayIsReportedAndStillUndoable_FIX() async throws {
        let fm = FileManager.default
        let root = try Self.tempDir()
        defer { try? fm.removeItem(at: root) }
        let tree = root.appendingPathComponent("tree", isDirectory: true)
        try fm.createDirectory(at: tree, withIntermediateDirectories: true)
        for d in 0..<6 {
            let dir = tree.appendingPathComponent("d\(d)", isDirectory: true)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            for i in 0..<60 { _ = try Self.file(dir, "f\(i).txt", "x") }
        }
        let dst = root.appendingPathComponent("dst", isDirectory: true)
        try fm.createDirectory(at: dst, withIntermediateDirectories: true)
        let step = FolderMove.Step(source: tree, destination: dst.appendingPathComponent("tree", isDirectory: true), isDirectory: true)
        let rec = await FolderMove.copyRecorded([step], cancelAfterItems: 25)
        #expect(rec.outcome.cancelled == [step], "cancelled: \(rec.outcome.cancelled.count) done: \(rec.outcome.done.count)")
        #expect(FolderMove.partials(of: rec) == [step])
        #expect(rec.created.count == 1 && rec.created.first?.complete == false)
        #expect(rec.created.first?.identity == FileIdentity.of(step.destination))
        let check = FolderMove.verifyForUndo(rec.created)
        #expect(check.safe.map(\.step) == [step] && check.leftAlone.isEmpty)
    }

    /// A normal Undo Copy still offers exactly what was copied: two files and
    /// a folder, nothing else in the destination.
    @Test func normalUndoCopyTrashesExactlyWhatWasCopied_GUARD() async throws {
        let fm = FileManager.default
        let root = try Self.tempDir()
        defer { try? fm.removeItem(at: root) }
        let src = root.appendingPathComponent("src", isDirectory: true)
        let dst = root.appendingPathComponent("dst", isDirectory: true)
        let folder = src.appendingPathComponent("folder", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try fm.createDirectory(at: dst, withIntermediateDirectories: true)
        _ = try Self.file(folder, "inner.txt", "i")
        let steps = [
            FolderMove.Step(source: try Self.file(src, "a.txt", "a"), destination: dst.appendingPathComponent("a.txt"), isDirectory: false),
            FolderMove.Step(source: folder, destination: dst.appendingPathComponent("folder", isDirectory: true), isDirectory: true),
            FolderMove.Step(source: try Self.file(src, "b.txt", "b"), destination: dst.appendingPathComponent("b.txt"), isDirectory: false),
        ]
        let bystander = try Self.file(dst, "bystander.txt", "mine")
        let rec = await FolderMove.copyRecorded(steps)
        #expect(rec.outcome.done == steps && rec.created.map(\.step) == steps && rec.created.allSatisfy(\.complete))
        let check = FolderMove.verifyForUndo(rec.created)
        #expect(check.safe.map(\.step) == steps)
        #expect(check.leftAlone.isEmpty)
        #expect(!check.safe.map(\.step.destination).contains(bystander))
        #expect(FolderMove.partials(of: rec).isEmpty)
    }

    /// An item that is gone is reported as missing, never replaced by a path guess.
    @Test func aMissingCopyIsReportedNotGuessed_GUARD() async throws {
        let fm = FileManager.default
        let root = try Self.tempDir()
        defer { try? fm.removeItem(at: root) }
        let src = root.appendingPathComponent("src", isDirectory: true)
        let dst = root.appendingPathComponent("dst", isDirectory: true)
        try fm.createDirectory(at: src, withIntermediateDirectories: true)
        try fm.createDirectory(at: dst, withIntermediateDirectories: true)
        let step = FolderMove.Step(source: try Self.file(src, "a.txt", "a"), destination: dst.appendingPathComponent("a.txt"), isDirectory: false)
        let rec = await FolderMove.copyRecorded([step])
        try fm.removeItem(at: step.destination)
        let check = FolderMove.verifyForUndo(rec.created)
        #expect(check.safe.isEmpty)
        #expect(check.leftAlone == [FolderMove.LeftAlone(step: step, reason: .missing)])
    }

    /// An exists error that names the source, the destination itself, or no
    /// path at all is read as "someone else's item is at the destination", so
    /// it is never claimed as our partial. Only a path inside the destination
    /// (a clash among a created folder's children) is read as ours.
    @Test func existsErrorsClaimTheDestinationOnlyForChildClashes_GUARD() {
        let dest = URL(fileURLWithPath: "/tmp/dst/report", isDirectory: true)
        func err(_ info: [String: Any], _ code: Int = NSFileWriteFileExistsError) -> NSError {
            NSError(domain: NSCocoaErrorDomain, code: code, userInfo: info)
        }
        #expect(FolderMove.isExistsOnDestination(err([NSFilePathErrorKey: "/tmp/src/report"]), dest))
        #expect(FolderMove.isExistsOnDestination(err([NSFilePathErrorKey: "/tmp/src/report", "NSDestinationFilePath": "/tmp/dst/report"]), dest))
        #expect(FolderMove.isExistsOnDestination(err([:]), dest))
        #expect(FolderMove.isExistsOnDestination(err([NSURLErrorKey: URL(fileURLWithPath: "/tmp/dst/report")]), dest))
        // A path outside the destination among those named: not claimed either.
        #expect(FolderMove.isExistsOnDestination(err([NSFilePathErrorKey: "/tmp/src/report/Readme", "NSDestinationFilePath": "/tmp/dst/report/Readme"]), dest))
        #expect(!FolderMove.isExistsOnDestination(err(["NSDestinationFilePath": "/tmp/dst/report/Readme"]), dest))
        #expect(!FolderMove.isExistsOnDestination(err([:], NSFileReadNoPermissionError), dest))
    }
}
