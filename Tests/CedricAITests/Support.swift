import Foundation
import Testing
@testable import CedricAI
import CedricCore

// MARK: - URLProtocol stub server

/// A fake HTTP server. Each test registers handlers under its own port on
/// localhost, so parallel tests never see each other's routes.
final class StubServer: @unchecked Sendable {
    struct Response: Sendable {
        var status = 200
        var body: Data
        var delay: TimeInterval = 0
        /// Sent after `body`, one every `every` seconds (a slow stream).
        var chunks: [Data] = []
        var every: TimeInterval = 0
        /// Virtual time (the client's `streamClock`): `delay` and `every`
        /// advance this clock instead of being slept, so only the
        /// client's logic, not how busy the runner is, decides whether a
        /// deadline passes. See `StreamClock`.
        var clock: StreamClock? = nil
        /// On virtual time: chunk `i` is held, and the clock doesn't move
        /// to it, until the client's `onText` has delivered `heard[i]` in
        /// all (`StreamClock.hear`). So the clock can't move on while the
        /// reader is still parsing (and touching on) the chunk before.
        var heard: [Int: String] = [:]
        /// A redirect: answered at once with `status` (a 3xx) and this
        /// Location, the body resent as a misconfigured or hostile server
        /// would ask (astra-784's https to http tests).
        var location: URL? = nil
    }
    typealias Handler = @Sendable (URLRequest, Data?) -> Response

    private static let lock = NSLock()
    nonisolated(unsafe) private static var servers: [Int: StubServer] = [:]
    nonisolated(unsafe) private static var nextPort = 40_000

    let port: Int
    private let lock = NSLock()
    private var routes: [String: Handler] = [:]
    private(set) var requests: [(path: String, body: Data?)] = []
    private var timeouts: [(path: String, timeout: TimeInterval)] = []

    init() {
        port = Self.lock.withLock { Self.nextPort += 1; return Self.nextPort }
        Self.lock.withLock { Self.servers[port] = self }
    }

    var baseURL: URL { URL(string: "http://localhost:\(port)/v1")! }

    func route(_ path: String, _ handler: @escaping Handler) {
        lock.withLock { routes[path] = handler }
    }

    func json(_ path: String, _ object: Any, status: Int = 200, delay: TimeInterval = 0) {
        let data = try! JSONSerialization.data(withJSONObject: object)
        route(path) { _, _ in Response(status: status, body: data, delay: delay) }
    }

    var session: URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [StubProtocol.self]
        return URLSession(configuration: cfg)
    }

    var recorded: [(path: String, body: Data?)] { lock.withLock { requests } }
    /// Each request's own `timeoutInterval`, as the stub received it.
    var recordedTimeouts: [(path: String, timeout: TimeInterval)] { lock.withLock { timeouts } }

    fileprivate static func server(for port: Int) -> StubServer? { lock.withLock { servers[port] } }

    fileprivate func handle(_ request: URLRequest, body: Data?) -> Response {
        let path = request.url?.path ?? ""
        let handler: Handler? = lock.withLock {
            requests.append((path, body))
            timeouts.append((path, request.timeoutInterval))
            return routes[path]
        }
        return handler?(request, body) ?? Response(status: 404, body: Data())
    }
}

struct UncheckedRef<T: AnyObject>: @unchecked Sendable { let value: T; init(_ v: T) { value = v } }

