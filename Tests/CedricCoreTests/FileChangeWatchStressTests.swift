import Foundation
import Testing
@testable import CedricCore

/// ci-02 / flake-08: stress the DispatchSource lifecycle of FileChangeWatch (pipe in the file's place,
/// stop/retarget racing the off-main open, events racing cancel).
/// An extension of the serialized FileChangeWatchTests, not a suite of its own: both read the process-wide
/// `openDescriptors` / `pendingCloses`, and two suites run in parallel (a baseline then counts the other's watch).
extension FileChangeWatchTests {
    func stressDir() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("fcws-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    func settle(_ timeout: TimeInterval = 10) async -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while FileChangeWatch.pendingCloses != 0 && Date() < end { try? await Task.sleep(nanoseconds: 5_000_000) }
        return FileChangeWatch.pendingCloses == 0
    }

    @Test func aPipeInTheFilesPlaceSurvivesRepeatedStartStopAndSwap() async throws {
        let d = try stressDir()
        #expect(await settle())
        let before = FileChangeWatch.openDescriptors
        for i in 0..<300 {
            let u = d.appendingPathComponent("p\(i % 7)")
            try? FileManager.default.removeItem(at: u)
            #expect(mkfifo(u.path, 0o644) == 0)
            let w = FileChangeWatch(url: u, debounce: 0.01, maxWait: 0.02) {}
            if i % 3 == 0 { try await Task.sleep(nanoseconds: UInt64(i % 5) * 1_000_000) }
            if i % 2 == 0 {
                // swap the pipe for a regular file while the open or the re-arm is in flight
                try? FileManager.default.removeItem(at: u)
                try "x\n".write(to: u, atomically: false, encoding: .utf8)
                if i % 4 == 0 { try await Task.sleep(nanoseconds: 3_000_000) }
            }
            w.stop()
        }
        #expect(await settle())
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(await settle())
        #expect(FileChangeWatch.openDescriptors == before)
    }

    @Test func eventsRacingCancelAndRetargetLeaveNoDescriptors() async throws {
        let d = try stressDir()
        #expect(await settle())
        let before = FileChangeWatch.openDescriptors
        let a = d.appendingPathComponent("a"), b = d.appendingPathComponent("b")
        try "a\n".write(to: a, atomically: false, encoding: .utf8)
        try "b\n".write(to: b, atomically: false, encoding: .utf8)
        for i in 0..<300 {
            let w = FileChangeWatch(url: a, debounce: 0.001, maxWait: 0.002) {}
            if i % 2 == 0 { try await Task.sleep(nanoseconds: 2_000_000) }
            try? FileManager.default.removeItem(at: a)           // delete event -> dropSource in the handler
            try "a\n".write(to: a, atomically: false, encoding: .utf8)
            w.retarget(b)
            let h = try FileHandle(forWritingTo: b); try h.seekToEnd(); try h.write(contentsOf: Data("x".utf8)); try h.close()
            if i % 3 == 0 { try await Task.sleep(nanoseconds: 2_000_000) }
            w.stop()
        }
        #expect(await settle())
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(await settle())
        #expect(FileChangeWatch.openDescriptors == before)
    }
}
