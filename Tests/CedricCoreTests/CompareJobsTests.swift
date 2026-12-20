import Foundation
import Testing
@testable import CedricCore

/// Compare With > Choose File keeps one job per tab (batch E, 2026-12-07).
@Suite(.poolShared, .offPool) struct CompareJobsTests {
    final class Box<T>: @unchecked Sendable { var value: T; init(_ v: T) { value = v } }
    static func text(_ s: String) -> DecodedText {
        DecodedText(text: s, encoding: .utf8, lineEnding: .lf, mixedLineEndings: false)
    }

    /// Starts a compare the way the app does: begin, then the job, then attach.
    static func start(_ reg: CompareJobs<Int>, tab: Int, subtitle: String, gate: DispatchSemaphore? = nil,
                      done: @escaping @Sendable (String?) -> Void) -> (FileCompare.Job, CompareJobs<Int>.Ticket) {
        let t = reg.begin(key: tab, subtitle: subtitle, reading: "Reading")
        // The app attaches on the main thread, with completion on .main, so finish() always runs
        // after attach(). Hold the completion queue until attach is done to match (flake-17).
        let q = DispatchQueue(label: "cj\(tab)")
        q.suspend()
        let job = FileCompare.prepareInBackground(leftText: "a", read: {
            _ = gate?.wait(timeout: .now() + 2)
            return text("b")
        }, completionQueue: q) { _ in
            done(reg.finish(t, current: "Reading"))
        }
        reg.attach(job, to: t)
        q.resume()
        return (job, t)
    }

    @Test func twoTabsBothComplete_FIX() throws {
        let reg = CompareJobs<Int>()
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal(); gate.signal() }   // flake-25: never leave a reader parked on the global pool
        let s = DispatchSemaphore(value: 0)
        let (j1, _) = Self.start(reg, tab: 1, subtitle: "one", gate: gate) { _ in s.signal() }
        let (j2, _) = Self.start(reg, tab: 2, subtitle: "two", gate: gate) { _ in s.signal() }
        #expect(!j1.isCancelled, "starting a compare in tab 2 cancelled tab 1's compare")
        #expect(!j2.isCancelled)
        gate.signal(); gate.signal()
        Waits.signal(s, "the first tab's compare completed", observed: { "j1.isCancelled=\(j1.isCancelled) j2.isCancelled=\(j2.isCancelled)" })
        Waits.signal(s, "the second tab's compare completed (only one of two finished)", observed: { "j1.isCancelled=\(j1.isCancelled) j2.isCancelled=\(j2.isCancelled)" })
    }

    @Test func sameTabNewCompareCancelsOld_GUARD() throws {
        let reg = CompareJobs<Int>()
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }   // flake-25: never leave the reader parked on the global pool
        let (j1, _) = Self.start(reg, tab: 1, subtitle: "one", gate: gate) { _ in }
        let (j2, _) = Self.start(reg, tab: 1, subtitle: "Reading", gate: nil) { _ in }
        #expect(j1.isCancelled)
        #expect(!j2.isCancelled)
    }

    @Test func cancelRestoresSubtitle_FIX() throws {
        let reg = CompareJobs<Int>()
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }   // flake-25: never leave the reader parked on the global pool
        let (j, _) = Self.start(reg, tab: 1, subtitle: "Original", gate: gate) { _ in }
        let restored = reg.cancel(key: 1)
        #expect(j.isCancelled)
        #expect(restored == "Original", "a cancelled compare left the subtitle as it was")
        #expect(reg.cancel(key: 1) == nil, "nothing pending afterwards")
    }

    @Test func sameTabRecompareRestoresOriginal_FIX() throws {
        let reg = CompareJobs<Int>()
        let t1 = reg.begin(key: 1, subtitle: "Original", reading: "Reading a")
        reg.attach(FileCompare.Job(), to: t1)
        // The tab now shows "Reading…"; the second compare captures that as its `before`.
        let t2 = reg.begin(key: 1, subtitle: "Reading a", reading: "Reading b")
        reg.attach(FileCompare.Job(), to: t2)
        #expect(reg.finish(t1, current: "Reading b") == nil, "a superseded compare must not restore")
        #expect(reg.finish(t2, current: "Reading b") == "Original", "the second compare restored the first one's Reading text")
    }

    @Test func plainCompareRestoresSubtitle_GUARD() throws {
        let reg = CompareJobs<Int>()
        let t = reg.begin(key: 1, subtitle: "Original", reading: "Reading a")
        reg.attach(FileCompare.Job(), to: t)
        #expect(reg.finish(t, current: "Reading a") == "Original")
        #expect(reg.finish(t, current: "Reading a") == nil)
    }

    @Test func followTakingOverSubtitleIsNotClobbered_FIX() throws {
        let reg = CompareJobs<UUID>()
        let tab = UUID()
        let t = reg.begin(key: tab, subtitle: "", reading: "Reading “b.txt” to compare…")
        reg.attach(FileCompare.Job(), to: t)
        // Follow File starts in the tab while the compare reads.
        #expect(reg.finish(t, current: "Following") == nil, "the compare's completion overwrote Following")
    }

    @Test func untouchedSubtitleIsRestored_GUARD() throws {
        let reg = CompareJobs<UUID>()
        let tab = UUID()
        let t = reg.begin(key: tab, subtitle: "3 added", reading: "Reading “b.txt” to compare…")
        reg.attach(FileCompare.Job(), to: t)
        #expect(reg.finish(t, current: "Reading “b.txt” to compare…") == "3 added")
    }

    /// A tab that closed mid-compare is cancelled by its key; a later tab with
    /// the same key (a stable id never repeats, but the registry must not
    /// carry a stash across a close) starts from its own subtitle.
    @Test func closedTabLeavesNoStaleStash_GUARD() throws {
        let reg = CompareJobs<UUID>()
        let a = UUID()
        let t1 = reg.begin(key: a, subtitle: "Original", reading: "Reading a")
        let j = FileCompare.Job()
        reg.attach(j, to: t1)
        #expect(reg.cancel(key: a) == "Original")
        #expect(j.isCancelled)
        let t2 = reg.begin(key: a, subtitle: "Fresh", reading: "Reading b")
        reg.attach(FileCompare.Job(), to: t2)
        #expect(reg.finish(t2, current: "Reading b") == "Fresh", "the stash from the closed tab was reused")
        #expect(reg.finish(t1, current: "Reading a") == nil)
    }

    /// The iOS Share Cancel action now holds the read weakly. This covers the
    /// Core half: once a read has completed and the caller drops it, nothing
    /// in BoundedRead keeps it alive. It does not exercise the UIKit alert.
    @Test func boundedReadReleasedAfterCompletion_GUARD() throws {
        let done = DispatchSemaphore(value: 0)
        weak var weakRead: BoundedRead<Data>?
        do {
            var read: BoundedRead<Data>? = BoundedRead<Data>(timeout: 2, completionQueue: DispatchQueue(label: "cj-br"),
                                                          work: { Data([1]) }, completion: { _ in done.signal() })
            weakRead = read
            read?.start()
            Waits.signal(done, "the read completed")
            read = nil
        }
        let deadline = Date().addingTimeInterval(10)
        while weakRead != nil, Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
        #expect(weakRead == nil, "a finished BoundedRead stayed alive after the caller dropped it")
    }
}