final class StubProtocol: URLProtocol, @unchecked Sendable {
    private var work: Task<Void, Never>?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let request = self.request
        guard let port = request.url?.port, let server = StubServer.server(for: port) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        let body = request.httpBody ?? request.httpBodyStream.map(Self.drain)
        let response = server.handle(request, body: body)
        if let to = response.location, let from = request.url {
            var next = URLRequest(url: to)
            next.httpMethod = request.httpMethod
            next.httpBody = body
            let r = HTTPURLResponse(url: from, statusCode: response.status, httpVersion: "HTTP/1.1",
                                    headerFields: ["Location": to.absoluteString])!
            client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: r)
            // Whatever the session decides, this request is over: a followed redirect starts its own.
            client?.urlProtocol(self, didReceive: r, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        let box = UncheckedRef(self)
        // At .high, like the timing tests (`.timely`, OffPool.swift): the
        // stub's own clock must not wait behind other tests' CPU work, or a
        // dribble looks like a stall.
        if let clock = response.clock {
            work = Task(priority: .high) { await Self.play(response, on: clock, request: request, box: box) }
            return
        }
        work = Task(priority: .high) {
            if response.delay > 0 {
                do { try await Task.sleep(nanoseconds: UInt64(response.delay * 1e9)) } catch { return }
            }
            let proto = box.value
            let http = HTTPURLResponse(url: request.url!, statusCode: response.status,
                                       httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
            proto.client?.urlProtocol(proto, didReceive: http, cacheStoragePolicy: .notAllowed)
            if !response.body.isEmpty { proto.client?.urlProtocol(proto, didLoad: response.body) }
            for chunk in response.chunks {
                do { try await Task.sleep(nanoseconds: UInt64(response.every * 1e9)) } catch { return }
                proto.client?.urlProtocol(proto, didLoad: chunk)
            }
            proto.client?.urlProtocolDidFinishLoading(proto)
        }
    }

    override func stopLoading() { work?.cancel() }

    /// `response` on virtual time, in step with the client:
    /// - the headers wait until the client's deadline loop has read the
    ///   clock (it is running);
    /// - each chunk but the last waits until the client has read a byte of
    ///   it and stored the touch (`streamTouched`: after `last` is set, with
    ///   the bytes read so far and the time stored), at the chunk's virtual
    ///   time. A touch the reader has read the clock for but not stored, or
    ///   a late one for an earlier chunk (too few bytes), doesn't count. So
    ///   the stub never runs ahead of a stalled reader and makes a gap the
    ///   client never saw;
    /// - a chunk with a `heard` entry waits, before the clock moves to it,
    ///   until `onText` has delivered that text;
    /// - the last chunk waits until the deadline loop has read the clock
    ///   twice at the full virtual length of the answer. The loop only
    ///   reads again after it found time left (`remaining() > 0`, then a
    ///   sleep); a deadline that passed (first byte, or an idle limit a
    ///   chunk didn't reset) ends the loop at the first read, the stream
    ///   ends with `.timedOut`, and the last chunk is never sent (the load
    ///   is cancelled while the stub waits). So the client has decided at
    ///   that instant before the last chunk can race its decision.
    /// Any of those that doesn't come in time (30 s for the deadline loop,
    /// 10 s for a touch or text; time the process stands still isn't counted) fails the
    /// load at once with `URLError(.resourceUnavailable)`. The stub never
    /// plays on out of step, so virtual time can't jump past a deadline
    /// the client hasn't seen, and a reader that doesn't start its deadline
    /// loop or doesn't touch on some kind of chunk fails in seconds.
    private static func play(_ response: StubServer.Response, on clock: StreamClock,
                             request: URLRequest, box: UncheckedRef<StubProtocol>) async {
        let proto = box.value
        let started = await clock.wait(atMost: 30) { $0.deadlineReads > 0 }
        if Task.isCancelled { return }
        guard started else { return fail(proto, "the deadline loop never read the clock") }
        clock.advance(response.delay)
        let http = HTTPURLResponse(url: request.url!, statusCode: response.status,
                                   httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        proto.client?.urlProtocol(proto, didReceive: http, cacheStoragePolicy: .notAllowed)
        if !response.body.isEmpty { proto.client?.urlProtocol(proto, didLoad: response.body) }
        var sent = response.body.count
        for (i, chunk) in response.chunks.enumerated() {
            // Real time only to keep chunks apart: 20 ms > the 10 ms in
            // which `StreamWatch` takes bytes as one chunk.
            do { try await Task.sleep(nanoseconds: 20_000_000) } catch { return }
            if let want = response.heard[i] {
                let heard = await clock.wait(atMost: 10) { $0.heard == want }
                if Task.isCancelled { return }
                guard heard else { return fail(proto, "onText never delivered \(want.debugDescription) before chunk \(i)") }
            }
            clock.advance(response.every)
            let last = i == response.chunks.count - 1
            if last {
                // Counted after the advance: both reads are at the final time.
                let seen = clock.deadlineReads
                let decided = await clock.wait(atMost: 30) { $0.deadlineReads >= seen + 2 }
                // A deadline that passed: the client cancels the load
                // (stopLoading) and the last chunk is never sent.
                if Task.isCancelled { return }
                // The deadline loop never found time left at the final
                // time, nor ended the stream: the last chunk is withheld
                // and the load fails, so the test can't pass without that
                // check having run.
                guard decided else { return fail(proto, "the deadline loop didn't find time left before the last chunk") }
            }
            let before = sent, at = clock.now
            proto.client?.urlProtocol(proto, didLoad: chunk)
            sent += chunk.count
            if !last {
                // Not touched: fail here rather than advance the clock past
                // a gap the reader never saw. Only a stored touch on a byte
                // of this chunk, at its time, counts.
                let read = await clock.wait(atMost: 10) {
                    guard let c = $0.lastTouch else { return false }
                    return c.bytesRead > before && c.at >= at
                }
                if Task.isCancelled { return }
                guard read else { return fail(proto, "chunk \(i) was never read (no stored touch)") }
            }
        }
        proto.client?.urlProtocolDidFinishLoading(proto)
    }

    private static func fail(_ proto: StubProtocol, _ why: String) {
        proto.client?.urlProtocol(proto, didFailWithError: URLError(.resourceUnavailable, userInfo: [
            NSLocalizedDescriptionKey: "stub: \(why)"]))
    }

    private static func drain(_ stream: InputStream) -> Data {
        stream.open(); defer { stream.close() }
        var data = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let n = stream.read(&buf, maxLength: buf.count)
            if n <= 0 { break }
            data.append(buf, count: n)
        }
        return data
    }
}

func chatCompletion(_ content: String, prompt: Int = 100, completion: Int = 20) -> [String: Any] {
    ["choices": [["message": ["role": "assistant", "content": content]]],
     "usage": ["prompt_tokens": prompt, "completion_tokens": completion]]
}

// MARK: - Fake clock and power

final class FakeClock: OwlClock, @unchecked Sendable {
    private let lock = NSLock()
    private var t: TimeInterval = 1_000
    private var sleepers: [UUID: (deadline: TimeInterval, c: CheckedContinuation<Void, Error>)] = [:]
    private var cancelled: Set<UUID> = []

