import XCTest
import UIKit
import CedricCore

/// Cancelling the open of a big file never writes to the user's file: a
/// document whose read was cancelled has no unsaved changes, and closing or
/// autosaving it leaves the file's bytes and modification time as they were.
/// (UIDocument.close saves if the document says it has changes, so any path
/// that counted the half-loaded or empty document as changed would write an
/// empty file over the user's.)
@MainActor
final class CancelledOpenSafetyTests: XCTestCase {
    private var urls: [URL] = []

    override func tearDown() async throws {
        for url in urls { try? FileManager.default.removeItem(at: url) }
        urls = []
        DocumentOpening.outcomeForTests = nil
        DocumentOpening.readForTests = nil
    }

    /// A text file of `megabytes` MB (decimal) in a temp folder, dated well in the past.
    private func bigFile(megabytes: Int = 20) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cancel-\(UUID().uuidString).txt")
        urls.append(url)
        var chunk = Data()
        var n = 0
        while chunk.count < 1_000_000 { chunk.append(Data("line \(n): the quick brown owl jumps over the lazy dog\n".utf8)); n += 1 }
        XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: nil))
        let handle = try FileHandle(forWritingTo: url)
        for _ in 0..<megabytes { try handle.write(contentsOf: chunk) }
        try handle.close()
        let past = Date(timeIntervalSinceNow: -86_400)
        try FileManager.default.setAttributes([.modificationDate: past], ofItemAtPath: url.path)
        return url
    }

    /// Bytes digest-free: the bytes themselves would be 20 MB, which is fine to hold once.
    private struct Fingerprint: Equatable {
        let data: Data
        let mtimeSec: Int
        let mtimeNsec: Int
        let size: Int
        let inode: UInt64
    }

    private func fingerprint(_ url: URL) throws -> Fingerprint {
        var st = stat()
        XCTAssertEqual(stat(url.path, &st), 0)
        return Fingerprint(data: try Data(contentsOf: url), mtimeSec: Int(st.st_mtimespec.tv_sec),
                           mtimeNsec: Int(st.st_mtimespec.tv_nsec), size: Int(st.st_size), inode: UInt64(st.st_ino))
    }

    private func wait(_ what: String, timeout: TimeInterval = 20, until done: () -> Bool) {
        let end = Date().addingTimeInterval(timeout)
        while !done(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertTrue(done(), "timed out: \(what)")
    }

    /// `close` on a document that never opened (a cancelled read) is not
    /// guaranteed to call its completion handler, so this waits for it up to
    /// 3 s without requiring it, then lets any save a close might have
    /// queued run. Returns whether the handler was called.
    @discardableResult
    private func closeAndSettle(_ doc: TextDocument) -> Bool {
        var closed: Bool?
        doc.close { closed = $0 }
        let end = Date().addingTimeInterval(3)
        while closed == nil, Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        return closed != nil
    }

    /// Opens `url` with a LoadProgress cancelled once `cancelAtBytes` have been read.
    private func openCancelled(_ url: URL, cancelAtBytes: Int) -> (TextDocument, Bool, LoadProgress) {
        let doc = TextDocument(fileURL: url)
        let progress = LoadProgress()
        progress.onAdvanceForTests = { [progress] done, _ in if done >= cancelAtBytes { progress.cancel() } }
        doc.loadProgress = progress
        var result: Bool?
        doc.open { result = $0 }
        wait("open to finish") { result != nil }
        return (doc, result ?? true, progress)
    }

    func testCancelledReadLeavesNoUnsavedChangesAndNoText() throws {
        let url = try bigFile()
        let (doc, ok, progress) = openCancelled(url, cancelAtBytes: LoadProgress.readChunk)
        XCTAssertFalse(ok, "a cancelled read must not open")
        XCTAssertTrue(progress.isCancelled)
        XCTAssertLessThan(progress.bytesDone, progress.bytesTotal, "the cancel landed mid-read")
        XCTAssertFalse(doc.hasUnsavedChanges)
        XCTAssertEqual(doc.text, "", "nothing from a cancelled read is kept")
        XCTAssertNil(doc.firstUnsavedEdit)
    }

    func testClosingACancelledDocumentLeavesTheFileBytesAndMtimeUnchanged() throws {
        let url = try bigFile()
        let before = try fingerprint(url)
        let (doc, _, _) = openCancelled(url, cancelAtBytes: LoadProgress.readChunk)
        XCTAssertFalse(doc.hasUnsavedChanges)
        closeAndSettle(doc)
        let after = try fingerprint(url)
        XCTAssertEqual(after.size, before.size, "size changed")
        XCTAssertEqual(after.mtimeSec, before.mtimeSec, "mtime changed")
        XCTAssertEqual(after.mtimeNsec, before.mtimeNsec, "mtime changed")
        XCTAssertEqual(after.inode, before.inode, "file replaced")
        XCTAssertTrue(after.data == before.data, "bytes changed")
        XCTAssertFalse(doc.hasUnsavedChanges)
    }

    func testAutosaveOfACancelledDocumentWritesNothing() throws {
        let url = try bigFile()
        let before = try fingerprint(url)
        let (doc, _, _) = openCancelled(url, cancelAtBytes: LoadProgress.readChunk)
        // What the app going to the background does.
        var saved: Bool?
        doc.autosave { saved = $0 }
        wait("autosave to finish") { saved != nil }
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        let after = try fingerprint(url)
        XCTAssertTrue(after == before, "autosave of a cancelled document changed the file")
    }

    func testCancelWhileTheLastChunkIsInStillWritesNothing() throws {
        // The cancel arrives with the final report: all bytes read, none kept.
        let url = try bigFile(megabytes: 9)
        let before = try fingerprint(url)
        let (doc, ok, _) = openCancelled(url, cancelAtBytes: 9_000_000)
        XCTAssertFalse(ok)
        XCTAssertFalse(doc.hasUnsavedChanges)
        XCTAssertEqual(doc.text, "")
        closeAndSettle(doc)
        XCTAssertTrue(try fingerprint(url) == before)
    }

    func testDocumentOpeningReportsCancelledAndTheFileIsUntouched() throws {
        let url = try bigFile()
        let before = try fingerprint(url)
        let progress = LoadProgress()
        progress.onAdvanceForTests = { [progress] done, _ in if done >= LoadProgress.readChunk { progress.cancel() } }
        var outcome: DocumentOpening.Outcome?
        DocumentOpening.open(url, binaryOK: false, expecting: nil, progress: progress) { outcome = $0 }
        wait("outcome") { outcome != nil }
        guard case .cancelled? = outcome else { return XCTFail("expected .cancelled, got \(String(describing: outcome))") }
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        XCTAssertTrue(try fingerprint(url) == before)
    }

    /// Cancel pressed when the read had just finished: the private copy of the file, kept for
    /// Revert, goes with the document. It stayed until the next launch.
    func testCancelAfterTheReadLeavesNoPrivateCopy() throws {
        let url = try bigFile(megabytes: 1)
        let before = try fingerprint(url)
        let progress = LoadProgress()
        var read: TextDocument?
        var kept = false
        DocumentOpening.readForTests = { doc in
            read = doc
            kept = doc.openedBytes() != nil
            progress.cancel()
        }
        var cancelled: Bool?
        DocumentOpening.open(url, binaryOK: false, expecting: nil, progress: progress) {
            if case .cancelled = $0 { cancelled = true } else { cancelled = false }
        }
        wait("outcome") { cancelled != nil }
        XCTAssertEqual(cancelled, true)
        XCTAssertTrue(kept, "the read must have kept its copy, or this proves nothing")
        let doc = try XCTUnwrap(read)
        wait("the document to close") { doc.documentState.contains(.closed) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        XCTAssertNil(doc.openedBytes(), "the private copy was left behind")
        XCTAssertTrue(try fingerprint(url) == before)
    }

    func testAFullyLoadedUneditedDocumentClosesWithoutWriting() throws {
        // The other half of "cancelled after the read finished": a loaded
        // document with no edit has no changes either, so its close writes nothing.
        let url = try bigFile(megabytes: 17)
        let before = try fingerprint(url)
        let doc = TextDocument(fileURL: url)
        doc.loadProgress = LoadProgress()
        var opened: Bool?
        doc.open { opened = $0 }
        wait("open to finish") { opened != nil }
        XCTAssertEqual(opened, true)
        XCTAssertFalse(doc.text.isEmpty)
        XCTAssertFalse(doc.hasUnsavedChanges)
        var closed: Bool?
        doc.close { closed = $0 }
        wait("close to finish") { closed != nil }
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        XCTAssertTrue(try fingerprint(url) == before)
    }

    #if DEBUG
    func testTheOpenPaceFlagIsHonoredOnlyWhenEnabled() {
        XCTAssertEqual(TestLaunch.openPace(arguments: ["-OwlinkOpenPaceMs", "150"], enabled: true), 0.15, accuracy: 1e-9)
        XCTAssertEqual(TestLaunch.openPace(arguments: ["-OwlinkOpenPaceMs", "150"], enabled: false), 0)
        XCTAssertEqual(TestLaunch.openPace(arguments: ["-OwlinkOpenPaceMs"], enabled: true), 0)
        XCTAssertEqual(TestLaunch.openPace(arguments: [], enabled: true), 0)
    }

    func testMakeBigFileNeverOverwrites() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mk-\(UUID().uuidString).txt")
        urls.append(url)
        XCTAssertTrue(TestLaunch.makeBigFile(at: url, megabytes: 2))
        XCTAssertGreaterThan(try fingerprint(url).size, 1_900_000)
        let before = try fingerprint(url)
        XCTAssertFalse(TestLaunch.makeBigFile(at: url, megabytes: 3), "must not replace a file")
        XCTAssertTrue(try fingerprint(url) == before)
        XCTAssertEqual(TestLaunch.bigFileMegabytes(arguments: ["-OwlinkMakeBigFile", "200"]), 200)
        XCTAssertNil(TestLaunch.bigFileMegabytes(arguments: ["-OwlinkMakeBigFile", "0"]))
        XCTAssertNil(TestLaunch.bigFileMegabytes(arguments: ["-OwlinkMakeBigFile"]))
    }
    #endif
}
