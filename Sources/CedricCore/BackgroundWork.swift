import Foundation

/// The bounded pool every `BoundedRead` runs its work on (flake-31). At most
/// `maxWorkers` (4) dedicated threads exist at once, none of them from the
/// shared GCD pool. A read that finds all four busy waits in `queue` as plain
/// data: it holds no thread, and spawns none, until a worker frees up. A read
/// that times out or is cancelled while queued is removed and never runs. A
/// read that hangs in its own `work` keeps its worker until `work` returns
/// (a blocking call cannot be interrupted), so hung reads cost at most
/// `maxWorkers` threads however many are started. One pool for every value
/// type: a generic type cannot store these statics.
enum BoundedReadPool {
    static let maxWorkers = 4

    final class Job: @unchecked Sendable {
        let run: @Sendable () -> Void
        init(_ run: @escaping @Sendable () -> Void) { self.run = run }
    }

    private static let lock = NSLock()
    private nonisolated(unsafe) static var queue: [Job] = []
    private nonisolated(unsafe) static var workers = 0

    /// Runs `job` on a worker as soon as one is free; starts a worker thread only
    /// while fewer than `maxWorkers` exist.
    static func submit(_ job: Job) {
        lock.lock()
        queue.append(job)
        let spawn = workers < maxWorkers
        if spawn { workers += 1 }
        lock.unlock()
        if spawn { spawnWorker() }
    }

    /// Drops a queued job (timeout or cancel while queued); a no-op once it runs.
    static func remove(_ job: Job) {
        lock.lock()
        queue.removeAll { $0 === job }
        lock.unlock()
    }

    private static func spawnWorker() {
        let t = Thread {
            while true {
                lock.lock()
                if queue.isEmpty { workers -= 1; lock.unlock(); return }
                let job = queue.removeFirst()
                lock.unlock()
                job.run()
            }
        }
        t.name = "owlink.boundedread.work"
        t.qualityOfService = .userInitiated
        t.stackSize = 512 * 1024
        t.start()
    }

    #if DEBUG
    /// Test seam: how many reads wait in the queue right now (hold no thread).
    final class Parked: @unchecked Sendable {
        var count: Int { BoundedReadPool.lock.lock(); defer { BoundedReadPool.lock.unlock() }; return BoundedReadPool.queue.count }
    }
    static let parked = Parked()
    /// Test seam: worker threads alive right now (never more than `maxWorkers`).
    static var liveWorkers: Int { lock.lock(); defer { lock.unlock() }; return workers }
    #endif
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
/// on `BoundedReadPool`: at most 4 dedicated threads, none from the shared
/// GCD pool. A read queued behind busy workers holds no thread; it is
/// removed when it times out or is cancelled and then never starts.
/// `BoundedReadPool.parked` and `.liveWorkers` are DEBUG-only test seams.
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
    private var queuedJob: BoundedReadPool.Job?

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

    /// Starts the work and the clock; returns at once. A read already cancelled or timed out does nothing.
    public func start() {
        let deadline = DispatchTime.now() + timeout
        let j = BoundedReadPool.Job { [self] in
            if isFinished { return }
            let v = work()
            finish(v.map { .value($0) } ?? .failed)
        }
        // Create and publish the timer and the queued job under the lock, and only if no outcome has
        // won yet: otherwise a finish() that already ran could never clear them and they would keep
        // `self` alive. (The timer is made here, not before, because a dispatch source that is
        // released without ever being resumed crashes.)
        lock.lock()
        if finished { lock.unlock(); return }
        let t = DispatchSource.makeTimerSource(queue: BoundedReadPool.timerQueue)
        t.schedule(deadline: deadline)
        t.setEventHandler { [self] in if finish(.timedOut) { onGiveUp() } }
        timer = t; queuedJob = j
        lock.unlock()
        t.resume()
        BoundedReadPool.submit(j)
        // An outcome that won between the publish and the submit missed the job (it was not queued yet).
        if isFinished { BoundedReadPool.remove(j) }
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
        let q = queuedJob; queuedJob = nil
        lock.unlock()
        t?.cancel()
        if let q { BoundedReadPool.remove(q) }
        let c = completion
        completionQueue.async { c(o) }
        return true
    }
}

/// The pool `FileCompare.prepareInBackground` runs on (flake-25, flake-31 remainder): at most `maxWorkers` dedicated
/// threads, none from the shared GCD pool, and separate from `BoundedReadPool` so that hung reads holding all of
/// that pool's workers cannot stall a compare. A compare waiting for a worker holds no thread; a cancelled one is
/// removed from the queue and never runs. Same shape as `BoundedReadPool`.
enum ComparePool {
    static let maxWorkers = 4

    final class Item: @unchecked Sendable {
        let run: @Sendable () -> Void
        init(_ run: @escaping @Sendable () -> Void) { self.run = run }
    }

    private static let lock = NSLock()
    private nonisolated(unsafe) static var queue: [Item] = []
    private nonisolated(unsafe) static var workers = 0

    static func submit(_ item: Item) {
        lock.lock()
        queue.append(item)
        let spawn = workers < maxWorkers
        if spawn { workers += 1 }
        lock.unlock()
        if spawn { spawnWorker() }
    }

    static func remove(_ item: Item) {
        lock.lock()
        queue.removeAll { $0 === item }
        lock.unlock()
    }

    private static func spawnWorker() {
        let t = Thread {
            while true {
                lock.lock()
                if queue.isEmpty { workers -= 1; lock.unlock(); return }
                let item = queue.removeFirst()
                lock.unlock()
                item.run()
            }
        }
        t.name = "owlink.compare.work"
        t.qualityOfService = .userInitiated
        t.stackSize = 512 * 1024
        t.start()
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
        fileprivate var onCancel: (@Sendable () -> Void)?
        public func cancel() { lock.lock(); flag = true; let f = onCancel; lock.unlock(); f?() }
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
        // On a dedicated pool, not the shared global pool (flake-25 / flake-31) and not BoundedReadPool: hung
        // reads may hold all four of that pool's workers, and a compare must still run.
        let item = ComparePool.Item {
            if job.isCancelled { return }
            let o = prepare(leftText: leftText, read: read, isCancelled: { job.isCancelled })
            completionQueue.async { if !job.isCancelled { completion(o) } }
        }
        // Weak: the item's closure holds the job, so a strong capture here would be a retain cycle.
        job.onCancel = { [weak item] in if let item { ComparePool.remove(item) } }
        ComparePool.submit(item)
        return job
    }
}