    var now: TimeInterval { lock.withLock { t } }
    var pendingSleepers: Int { lock.withLock { sleepers.count } }

    func sleep(seconds: TimeInterval) async throws {
        if seconds <= 0 { return }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                let resumeNow: Bool = lock.withLock {
                    if cancelled.remove(id) != nil { return true }
                    sleepers[id] = (t + seconds, c)
                    return false
                }
                if resumeNow { c.resume(throwing: CancellationError()) }
            }
        } onCancel: {
            let c: CheckedContinuation<Void, Error>? = lock.withLock {
                if let s = sleepers.removeValue(forKey: id) { return s.c }
                cancelled.insert(id)
                return nil
            }
            c?.resume(throwing: CancellationError())
        }
    }

    func advance(_ dt: TimeInterval) {
        let due: [CheckedContinuation<Void, Error>] = lock.withLock {
            t += dt
            let ready = sleepers.filter { $0.value.deadline <= t }
            for k in ready.keys { sleepers.removeValue(forKey: k) }
            return ready.map { $0.value.c }
        }
        due.forEach { $0.resume() }
    }
}

/// Virtual time for a streamed answer (`LocalModelClient.streamClock`),
/// moved only by the stub (`StubServer.Response.clock`): a runner stalled
/// for seconds can't turn a 0.2 s gap into a missed deadline.
///
/// Who reads it tells the stub what the client has done. The first reader
/// is `StreamWatch.init` (the calling task); the next is the client's
/// deadline loop (`remaining()`, which runs before any byte exists: the
/// stub holds the headers until then); any other task is the one reading
/// the bytes, touching the watch on a chunk.
final class StreamClock: @unchecked Sendable {
    private let lock = NSLock()
    private var t: TimeInterval = 1_000
    private var tasks: [Int] = []          // in first-read order
    private var counts: [Int] = [0, 0, 0]  // reads by: creator, deadline loop, byte reader

