import Foundation
import Testing
@testable import CedricCore

// In ImageStoreTests, which is serialized: its tests set ImageStore's static hooks (a failed
// write, for one), and a batch copied meanwhile would run into them.
extension ImageStoreTests {
    @Suite("ImageStore off-main batch import (astra-75)")
    struct ImageImportOffMainTests {
        private func makeTempDir() throws -> URL {
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("cedric-imgbatch-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            return dir
        }

        @Test("Copies multiple images off the main actor while main actor stays responsive")
        @MainActor
        func copiesOffMainActor() async throws {
            let root = try makeTempDir()
            defer { try? FileManager.default.removeItem(at: root) }
            let noteDir = root.appendingPathComponent("notes", isDirectory: true)
            let srcDir = root.appendingPathComponent("src", isDirectory: true)
            try FileManager.default.createDirectory(at: noteDir, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)

            var files: [URL] = []
            let payload = Data(repeating: 0x42, count: 256 * 1024)
            for i in 0..<4 {
                let u = srcDir.appendingPathComponent("photo \(i).png")
                try payload.write(to: u)
                files.append(u)
            }

            let started = DispatchSemaphore(value: 0)
            let gate = DispatchSemaphore(value: 0)
            final class Counter: @unchecked Sendable {
                private let lock = NSLock()
                var seenOnMain = false
                var count = 0
                func record(isMain: Bool) -> Int {
                    lock.lock()
                    defer { lock.unlock() }
                    if isMain { seenOnMain = true }
                    count += 1
                    return count
                }
            }
            let counter = Counter()

            let task = Task {
                await ImageStore.importBatch(files: files, into: noteDir) { idx in
                    let c = counter.record(isMain: Thread.isMainThread)
                    if idx == 0 && c == 1 {
                        started.signal()
                        gate.wait()
                    }
                }
            }

            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                DispatchQueue.global().async {
                    started.wait()
                    cont.resume()
                }
            }

            var ticks = 0
            for _ in 0..<5 {
                ticks += 1
                await Task.yield()
            }
            #expect(ticks == 5)
            gate.signal()

            let outcome = await task.value
            #expect(!counter.seenOnMain, "ImageStore.importBatch must not run on the main thread")
            #expect(!outcome.cancelled)
            #expect(outcome.error == nil)
            #expect(outcome.skippedNonRegular == 0)
            #expect(outcome.links == [
                "images/photo%200.png",
                "images/photo%201.png",
                "images/photo%202.png",
                "images/photo%203.png",
            ])
            for i in 0..<4 {
                let copied = noteDir.appendingPathComponent("images/photo \(i).png")
                #expect(FileManager.default.contentsEqual(atPath: copied.path, andPath: files[i].path))
            }
        }

        @Test("Links in-folder files in place, skips non-regular items, and writes PNG data")
        func mixedBatchAndBitmap() async throws {
            let root = try makeTempDir()
            defer { try? FileManager.default.removeItem(at: root) }
            let noteDir = root.appendingPathComponent("notes", isDirectory: true)
            let extDir = root.appendingPathComponent("ext", isDirectory: true)
            try FileManager.default.createDirectory(at: noteDir, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: extDir, withIntermediateDirectories: true)

            let local = noteDir.appendingPathComponent("local.png")
            try Data([1, 2, 3]).write(to: local)
            let folderPNG = noteDir.appendingPathComponent("shots.png", isDirectory: true)
            try FileManager.default.createDirectory(at: folderPNG, withIntermediateDirectories: true)
            let extFile = extDir.appendingPathComponent("pic.png")
            try Data([4, 5, 6]).write(to: extFile)

            let pngBytes = Data([0x89, 0x50, 0x4E, 0x47])
            let outcome = await ImageStore.importBatch(
                files: [local, folderPNG, extFile],
                png: (data: pngBytes, name: "image-test.png"),
                into: noteDir
            )

            #expect(!outcome.cancelled)
            #expect(outcome.error == nil)
            #expect(outcome.skippedNonRegular == 1)
            #expect(outcome.links == ["local.png", "images/pic.png", "images/image-test.png"])
            #expect(!FileManager.default.fileExists(atPath: noteDir.appendingPathComponent("images/local.png").path))
            #expect(FileManager.default.contentsEqual(atPath: noteDir.appendingPathComponent("images/pic.png").path, andPath: extFile.path))
            #expect((try? Data(contentsOf: noteDir.appendingPathComponent("images/image-test.png"))) == pngBytes)
        }

        @Test("Cancelling mid-batch stops before remaining files and returns empty links")
        func cancelsBetweenFiles() async throws {
            let root = try makeTempDir()
            defer { try? FileManager.default.removeItem(at: root) }
            let noteDir = root.appendingPathComponent("notes", isDirectory: true)
            let srcDir = root.appendingPathComponent("src", isDirectory: true)
            try FileManager.default.createDirectory(at: noteDir, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)

            var files: [URL] = []
            for i in 0..<4 {
                let u = srcDir.appendingPathComponent("f\(i).png")
                try Data([UInt8(i)]).write(to: u)
                files.append(u)
            }

            let atSecond = DispatchSemaphore(value: 0)
            let releaseSecond = DispatchSemaphore(value: 0)

            let task = Task {
                await ImageStore.importBatch(files: files, into: noteDir) { idx in
                    if idx == 1 {
                        atSecond.signal()
                        releaseSecond.wait()
                    }
                }
            }

            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                DispatchQueue.global().async {
                    atSecond.wait()
                    cont.resume()
                }
            }

            task.cancel()
            releaseSecond.signal()

            let outcome = await task.value
            #expect(outcome.cancelled)
            #expect(outcome.links.isEmpty)
            #expect(FileManager.default.fileExists(atPath: noteDir.appendingPathComponent("images/f0.png").path))
            #expect(!FileManager.default.fileExists(atPath: noteDir.appendingPathComponent("images/f1.png").path))
            #expect(!FileManager.default.fileExists(atPath: noteDir.appendingPathComponent("images/f3.png").path))
        }

        @Test("Empty batch returns immediately with no error")
        func emptyBatch() async throws {
            let root = try makeTempDir()
            defer { try? FileManager.default.removeItem(at: root) }
            let outcome = await ImageStore.importBatch(files: [], into: root)
            #expect(!outcome.cancelled)
            #expect(outcome.error == nil)
            #expect(outcome.links.isEmpty)
            #expect(outcome.skippedNonRegular == 0)
        }

        @Test("Swapped images folder mid-batch fails verification with destinationChanged and returns empty links")
        func swappedImagesFolderFailsVerification() async throws {
            let root = try makeTempDir()
            defer { try? FileManager.default.removeItem(at: root) }
            let noteDir = root.appendingPathComponent("notes", isDirectory: true)
            let srcDir = root.appendingPathComponent("src", isDirectory: true)
            let awayDir = root.appendingPathComponent("away", isDirectory: true)
            let fm = FileManager.default
            try fm.createDirectory(at: noteDir, withIntermediateDirectories: true)
            try fm.createDirectory(at: srcDir, withIntermediateDirectories: true)
            try fm.createDirectory(at: awayDir, withIntermediateDirectories: true)

            let f0 = srcDir.appendingPathComponent("a.png")
            let f1 = srcDir.appendingPathComponent("b.png")
            try Data([1, 2, 3]).write(to: f0)
            try Data([4, 5, 6]).write(to: f1)

            let outcome = await ImageStore.importBatch(files: [f0, f1], into: noteDir) { idx in
                if idx == 1 {
                    let images = noteDir.appendingPathComponent("images")
                    let was = noteDir.appendingPathComponent("was-images")
                    try? FileManager.default.moveItem(at: images, to: was)
                    try? FileManager.default.createSymbolicLink(at: images, withDestinationURL: awayDir)
                }
            }

            #expect(!outcome.cancelled)
            #expect(outcome.links.isEmpty)
            #expect((outcome.error as? ImageStore.Failure) == .destinationChanged)
        }
    }
}
