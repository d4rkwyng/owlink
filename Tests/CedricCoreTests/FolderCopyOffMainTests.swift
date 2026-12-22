import Foundation
import Testing
@testable import CedricCore

/// astra-27: copying a folder into the sidebar must leave the main actor free,
/// and a cancel must stop inside a large folder. File work here is marked
/// `.offPool` so it does not sit on Swift's cooperative pool
/// (`noCedricCoreTestBlocksTheCooperativePool`). Assertions count ticks and
/// items; none compares elapsed times.
@Suite(.offPool) struct FolderCopyOffMainTests {
    private static let wideFiles = 4000
    private static let wideFolders = 20
    private static let wideBytes = 4096

    private static func tempDir() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("cedric-copyoff-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    /// Runs `work` on a GCD queue: off the main actor and off the cooperative pool.
    private static func offMain<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                cont.resume(with: Result { try work() })
            }
        }
    }

    /// `files` small files spread across `folders` subfolders.
    private static func fillWideTree(_ source: URL, files: Int, folders: Int, bytes: Int) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        let payload = Data(repeating: 0x61, count: bytes)
        let per = max(1, files / folders)
        var left = files
        for f in 0..<folders {
            let dir = source.appendingPathComponent("d\(f)", isDirectory: true)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let count = f == folders - 1 ? left : min(per, left)
            for i in 0..<count {
                try payload.write(to: dir.appendingPathComponent("f\(i).bin"))
            }
            left -= count
        }
    }

    private static func regularFileCount(_ root: URL) -> Int {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDir), isDir.boolValue else { return 0 }
        guard let en = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return 0 }
        var n = 0
        for case let u as URL in en {
            let v = try? u.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            if v?.isSymbolicLink == true { continue }
            if v?.isRegularFile == true { n += 1 }
        }
        return n
    }

    /// Relative paths of files (with bytes) and directories under `root`. Symlinks are not followed.
    private static func snapshot(_ root: URL) throws -> (files: [String: Data], dirs: Set<String>) {
        var files: [String: Data] = [:]
        var dirs = Set<String>()
        func walk(_ dir: URL, _ prefix: String) throws {
            let kids = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isSymbolicLinkKey, .isDirectoryKey])
            for kid in kids {
                let rel = prefix.isEmpty ? kid.lastPathComponent : prefix + "/" + kid.lastPathComponent
                let v = try kid.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
                if v.isSymbolicLink == true { continue }
                if v.isDirectory == true {
                    dirs.insert(rel)
                    try walk(kid, rel)
                } else {
                    files[rel] = try Data(contentsOf: kid)
                }
            }
        }
        try walk(root, "")
        return (files, dirs)
    }

    private static func isSymlink(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
    }

    /// A real item of this name under `root`, not one reached by following a symlink.
    private static func hasRealChild(named name: String, under root: URL) -> Bool {
        guard let en = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isSymbolicLinkKey]) else { return false }
        for case let u as URL in en where u.lastPathComponent == name {
            if (try? u.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true { continue }
            return true
        }
        return false
    }

    @MainActor
    final class TickLog {
        var ticks: [ContinuousClock.Instant] = []
        func add(_ t: ContinuousClock.Instant) { ticks.append(t) }
    }

    /// While a copy of 4,000 files runs, the main actor keeps ticking. The
    /// assertion is a tick count, not a duration: on a main actor stuck inside
    /// the copy there are 0 or 1 ticks. (astra r31 #5: no millisecond floor,
    /// and the outcome is checked.)
    @MainActor
    @Test func copyingManyFilesDoesNotBlockTheMainActor_FIX() async throws {
        let fm = FileManager.default
        let root = try Self.tempDir()
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent("source", isDirectory: true)
        let destParent = root.appendingPathComponent("dest", isDirectory: true)
        try fm.createDirectory(at: destParent, withIntermediateDirectories: true)
        try await Self.offMain {
            try Self.fillWideTree(source, files: Self.wideFiles, folders: Self.wideFolders, bytes: Self.wideBytes)
        }
        let step = FolderMove.Step(source: source, destination: destParent.appendingPathComponent("source", isDirectory: true), isDirectory: true)
        let log = TickLog()
        let heart = Task { @MainActor in
            while !Task.isCancelled {
                log.add(ContinuousClock.now)
                try? await Task.sleep(for: .milliseconds(2))
            }
        }
        defer { heart.cancel() }
        try? await Task.sleep(for: .milliseconds(30))
        let start = ContinuousClock.now
        let outcome = await FolderMove.copyAll([step])
        let end = ContinuousClock.now
        let during = log.ticks.filter { $0 >= start && $0 <= end }.count
        print("R31-MEASURE ticks=\(during)")
        #expect(outcome.done == [step] && outcome.cancelled.isEmpty && outcome.firstError == nil)
        #expect(Self.regularFileCount(step.destination) == Self.wideFiles)
        #expect(during >= 3, "main-actor heartbeats during the copy: \(during)")
    }

    /// Cancelling must stop inside one folder. The cancel is raised from the
    /// copy's own item counter after 50 items, so the test does not race a
    /// timer: the copy started (some files are there), did not finish
    /// (fewer than all), and the step is in `cancelled` with its partial
    /// tree recorded. No elapsed-time comparison.
    @Test func copyAllCancelsMidFolder_FIX() async throws {
        let fm = FileManager.default
        let root = try Self.tempDir()
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent("source", isDirectory: true)
        try await Self.offMain {
            try Self.fillWideTree(source, files: Self.wideFiles, folders: Self.wideFolders, bytes: Self.wideBytes)
        }
        let total = Self.regularFileCount(source)
        #expect(total == Self.wideFiles)
        let parent = root.appendingPathComponent("part", isDirectory: true)
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let step = FolderMove.Step(source: source, destination: parent.appendingPathComponent("source", isDirectory: true), isDirectory: true)
        let rec = await FolderMove.copyRecorded([step], cancelAfterItems: 50)
        let copied = Self.regularFileCount(step.destination)
        #expect(rec.outcome.cancelled == [step], "cancelled: \(rec.outcome.cancelled.count), done: \(rec.outcome.done.count)")
        #expect(rec.outcome.done.isEmpty)
        #expect(copied >= 1, "the copy never started: \(copied) files")
        #expect(copied < total, "destination has \(copied) of \(total) files")
    }

    /// A finished copy matches the source byte for byte, including an empty
    /// folder and a 0-byte file. Passes on the stub and on the real copy.
    @Test func copiedTreeIsByteIdentical_GUARD() async throws {
        let fm = FileManager.default
        let root = try Self.tempDir()
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent("tree", isDirectory: true)
        try fm.createDirectory(at: source.appendingPathComponent("a/b", isDirectory: true), withIntermediateDirectories: true)
        try fm.createDirectory(at: source.appendingPathComponent("empty", isDirectory: true), withIntermediateDirectories: true)
        try Data().write(to: source.appendingPathComponent("a/zero.bin"))
        try Data([0x00, 0xFF, 0x0A, 0x0D]).write(to: source.appendingPathComponent("a/b/one.bin"))
        try Data([0x01, 0x02, 0x03, 0x7F]).write(to: source.appendingPathComponent("two.bin"))
        let destParent = root.appendingPathComponent("dest", isDirectory: true)
        try fm.createDirectory(at: destParent, withIntermediateDirectories: true)
        let step = FolderMove.Step(source: source, destination: destParent.appendingPathComponent("tree", isDirectory: true), isDirectory: true)
        let outcome = await FolderMove.copyAll([step])
        let src = try Self.snapshot(source)
        let dst = try Self.snapshot(step.destination)
        #expect(Set(src.files.keys).union(src.dirs) == Set(dst.files.keys).union(dst.dirs))
        #expect(dst.files == src.files)
        #expect(dst.dirs.contains("empty") && dst.dirs.contains("a") && dst.dirs.contains("a/b"))
        #expect(dst.files["a/zero.bin"] == Data())
        #expect(outcome.done == [step])
        #expect(outcome.firstError == nil)
        #expect(outcome.cancelled.isEmpty)
        #expect(outcome.failures.isEmpty)
    }

    /// Symlinks are copied as links. A link to a folder outside the tree does
    /// not bring that folder's files along, and a dangling link stays dangling.
    @Test func symlinksAreCopiedAsLinksNotFollowed_GUARD() async throws {
        let fm = FileManager.default
        let root = try Self.tempDir()
        defer { try? fm.removeItem(at: root) }
        let outside = root.appendingPathComponent("outside", isDirectory: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("marker".utf8).write(to: outside.appendingPathComponent("marker.txt"))
        let source = root.appendingPathComponent("tree", isDirectory: true)
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        let real = source.appendingPathComponent("real.txt")
        try Data("real".utf8).write(to: real)
        let linkFile = source.appendingPathComponent("link-file")
        let linkDir = source.appendingPathComponent("link-dir")
        let dangling = source.appendingPathComponent("dangling")
        let missing = root.appendingPathComponent("no-such-target")
        try fm.createSymbolicLink(at: linkFile, withDestinationURL: real)
        try fm.createSymbolicLink(at: linkDir, withDestinationURL: outside)
        try fm.createSymbolicLink(at: dangling, withDestinationURL: missing)
        let destParent = root.appendingPathComponent("dest", isDirectory: true)
        try fm.createDirectory(at: destParent, withIntermediateDirectories: true)
        let step = FolderMove.Step(source: source, destination: destParent.appendingPathComponent("tree", isDirectory: true), isDirectory: true)
        let outcome = await FolderMove.copyAll([step])
        #expect(outcome.done == [step] && outcome.firstError == nil && outcome.cancelled.isEmpty)
        for name in ["link-file", "link-dir", "dangling"] {
            let from = source.appendingPathComponent(name)
            let to = step.destination.appendingPathComponent(name)
            #expect(Self.isSymlink(to), "\(name) was not copied as a symlink")
            #expect(try fm.destinationOfSymbolicLink(atPath: to.path) == fm.destinationOfSymbolicLink(atPath: from.path))
        }
        #expect(!Self.hasRealChild(named: "marker.txt", under: step.destination))
        #expect(try Data(contentsOf: real) == Data("real".utf8))
    }

    /// An existing name is left untouched, that step fails, and a later step
    /// in the same call is still copied.
    @Test func anExistingNameIsNeverOverwritten_GUARD() async throws {
        let fm = FileManager.default
        let root = try Self.tempDir()
        defer { try? fm.removeItem(at: root) }
        let sourceDir = root.appendingPathComponent("src", isDirectory: true)
        try fm.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        let clashSrc = sourceDir.appendingPathComponent("keep.txt")
        let otherSrc = sourceDir.appendingPathComponent("other.txt")
        try Data("new-keep".utf8).write(to: clashSrc)
        try Data("other".utf8).write(to: otherSrc)
        let dest = root.appendingPathComponent("dest", isDirectory: true)
        try fm.createDirectory(at: dest, withIntermediateDirectories: true)
        let clashDest = dest.appendingPathComponent("keep.txt")
        try Data("original".utf8).write(to: clashDest)
        let clash = FolderMove.Step(source: clashSrc, destination: clashDest, isDirectory: false)
        let other = FolderMove.Step(source: otherSrc, destination: dest.appendingPathComponent("other.txt"), isDirectory: false)
        let outcome = await FolderMove.copyAll([clash, other])
        #expect(try Data(contentsOf: clashDest) == Data("original".utf8))
        #expect(outcome.done == [other])
        #expect(outcome.firstError != nil)
        #expect(!outcome.failures.isEmpty)
        #expect(outcome.cancelled.isEmpty)
        #expect(try Data(contentsOf: other.destination) == Data("other".utf8))
    }

    /// A task cancelled before the copy runs copies nothing: the step is in
    /// `cancelled`, not `done`, and nothing is created. (Astra r31 #7: the
    /// old assertions passed for an empty outcome.) The cancel lands before
    /// the body runs, so `withTaskCancellationHandler` fires at once.
    @Test func cancelledCopyIsReportedNotDone_GUARD() async throws {
        let fm = FileManager.default
        let root = try Self.tempDir()
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent("one.txt")
        try Data("abc".utf8).write(to: source)
        let destParent = root.appendingPathComponent("dest", isDirectory: true)
        try fm.createDirectory(at: destParent, withIntermediateDirectories: true)
        let step = FolderMove.Step(source: source, destination: destParent.appendingPathComponent("one.txt"), isDirectory: false)
        let task = Task {
            while !Task.isCancelled { await Task.yield() }   // cancelled before copyAll starts, always
            return await FolderMove.copyAll([step])
        }
        task.cancel()
        let outcome = await task.value
        #expect(outcome.done.isEmpty)
        #expect(outcome.cancelled == [step])
        #expect(outcome.firstError == nil)
        #expect(!FolderMove.exists(step.destination.path))
        #expect(try Data(contentsOf: source) == Data("abc".utf8))
    }
}