    /// For `streamClock`.
    var read: @Sendable () -> TimeInterval { { [self] in self.readNow() } }

    private func readNow() -> TimeInterval {
        let id = withUnsafeCurrentTask { $0?.hashValue } ?? 0
        return lock.withLock {
            if !tasks.contains(id) { tasks.append(id) }
            counts[min(2, tasks.firstIndex(of: id)!)] += 1
            return t
        }
    }

    /// Now, without counting as a read.
    var now: TimeInterval { lock.withLock { t } }
    var deadlineReads: Int { lock.withLock { counts[1] } }
    var touchReads: Int { lock.withLock { counts[2] } }

    func advance(_ dt: TimeInterval) { lock.withLock { t += dt } }

    private var _lastTouch: (at: TimeInterval, bytesRead: Int)?
    /// The client's latest stored touch of its watch (`touched`).
    var lastTouch: (at: TimeInterval, bytesRead: Int)? { lock.withLock { _lastTouch } }
    /// For `streamTouched`: called after the watch has stored the touch.
    var touched: @Sendable (TimeInterval, Int) -> Void {
        { [self] at, n in self.lock.withLock { self._lastTouch = (at, n) } }
    }

    private var _heard = ""
    /// All the text `onText` has delivered (`hear`).
    var heard: String { lock.withLock { _heard } }
    /// For a test's `onText`: lets the stub hold a chunk until this text
    /// is in (`StubServer.Response.heard`).
    func hear(_ text: String) { lock.withLock { _heard += text } }

    /// Polls until `cond` holds, the task is cancelled, or `atMost` seconds
    /// pass; whether `cond` held. A poll counts for 0.1 s at most: when the
    /// whole process stands still, the client had no more time than this.
    func wait(atMost: TimeInterval, _ cond: (StreamClock) -> Bool) async -> Bool {
        let limit = Duration.milliseconds(Int64(atMost * 1000)), most = Duration.milliseconds(100)
        var waited = Duration.zero
        var last = ContinuousClock.now
        while !cond(self) {
            let now = ContinuousClock.now
            waited += min(now - last, most)
            last = now
            if Task.isCancelled || waited > limit { return false }
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
        return true
    }
}

final class FakePower: PowerSource, @unchecked Sendable {
    private let lock = NSLock()
    private var state = PowerState.mains
    func set(_ s: PowerState) { lock.withLock { state = s } }
    func current() -> PowerState { lock.withLock { state } }
}

// MARK: - Fake providers

/// Counts calls; either answers at once or hangs until cancelled.
final class FakeProvider: OwlHintProvider, @unchecked Sendable {
    let name = "fake"
    let hang: Bool
    private let lock = NSLock()
    private var _calls: [Int] = []
    private var _texts: [String] = []
    private var _cancellations = 0
    init(hang: Bool = false) { self.hang = hang }

    var calls: [Int] { lock.withLock { _calls } }
    /// The text of each request, in order: a privacy test asserts on what was sent, not only its generation.
    var texts: [String] { lock.withLock { _texts } }
    var cancellations: Int { lock.withLock { _cancellations } }

