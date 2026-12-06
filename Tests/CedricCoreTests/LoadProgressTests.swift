import Foundation
import Testing
@testable import CedricCore

/// A big file's open reports how far it has read and can be cancelled
/// (LoadProgress). Where a cancel lands is chosen from the progress report
/// itself (bytes read), never from a clock, and every bound is a ratio of
/// the file or a number of chunks.
@Suite(.offPool) struct LoadProgressTests {
    final class Tally: @unchecked Sendable {
        private let lock = NSLock()
        private var _reports: [Int] = []
        private var _afterCancel = 0
        private var cancelledAt: Int?
        func add(_ done: Int, cancelling p: LoadProgress?, atLeast limit: Int?) {
            lock.lock(); defer { lock.unlock() }
            if cancelledAt != nil { _afterCancel += 1 }
            _reports.append(done)
            if let limit, let p, done >= limit, cancelledAt == nil { cancelledAt = done; p.cancel() }
        }
        var reports: [Int] { lock.lock(); defer { lock.unlock() }; return _reports }
        var afterCancel: Int { lock.lock(); defer { lock.unlock() }; return _afterCancel }
    }

    static func tempFile(_ bytes: Data, name: String = "cedric-loadprogress") throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("big.log")
        try bytes.write(to: url)
        return url
    }

    static func log(bytes: Int) -> Data {
        let row = Data("2026-11-24T01:36:37Z INFO worker-7 request id=1234567 status=200 path=/api/v1/items/42\n".utf8)
        var d = Data(capacity: bytes + row.count)
        while d.count < bytes { d.append(row) }
        return d
    }

    static let size = 6 * LoadProgress.readChunk + 12_345

    // MARK: Progress

    @Test func reportsEveryChunkAndEndsAtTheWholeFile() throws {
        let bytes = Self.log(bytes: Self.size)
        let size = bytes.count
        let url = try Self.tempFile(bytes)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let p = LoadProgress(), tally = Tally()
        p.onAdvanceForTests = { done, _ in tally.add(done, cancelling: nil, atLeast: nil) }
        let (d, _) = try DocumentRead.read(url, forOpen: true, progress: p)
        let r = tally.reports
        #expect(d.text.utf8.count > 0)
        #expect(r == r.sorted(), "never goes backwards")
        #expect(r.last == size, "ends at the whole file")
        // Reads are capped at one chunk, so a cancel is seen within one:
        // at least size/chunk reports, none larger than a chunk apart.
        #expect(r.count >= size / LoadProgress.readChunk)
        let steps = zip([0] + r, r).map { $1 - $0 }
        #expect((steps.max() ?? 0) <= LoadProgress.readChunk, "no read bigger than one chunk")
        #expect(p.bytesTotal == size && p.phase == .preparing && p.fraction == nil,
                "all bytes in: preparing, no fraction")
    }

    @Test func fractionIsBytesOverTotalWhileReading() throws {
        let p = LoadProgress()
        #expect(p.fraction == nil, "unknown until the size is known")
        p.begin(total: 1000)
        p.advance(to: 250)
        #expect(p.fraction == 0.25)
        p.advance(to: 1000)
        #expect(p.fraction == 1)
        p.setPhase(.preparing)
        #expect(p.fraction == nil)
        p.begin(total: 0)
        #expect(p.fraction == nil, "an empty file has no fraction (no divide by zero)")
    }

    @Test func aReadWithProgressIsTheSameTextAsOneWithout() throws {
        // A 5 MB single line (large mode's other trigger) and a log: the
        // chunked read gives exactly the bytes the plain read does.
        let line = Data(String(repeating: "abcdefghijklmnopqrstuvwxyz0123456789", count: 150_000).utf8) // 5.4 MB, one line
        for bytes in [line, Self.log(bytes: Self.size)] {
            let url = try Self.tempFile(bytes)
            defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
            let plain = try DocumentRead.read(url, forOpen: true).0
            let withProgress = try DocumentRead.read(url, forOpen: true, progress: LoadProgress()).0
            #expect(plain.text == withProgress.text && plain.encoding == withProgress.encoding && plain.lineEnding == withProgress.lineEnding)
            #expect(Data(withProgress.text.utf8).count == bytes.count)
        }
        let index = LineIndex(String(decoding: line, as: UTF8.self) as NSString)
        #expect(LargeDocument.reason(for: index) == .longLine, "the 5 MB line is large-document mode")
    }

    // MARK: Cancel

    @Test func cancelStopsTheReadWithinAChunkAndKeepsNothing() throws {
        let original = Self.log(bytes: Self.size)
        let url = try Self.tempFile(original)
        let dir = url.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: dir) }
        let p = LoadProgress(), tally = Tally()
        let cancelAt = 2 * LoadProgress.readChunk
        p.onAdvanceForTests = { done, _ in tally.add(done, cancelling: p, atLeast: cancelAt) }
        #expect(throws: CocoaError.self) { _ = try DocumentRead.read(url, forOpen: true, progress: p) }
        do { _ = try DocumentRead.read(url, forOpen: true, progress: p) } catch {
            #expect(LoadProgress.isCancel(error), "a cancel is userCancelled, not an unreadable-file error")
        }
        let last = tally.reports.last ?? 0
        #expect(last >= cancelAt && last <= cancelAt + LoadProgress.readChunk, "stopped within one chunk of the cancel")
        #expect(Double(last) / Double(Self.size) < 0.5, "well short of the whole file (ratio, not time)")
        #expect(tally.afterCancel == 0, "no read after the cancel was set")
        // The file is as it was, and nothing was created next to it.
        #expect(try Data(contentsOf: url) == original)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["big.log"])
    }

    @Test func cancelBeforeTheFirstByteReadsNothing() throws {
        let url = try Self.tempFile(Self.log(bytes: Self.size))
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let p = LoadProgress()
        p.cancel()
        #expect(throws: CocoaError.self) { _ = try TextCodec.snapshotStamped(of: url, progress: p) }
        #expect(p.bytesDone == 0)
    }

    @Test func cancelAtTheLastByteStillDiscardsTheText() throws {
        // The bytes are all in when Cancel lands: no decode, no text.
        let bytes = Self.log(bytes: LoadProgress.readChunk + 10)
        let url = try Self.tempFile(bytes)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let p = LoadProgress(), tally = Tally()
        let total = bytes.count
        p.onAdvanceForTests = { done, _ in tally.add(done, cancelling: p, atLeast: total) }
        do {
            _ = try DocumentRead.read(url, forOpen: true, progress: p)
            Issue.record("a cancelled read returned text")
        } catch { #expect(LoadProgress.isCancel(error)) }
        #expect(tally.reports.last == total)
    }

    @Test func aBinaryBigFileCancelsToo() throws {
        // forOpen reads a binary's first 8 KB only; with a cancel set it still throws.
        var bytes = Data(repeating: 0, count: 10_000)
        bytes.append(Self.log(bytes: 100))
        let url = try Self.tempFile(bytes)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let p = LoadProgress()
        p.cancel()
        #expect(throws: CocoaError.self) { _ = try DocumentRead.read(url, forOpen: true, progress: p) }
    }

    // MARK: Words

    @Test func noticeNamesTheFileAndWarnsOnlyWhenLargeModeIsLikely() {
        let small = LoadProgress.notice(name: "a.log", bytes: LoadProgress.showBytes)
        #expect(small.title.contains("a.log") && small.detail == nil)
        let big = LoadProgress.notice(name: "huge.log", bytes: 200_000_000)
        #expect(big.title.contains("huge.log"))
        let detail = big.detail ?? ""
        #expect(detail.contains("200 MB") && detail.contains("large-document mode") && detail.contains("colors"))
        #expect(!detail.contains("colour") && !detail.contains("colour"), "US English")
    }

    @Test func statusTextSaysHowMuchIsRead() {
        #expect(LoadProgress.statusText(phase: .reading, done: 120_000_000, total: 212_000_000) == "Read 120 MB of 212 MB")
        #expect(LoadProgress.statusText(phase: .reading, done: 0, total: 0) == "Reading…")
        #expect(LoadProgress.statusText(phase: .preparing, done: 5, total: 5) == "Preparing the text…")
        #expect(LoadProgress.byteCountText(1_500_000_000) == "1.5 GB")
    }

    @Test func theSizesMatchTheMacsBackgroundOpenAndLargeMode() {
        #expect(LoadProgress.showBytes == 16 * 1024 * 1024)
        #expect(LoadProgress.largeModeBytes == LargeDocument.sizeThreshold)
        #expect(LoadProgress.readChunk < LoadProgress.showBytes, "a file that shows progress takes several reads")
    }
}
