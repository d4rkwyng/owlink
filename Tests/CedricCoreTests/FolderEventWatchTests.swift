import Foundation
import Testing
@testable import CedricCore

@MainActor @Suite(.serialized) struct FolderEventWatchTests {
    private func folder() throws -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("folder-events-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    /// Waits up to 20 s for `ok`.
    private func until(_ ok: () -> Bool) async {
        for _ in 0..<2000 where !ok() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    @Test func aNewFileIsAChangeAndStopEndsIt() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        var changes = 0
        let watch = FolderEventWatch(path: dir.path) { changes += 1 }
        await until { watch.isWatching }
        #expect(watch.isWatching)
        try Data("x".utf8).write(to: dir.appendingPathComponent("HEAD"), options: .atomic)
        await until { changes > 0 }
        #expect(changes > 0)
        watch.stop()
        let seen = changes
        try Data("y".utf8).write(to: dir.appendingPathComponent("index"))
        try await Task.sleep(for: .milliseconds(100))
        #expect(changes == seen && !watch.isWatching)
    }

    /// opus-24: a volume that doesn't answer must not hold the main thread.
    @Test func anOpenThatHangsDoesNotHoldTheMainThread_GUARD() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let gate = DispatchSemaphore(value: 0)
        var changes = 0
        let watch = FolderEventWatch(path: dir.path, opening: { path in
            #expect(!Thread.isMainThread)
            _ = gate.wait(timeout: .now() + 20)
            return open(path, O_EVTONLY)
        }) { changes += 1 }
        #expect(!watch.isWatching && changes == 0)
        try await Task.sleep(for: .seconds(FolderEventWatch.slowOpen + 0.1))
        gate.signal()
        await until { changes > 0 }
        // It answered late: one look for what changed meanwhile.
        #expect(watch.isWatching && changes == 1)
        watch.stop()
    }

    @Test func stoppedWhileOpeningIsNeverWatched() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let gate = DispatchSemaphore(value: 0)
        let opened = OpenedDescriptor()
        let watch = FolderEventWatch(path: dir.path, opening: { path in
            _ = gate.wait(timeout: .now() + 20)
            let fd = open(path, O_EVTONLY)
            opened.set(fd)
            return fd
        }) {}
        watch.stop()
        gate.signal()
        await until { opened.fd >= 0 }
        // This test runs on the main actor: the late open has had its turn after this.
        var turned = false
        DispatchQueue.main.async { turned = true }
        await until { turned }
        #expect(!watch.isWatching)
    }

    @Test func aMissingFolderIsNotWatched() async throws {
        let watch = FolderEventWatch(path: "/nonexistent-\(UUID().uuidString)") {}
        try await Task.sleep(for: .milliseconds(100))
        #expect(!watch.isWatching)
        watch.stop()
    }
}

private final class OpenedDescriptor: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int32 = -1
    var fd: Int32 { lock.withLock { value } }
    func set(_ v: Int32) { lock.withLock { value = v } }
}