    func hints(for context: OwlContext) async -> [OwlHint] {
        lock.withLock { _calls.append(context.editGeneration); _texts.append(context.text) }
        if hang {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000)
            }
            lock.withLock { _cancellations += 1 }
            return []
        }
        return [OwlHint(id: "h\(context.editGeneration)", kind: .tip, title: "t", detail: nil,
                        range: nil, replacement: nil, source: name)]
    }
}

final class Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: T
    init(_ v: T) { _value = v }
    var value: T { lock.withLock { _value } }
    func mutate(_ f: (inout T) -> Void) { lock.withLock { f(&_value) } }
}

/// Time source for `eventuallyRun`: a wall clock in seconds plus a sleep. The real one wraps `ContinuousClock`;
/// the helper's own tests inject a virtual one so a stall or a hang takes no real time.
protocol EventuallyClock: Sendable {
    func now() -> Double
    func sleep(seconds: Double) async
}

struct SystemEventuallyClock: EventuallyClock {
    private let clock = ContinuousClock()
    private let origin = ContinuousClock().now
    func now() -> Double {
        let d = origin.duration(to: clock.now).components
        return Double(d.seconds) + Double(d.attoseconds) / 1e18
    }
    func sleep(seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }
}

enum EventuallyOutcome: Equatable {
    case satisfied
    case timedOut(message: String, wall: Double, polls: Int)
}

let eventuallyPollInterval = 0.005

/// The most wall time `eventually(seconds:)` may take, whatever happens:
/// `max(min(120, max(4 x seconds, seconds + 60)), seconds + 60)`.
/// The `+ 60` leaves room for the longest process-wide stall seen on a 3-core CI runner (55 s, #213's second CI
/// run) on top of the nominal budget; the `4 x` keeps a long budget from being cut short; 120 s ends a genuine
/// hang far inside the CI job limit for every caller asking 60 s or less.
/// The outer `max(..., seconds + 60)` is a floor for deliberately long budgets: the two `seconds: 180` waits in
/// BuiltInTests (ModelDownloaderTests, ~:379 and ~:450) wait on URLSession, which has no clock seam, and 30 s
/// ran out there under a busy iOS simulator (run 46566398574). They keep their 180 s plus the same stall room
/// (cap 240 s), still far inside the 20-minute CI test step (HK-47 2026-12-14).
func eventuallyCap(seconds: Double) -> Double { max(min(120, max(seconds * 4, seconds + 60)), seconds + 60) }

/// Stall-tolerant poll with a hard wall bound. Polls `cond` every 5 ms and gives up only when
/// (a) BOTH the nominal budget is spent in poll time (completed polls x 5 ms >= `seconds`, which freezes while a
/// pool stall freezes the poller, like the old fixed count did) AND wall time >= `seconds`; or
/// (b) wall time reaches `eventuallyCap(seconds:)`, always. The failure message names which limit fired.
func eventuallyRun(seconds: Double, clock: some EventuallyClock = SystemEventuallyClock(),
                   _ cond: @Sendable () async -> Bool) async -> EventuallyOutcome {
    let cap = eventuallyCap(seconds: seconds)
    let start = clock.now()
    var polls = 0
    while true {
        if await cond() { return .satisfied }
        let wall = clock.now() - start
        let pollTime = Double(polls) * eventuallyPollInterval
        func fail(_ limit: String) -> EventuallyOutcome {
            .timedOut(message: "eventually timed out [\(limit)] after \(String(format: "%.1f", wall)) s wall, "
                      + "\(polls) polls (\(String(format: "%.1f", pollTime)) s poll time) of a nominal \(seconds) s budget",
                      wall: wall, polls: polls)
        }
        if wall >= cap { return fail("hard wall cap \(Int(cap)) s hit") }
        if pollTime >= seconds && wall >= seconds { return fail("poll budget spent") }
        await clock.sleep(seconds: eventuallyPollInterval)
        polls += 1
    }
}

