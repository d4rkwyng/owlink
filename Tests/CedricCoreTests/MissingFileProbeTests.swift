import Foundation
import Testing
@testable import CedricCore

/// astra-693: a hidden tab's file event asked "is it still there?" on the main thread, which waits on a stalled volume.
@MainActor @Suite struct MissingFileProbeTests {
    private final class Volume: @unchecked Sendable {
        private let lock = NSLock()
        private var _there: Bool, _asked = 0, _onMain = false
        init(there: Bool) { _there = there }
        let answers = DispatchSemaphore(value: 0)
        var there: Bool { get { lock.withLock { _there } } set { lock.withLock { _there = newValue } } }
        var asked: Int { lock.withLock { _asked } }
        var onMain: Bool { lock.withLock { _onMain } }
        func exists() -> Bool {
            let main = Thread.isMainThread
            lock.withLock { _asked += 1; if main { _onMain = true } }
            if !main { answers.wait() }
            return there
        }
    }

    private func eventually(_ done: () -> Bool) async -> Bool {
        for _ in 0..<3_000 { if done() { return true }; try? await Task.sleep(nanoseconds: 10_000_000) }
        return done()
    }

    @Test func aVolumeThatDoesNotAnswerDoesNotHoldUpTheApp() async {
        let volume = Volume(there: false), probe = MissingFileProbe(exists: { _ in volume.exists() })
        var missing = 0
        probe.check("/v/a.txt") { missing += 1 }
        #expect(missing == 0 && !volume.onMain, "asked on the main thread")
        volume.answers.signal()
        #expect(await eventually { missing == 1 })
    }

    @Test func aFileStillThereSaysNothing() async {
        let volume = Volume(there: true), probe = MissingFileProbe(exists: { _ in volume.exists() })
        var missing = 0
        probe.check("/v/a.txt") { missing += 1 }
        volume.answers.signal()
        #expect(await eventually { volume.asked == 1 })
        try? await Task.sleep(nanoseconds: 50_000_000)
        #expect(missing == 0)
    }

    /// Many events while one question waits: one more question, about the file as it is then.
    @Test func eventsMeanwhileAskOnceMore() async {
        let volume = Volume(there: true), probe = MissingFileProbe(exists: { _ in volume.exists() })
        var missing = 0
        for _ in 0..<5 { probe.check("/v/a.txt") { missing += 1 } }
        #expect(await eventually { volume.asked == 1 })
        volume.answers.signal()
        #expect(await eventually { volume.asked == 2 })
        volume.there = false
        volume.answers.signal()
        #expect(await eventually { missing == 1 })
        try? await Task.sleep(nanoseconds: 50_000_000)
        #expect(volume.asked == 2 && missing == 1)
    }

    @Test func theFileWatchUsesIt() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Sources/CedricApp/FileWatch.swift"), encoding: .utf8)
        #expect(source.contains("missingFileProbe.check(") && !source.contains("fileExists(atPath"))
    }
}
