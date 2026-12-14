import Foundation

/// Hung reads park threads here, never on the shared global pool. Four
/// may run. A later read queues until a slot frees or its own deadline
/// passes (it does not fail). Past that deadline it returns without
/// taking a slot. One pool for every value type: a generic type cannot
/// store these statics.
enum BoundedReadPool {
    #if DEBUG
    /// Test seam: how many queued reads are parked in the slot wait right now.
    final class Parked: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        func add(_ d: Int) { lock.lock(); n += d; lock.unlock() }
        var count: Int { lock.lock(); defer { lock.unlock() }; return n }
    }
    static let parked = Parked()
    #endif
    static let workQueue = DispatchQueue(label: "owlink.boundedread.work",
                                         qos: .userInitiated, attributes: .concurrent)
    static let slots = DispatchSemaphore(value: 4)
    /// The timeout clock. Serial and off the global pool; handlers only
    /// record the outcome and call `onGiveUp`.
    static let timerQueue = DispatchQueue(label: "owlink.boundedread.timer", qos: .utility)
}

/// A blocking read run off the calling thread, with a time limit and a cancel.
///
/// For work that can wait on something outside this process: a coordinated
/// read (NSFileCoordinator) waits for another app's coordinated write, a slow
/// mount waits for the mount. Run on the main thread (iOS Share of a binary
/// file, astra-566) the editor froze until the other side let go, with no
/// end. Here the caller returns at once, and `completion` is called exactly
/// once, on `completionQueue`: with the value, `.failed` (the work found
/// nothing), `.timedOut` (the limit passed first: nothing partial is
/// delivered, even if the work finishes later) or `.cancelled`. Work runs
/// on a private 4-slot pool. A read queued behind hung reads parks a
/// thread only until its own deadline, then returns without taking a
/// slot. A cancelled queued read still parks until its deadline
/// (bounded). A read waiting for a slot that times out or is cancelled
/// never starts. `BoundedReadPool.parked` is a DEBUG-only test seam for that wait.
public final class BoundedRead<Value: Sendable>: @unchecked Sendable {
    public enum Outcome: Sendable {
        case value(Value)
        case failed
        case timedOut
        case cancelled
    }

    private let timeout: TimeInterval
    private let onGiveUp: @Sendable () -> Void
    private let work: @Sendable () -> Value?
    private let completionQueue: DispatchQueue
    private let completion: @Sendable (Outcome) -> Void
    private let lock = NSLock()
    private var finished = false
    private var timer: DispatchSourceTimer?

    /// `onGiveUp`: called when the wait is abandoned (timeout or cancel), to
    /// release the worker if it can be (`NSFileCoordinator.cancel()`).
    public init(timeout: TimeInterval, completionQueue: DispatchQueue = .main,
                onGiveUp: @escaping @Sendable () -> Void = {},
                work: @escaping @Sendable () -> Value?,
                completion: @escaping @Sendable (Outcome) -> Void) {
        self.timeout = timeout
        self.completionQueue = completionQueue
        self.onGiveUp = onGiveUp
        self.work = work
        self.completion = completion
    }

    /// Starts the work and the clock; returns at once.
    public func start() {
        let deadline = DispatchTime.now() + timeout
        let t = DispatchSource.makeTimerSource(queue: BoundedReadPool.timerQueue)
        t.schedule(deadline: deadline)
        t.setEventHandler { [self] in if finish(.timedOut) { onGiveUp() } }
        lock.lock(); timer = t; lock.unlock()
        t.resume()
        BoundedReadPool.workQueue.async { [self] in
            #if DEBUG
            BoundedReadPool.parked.add(1)
            #endif
            let got = BoundedReadPool.slots.wait(timeout: deadline) == .success
            #if DEBUG
            BoundedReadPool.parked.add(-1)
            #endif
            guard got else { return }
            defer { BoundedReadPool.slots.signal() }
            if isFinished { return }
            let v = work()
            finish(v.map { .value($0) } ?? .failed)
        }
    }

    /// The user gave up waiting.
    public func cancel() {
        if finish(.cancelled) { onGiveUp() }
    }

    /// True once a timeout or cancel has already won. Read under the lock so
    /// a job that expired while queued can skip `work`.
    private var isFinished: Bool { lock.lock(); defer { lock.unlock() }; return finished }

    /// The first outcome wins; true if this was it.
    @discardableResult
    private func finish(_ o: Outcome) -> Bool {
        lock.lock()
        if finished { lock.unlock(); return false }
        finished = true
        let t = timer; timer = nil
        lock.unlock()
        t?.cancel()
        let c = completion
        completionQueue.async { c(o) }
        return true
    }
}

/// File › Compare With › Choose File…: reading the chosen file and diffing it
/// against the tab's text, off the main thread (astra-583: both ran there,
/// and a large file blocked every window).
public enum FileCompare {
    public struct Prepared: Sendable {
        public let left: [String]
        public let right: [String]
        public let rows: [LineDiff.Row]
        public init(left: [String], right: [String], rows: [LineDiff.Row]) { self.left = left; self.right = right; self.rows = rows }
    }

    public enum Outcome: Sendable {
        case ready(Prepared)
        /// The file looks binary: only text can be compared.
        case binary
        case failed(any Error)
        case cancelled
    }

    /// A running comparison; `cancel()` makes the result be dropped.
    public final class Job: @unchecked Sendable {
        private let lock = NSLock()
        private var flag = false
        public init() {}
        public func cancel() { lock.lock(); flag = true; lock.unlock() }
        public var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return flag }
    }

    /// The comparison itself, on the calling thread.
    public static func prepare(leftText: String, read: () throws -> DecodedText, isCancelled: () -> Bool = { false }) -> Outcome {
        let decoded: DecodedText
        do { decoded = try read() } catch { return .failed(error) }
        if isCancelled() { return .cancelled }
        if decoded.looksBinary { return .binary }
        let a = LineDiff.lines(leftText), b = LineDiff.lines(decoded.text)
        if isCancelled() { return .cancelled }
        let rows = LineDiff.rows(LineDiff.diff(a, b))
        if isCancelled() { return .cancelled }
        return .ready(Prepared(left: a, right: b, rows: rows))
    }

    /// `prepare` on a background queue; `completion` runs on `completionQueue`
    /// unless the job was cancelled by then (it isn't called at all).
    @discardableResult
    public static func prepareInBackground(leftText: String, read: @escaping @Sendable () throws -> DecodedText,
                                           completionQueue: DispatchQueue = .main,
                                           completion: @escaping @Sendable (Outcome) -> Void) -> Job {
        let job = Job()
        DispatchQueue.global(qos: .userInitiated).async {
            let o = prepare(leftText: leftText, read: read, isCancelled: { job.isCancelled })
            completionQueue.async { if !job.isCancelled { completion(o) } }
        }
        return job
    }
}