/// Polls `cond` (real time) until true or ~`seconds` pass (10 by default); stall-tolerant, with a hard wall cap
/// (see `eventuallyRun`). On timeout the recorded issue names the limit that fired and the wall/poll numbers.
func eventually(seconds: Double = 10, record: Bool = true, observed: @Sendable () async -> String = { "" },
                fileID: String = #fileID, line: Int = #line,
                _ cond: @Sendable () async -> Bool) async -> Bool {
    switch await eventuallyRun(seconds: seconds, cond) {
    case .satisfied: return true
    case .timedOut(let message, _, _):
        if record { Issue.record("\(message): \(await observed()) [\(fileID):\(line)]") }
        return false
    }
}

// MARK: - No-send privacy asserts (r1213-09)

/// One automatic trigger (`edit`) for a test that asserts NOTHING was sent. After `edit` it waits (recorded,
/// bounded) until the bridge has recorded its decision for this edit (`debugContextDecisions`) and returns it, so
/// a "0 posts" read after it is read only once the bridge decided. Pair it with `noSendHold`, which lets a send
/// the bridge passed on reach the server before the caller re-asserts. The model is
/// `OffAlwaysAppliesTests.Rig.editExpectingNoSend` (r1213-04).
@MainActor
func noSendEdit(_ bridge: LocalAIOwlBridge, fileID: String = #fileID, line: Int = #line,
                _ edit: () async -> Void) async -> LocalAIOwlBridge.DebugContextDecision? {
    let before = bridge.debugContextDecisions.count
    await edit()
    let decided = await eventually(seconds: 30, observed: { "the bridge never decided the edit" }, fileID: fileID, line: line) {
        await MainActor.run { bridge.debugContextDecisions.count > before }
    }
    return decided ? bridge.debugContextDecisions[before] : nil
}

/// After a no-send edit: hold the rig for one more full debounce interval on the test clock (three steps of 100 s,
/// past `pauseDelay` and `minInterval`), so a send that is scheduled or armed late (a starved runner, a timer that
/// registers after `edit`'s own clock moves) still reaches the server before the caller re-asserts 0 posts.
/// Each step first waits until the clock may move (`noSendReadyToAdvance`), then moves it, then waits for the
/// positive signal `debugNothingPending` (no forward on its way, no timer armed, no request in flight). Every wait
/// is bounded and records an issue on timeout, so a send that never settles FAILS the test (as
/// `OffAlwaysAppliesTests.Rig.holdOneMoreDebounce`, r1213-06).
@MainActor
func noSendHold(_ bridge: LocalAIOwlBridge, clock: FakeClock, fileID: String = #fileID, line: Int = #line) async {
    for step in 1...3 {
        _ = await eventually(seconds: 30, observed: { "hold step \(step), before the clock moves: \(await bridge.debugPendingSummary()); sleepers \(clock.pendingSleepers)" },
                             fileID: fileID, line: line) {
            await noSendReadyToAdvance(bridge, clock: clock)
        }
        clock.advance(100)
        _ = await eventually(seconds: 30, observed: { "hold step \(step): \(await bridge.debugPendingSummary())" }, fileID: fileID, line: line) {
            await bridge.debugNothingPending()
        }
    }
}

/// The clock may move: every edit the bridge forwarded has reached its scheduler, no request is in flight (moving
/// the clock would fire its timeout and could cancel a POST that is about to go out), and every armed timer is
/// already asleep on the test clock (moving the clock before it sleeps would not fire it).
@MainActor
func noSendReadyToAdvance(_ bridge: LocalAIOwlBridge, clock: FakeClock) async -> Bool {
    if bridge.debugForwardsPending > 0 { return false }
    var armed = 0
    for s in [bridge.scheduler].compactMap({ $0 }) + bridge.debugRetiredSchedulers.compactMap({ $0.scheduler }) {
        if await s.debugInFlightCount > 0 { return false }
        armed += await s.debugArmedTimerCount
    }
    return clock.pendingSleepers >= armed
}

