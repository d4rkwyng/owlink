import Foundation
import Testing
@testable import CedricCore

/// Compare With > Choose File keeps one job per tab (batch E, 2026-12-07).
@Suite struct CompareJobsTests {
    final class Box<T>: @unchecked Sendable { var value: T; init(_ v: T) { value = v } }
    static func text(_ s: String) -> DecodedText {
        DecodedText(text: s, encoding: .utf8, lineEnding: .lf, mixedLineEndings: false)
    }

    /// Starts a compare the way the app does: begin, then the job, then attach.
    static func start(_ reg: CompareJobs<Int>, tab: Int, subtitle: String, gate: DispatchSemaphore? = nil,
                      done: @escaping @Sendable (String?) -> Void) -> (FileCompare.Job, CompareJobs<Int>.Ticket) {
        let t = reg.begin(key: tab, subtitle: subtitle)
        let job = FileCompare.prepareInBackground(leftText: "a", read: {
            _ = gate?.wait(timeout: .now() + 2)
            return text("b")
        }, completionQueue: DispatchQueue(label: "cj\(tab)")) { _ in
            done(reg.finish(t))
        }
        reg.attach(job, to: t)
        return (job, t)
    }

    @Test func twoTabsBothComplete_FIX() throws {
        let reg = CompareJobs<Int>()
        let gate = DispatchSemaphore(value: 0)
        let s = DispatchSemaphore(value: 0)
        let (j1, _) = Self.start(reg, tab: 1, subtitle: "one", gate: gate) { _ in s.signal() }
        let (j2, _) = Self.start(reg, tab: 2, subtitle: "two", gate: gate) { _ in s.signal() }
        #expect(!j1.isCancelled, "starting a compare in tab 2 cancelled tab 1's compare")
        #expect(!j2.isCancelled)
        gate.signal(); gate.signal()
        #expect(s.wait(timeout: .now() + 3) == .success)
        #expect(s.wait(timeout: .now() + 3) == .success, "only one of two tabs' compares completed")
    }

    @Test func sameTabNewCompareCancelsOld_GUARD() throws {
        let reg = CompareJobs<Int>()
        let (j1, _) = Self.start(reg, tab: 1, subtitle: "one", gate: DispatchSemaphore(value: 0)) { _ in }
        let (j2, _) = Self.start(reg, tab: 1, subtitle: "Reading", gate: nil) { _ in }
        #expect(j1.isCancelled)
        #expect(!j2.isCancelled)
    }

    @Test func cancelRestoresSubtitle_FIX() throws {
        let reg = CompareJobs<Int>()
        let (j, _) = Self.start(reg, tab: 1, subtitle: "Original", gate: DispatchSemaphore(value: 0)) { _ in }
        let restored = reg.cancel(key: 1)
        #expect(j.isCancelled)
        #expect(restored == "Original", "a cancelled compare left the subtitle as it was")
        #expect(reg.cancel(key: 1) == nil, "nothing pending afterwards")
    }

    @Test func sameTabRecompareRestoresOriginal_FIX() throws {
        let reg = CompareJobs<Int>()
        let t1 = reg.begin(key: 1, subtitle: "Original")
        reg.attach(FileCompare.Job(), to: t1)
        // The tab now shows "Reading…"; the second compare captures that as its `before`.
        let t2 = reg.begin(key: 1, subtitle: "Reading “a” to compare…")
        reg.attach(FileCompare.Job(), to: t2)
        #expect(reg.finish(t1) == nil, "a superseded compare must not restore")
        #expect(reg.finish(t2) == "Original", "the second compare restored the first one's Reading text")
    }

    @Test func plainCompareRestoresSubtitle_GUARD() throws {
        let reg = CompareJobs<Int>()
        let t = reg.begin(key: 1, subtitle: "Original")
        reg.attach(FileCompare.Job(), to: t)
        #expect(reg.finish(t) == "Original")
        #expect(reg.finish(t) == nil)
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
            #expect(done.wait(timeout: .now() + 3) == .success)
            read = nil
        }
        let deadline = Date().addingTimeInterval(2)
        while weakRead != nil, Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
        #expect(weakRead == nil, "a finished BoundedRead stayed alive after the caller dropped it")
    }
}