/// The clock steps of one automatic trigger, shared by every rig's `edit()` (flake-30, flake-consent-01,
/// flake-offalways-01). The old rigs moved the fake clock 3 x 100 s with fixed real 60 ms pauses and never looked at the
/// scheduler: on a loaded runner a step landed before the timer had gone to sleep on the test clock (a lost wakeup: the
/// send never starts) or while the request was in flight, so the request's own 30 s timeout sleeper fired and the
/// outcome was `.timedOut`. Here the clock moves one step at a time, and only on a positive signal: every forwarded
/// edit has reached its scheduler, no request is in flight, and every armed timer is asleep on the test clock
/// (`noSendReadyToAdvance`). It stops when no timer is armed (the request ran, or the bridge declined the edit).
/// Every wait is bounded (30 s) and records an issue on timeout, so a send that never settles FAILS the test; there is
/// no retry and no fixed sleep.
@MainActor
func advanceTheEditToSettled(_ bridge: LocalAIOwlBridge, clock: FakeClock, fileID: String = #fileID, line: Int = #line) async {
    var advances = 0
    while advances < 4 {
        let step = advances + 1
        let ready = await eventually(seconds: 30, observed: { "edit step \(step), before the clock moves: \(await bridge.debugPendingSummary()); sleepers \(clock.pendingSleepers)" },
                                     fileID: fileID, line: line) {
            await noSendReadyToAdvance(bridge, clock: clock)
        }
        if !ready { return }
        var armed = 0
        for s in [bridge.scheduler].compactMap({ $0 }) + bridge.debugRetiredSchedulers.compactMap({ $0.scheduler }) {
            armed += await s.debugArmedTimerCount
        }
        // Re-check after counting: a timer that fired or a request that started in between means "not settled yet".
        guard await noSendReadyToAdvance(bridge, clock: clock) else { continue }
        if armed == 0 { return }
        clock.advance(100)
        advances += 1
    }
}

func context(_ text: String = "let value = items.count + 1", gen: Int = 1, doc: UUID = UUID(),
             language: String = "swift", file: String? = "a.swift") -> OwlContext {
    OwlContext(fileName: file, language: language, text: text, textStart: 0,
               visibleRange: NSRange(location: 0, length: (text as NSString).length),
               selection: nil, documentID: doc, editGeneration: gen)
}

// MARK: - No real-time deadline

extension LocalModelClient {
    /// This client with a deadline (`withDeadline`) that never passes on
    /// its own, a stream clock that doesn't move (so a stream's first-byte,
    /// idle and cap limits never pass either), and no timeout of
    /// URLSession's own on its requests (`requestTimeout`): it only ends
    /// when the request does, so the client's own
    /// logic (the answer, an error, the policy), not how long a busy CI
    /// runner takes to schedule URLSession's work, decides the result. For
    /// tests whose point isn't the deadline; they carry a `.timeLimit` so
    /// a hang still ends. `asked` gets each deadline's length in seconds.
    func withoutRealDeadline(_ asked: Locked<[TimeInterval]>? = nil) -> LocalModelClient {
        var c = self
        c.requestTimeout = .infinity
        // The stub's host is `localhost`: answer it here, instead of through
        // the system resolver (getaddrinfo: a blocking call that can't be
        // cancelled and that, with no deadline to give up on it, a stalled
        // runner turns into a test that only the time limit ends: flake-06).
        // Any other name still goes the usual way.
        let system = c.resolver
        c.resolver = { host in host == "localhost" ? ["127.0.0.1"] : await system(host) }
        c.streamClock = { 0 }
        c.deadlineSleep = { seconds in
            asked?.mutate { $0.append(seconds) }
            while true { try await Task.sleep(nanoseconds: 3_600 * 1_000_000_000) }
        }
        return c
    }
}

/// Time that never passes: `RedirectGuard.checkPeers` on it polls (really
/// sleeping what it asks) until URLSession has reported the connection,
/// however late that is on a busy runner. The test's `.timeLimit` bounds it.
struct FrozenClock: OwlClock {
    var now: TimeInterval { 0 }
    func sleep(seconds: TimeInterval) async throws {
        try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
    }
}

/// Time that moves a fixed step each time it is read; never sleeps.
final class TickingClock: OwlClock, @unchecked Sendable {
    private let lock = NSLock()
    private var t: TimeInterval = 100
    private let step: TimeInterval
    init(step: TimeInterval) { self.step = step }
    var now: TimeInterval { lock.withLock { defer { t += step }; return t } }
    func sleep(seconds: TimeInterval) async throws {}
}

// MARK: - Holding an event back (flake-consent-01)

/// Holds `GatedSleepClock.sleep` until `open()`: the scheduler's timer goes to sleep on the test clock only then.
final class SleepGate: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    func open() {
        let all: [CheckedContinuation<Void, Never>] = lock.withLock { isOpen = true; let w = waiting; waiting = []; return w }
        for c in all { c.resume() }
    }
    func wait() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let go: Bool = lock.withLock { if isOpen { return true }; waiting.append(c); return false }
            if go { c.resume() }
        }
    }
}

/// The test clock, except that a sleeper registers on it only once `gate` is open (a timer task that the loaded
/// runner has not run yet, held back on purpose). `advance` and `pendingSleepers` stay on `inner`.
struct GatedSleepClock: OwlClock {
    let inner: FakeClock
    let gate: SleepGate
    var now: TimeInterval { inner.now }
    func sleep(seconds: TimeInterval) async throws {
        await gate.wait()
        try await inner.sleep(seconds: seconds)
    }
}

// MARK: - A late answer that cancellation does not stop (flake-20)

/// A provider that ignores cancellation, as a model that keeps computing does: it answers only after
/// `answer()`, whether or not its request was cancelled meanwhile.
final class LateAnswerProvider: OwlHintProvider, @unchecked Sendable {
    let name = "local:late"
    private let lock = NSLock()
    private var _calls = 0
    private var _answer = false
    private var _returned = false
    var calls: Int { lock.withLock { _calls } }
    /// `hints(for:)` has returned its answer.
    var returned: Bool { lock.withLock { _returned } }
    func answer() { lock.withLock { _answer = true } }

    func hints(for context: OwlContext) async -> [OwlHint] {
        lock.withLock { _calls += 1 }
        while !lock.withLock({ _answer }) { try? await Task.sleep(nanoseconds: 2_000_000); await Task.yield() }
        lock.withLock { _returned = true }
        return [OwlHint(id: "late-\(context.editGeneration)", kind: .tip, title: "t", detail: nil,
                        range: nil, replacement: nil, source: name)]
    }
}

/// A clock whose `sleep` ignores cancellation and returns only after `free()`: it holds the scheduler's
/// request timer open, so a test can interleave an interruption between the provider's answer and `race`
/// returning it to `OwlScheduler.finish`.
final class HeldClock: OwlClock, @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var freed = false
    private var _sleeps = 0
    var now: TimeInterval { 1_000 }
    /// `sleep` calls started.
    var sleeps: Int { lock.withLock { _sleeps } }

    func sleep(seconds: TimeInterval) async throws {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let resumeNow: Bool = lock.withLock {
                _sleeps += 1
                if freed { return true }
                waiting.append(c)
                return false
            }
            if resumeNow { c.resume() }
        }
    }

    func free() {
        let all: [CheckedContinuation<Void, Never>] = lock.withLock {
            freed = true
            let w = waiting
            waiting = []
            return w
        }
        for c in all { c.resume() }
    }
}
