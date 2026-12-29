import Foundation

/// When a burst of file events should be acted on: a quiet period after the
/// last event (`debounce`), but never later than `maxWait` after the first
/// one, so a file that is written to all the time is still checked.
public struct ChangeCoalescer: Sendable, Equatable {
    public let debounce: TimeInterval
    public let maxWait: TimeInterval
    /// When the first event of the pending burst came (nil: nothing pending).
    public private(set) var firstEvent: Date?

    public init(debounce: TimeInterval = 0.25, maxWait: TimeInterval = 1.0) {
        self.debounce = debounce
        self.maxWait = max(maxWait, debounce)
    }

    public var isPending: Bool { firstEvent != nil }

    /// Notes an event at `now`; returns the time to act at.
    public mutating func event(at now: Date) -> Date {
        let first = firstEvent ?? now
        firstEvent = first
        return min(now.addingTimeInterval(debounce), first.addingTimeInterval(maxWait))
    }

    /// The burst was acted on.
    public mutating func fired() { firstEvent = nil }
}

/// Watches one open document's file for changes by other processes (0.6.5):
/// a DispatchSource on the file, events coalesced (`ChangeCoalescer`) into
/// one callback on the main actor. A file replaced by a rename (the atomic
/// save most editors do) or deleted ends the watch on the old inode; the
/// path is looked at again after a short delay, backing off to 2 s while it
/// is missing and to 15 s once it has been gone for a minute, and the callback runs again once it is back. One descriptor
/// per watch, closed by `stop()`. The open and `fstat` run off the main
/// thread (see `openQueue`).
@MainActor
public final class FileChangeWatch {
    public private(set) var url: URL
    private var coalescer: ChangeCoalescer
    private let onChange: @MainActor () -> Void
    /// The document's last-known disk state. When an open completes, the
    /// file's state (`fstat` of the new descriptor, once its source runs) is compared with this by
    /// `DiskStamp.changed`, the comparison the window-key check uses; a
    /// difference means a write landed before the watch was armed (the
    /// off-main open leaves that window), and the callback runs once.
    private let knownStamp: (@MainActor () -> DiskStamp?)?
    private var source: DispatchSourceFileSystemObject?
    private var fireItem: DispatchWorkItem?
    private var rearmItem: DispatchWorkItem?
    private var rearmDelay: TimeInterval = 0.1
    /// Since when the file has been missing (nil: it isn't).
    private var missingSince: Date?
    private var stopped = false
    /// How many times the callback ran (for the checks).
    public private(set) var fireCount = 0

    /// Descriptors held by watches right now, all instances (leak check).
    public private(set) static var openDescriptors = 0
    public private(set) static var liveWatches = 0
    /// Sources cancelled whose cancel handler (which closes the descriptor and
    /// lowers `openDescriptors`) has not run yet; it runs on a later main-queue
    /// turn, so a counter read right after `stop()` still includes that
    /// descriptor. Zero means the counters are settled. Bookkeeping only.
    public private(set) static var pendingCloses = 0
    /// Test hook: moves `pendingCloses` without a source, to simulate a close that never lands.
    static func adjustPendingClosesForTesting(_ delta: Int) { pendingCloses += delta }

    public init(url: URL, debounce: TimeInterval = 0.25, maxWait: TimeInterval = 1.0, openQueue: DispatchQueue? = nil,
                knownStamp: (@MainActor () -> DiskStamp?)? = nil, onChange: @escaping @MainActor () -> Void) {
        self.url = url
        self.knownStamp = knownStamp
        self.openQueue = openQueue ?? DispatchQueue(label: "owlink.filewatch.open", qos: .utility)
        self.coalescer = ChangeCoalescer(debounce: debounce, maxWait: maxWait)
        self.onChange = onChange
        Self.liveWatches += 1
        arm()
    }

    /// Whether a descriptor is open on the file now (the open itself finishes
    /// a moment after `init`, off the main thread).
    public var isArmed: Bool { source != nil }
    public var isStopped: Bool { stopped }

    /// The document moved or was saved elsewhere: watch the new path.
    public func retarget(_ new: URL) {
        guard !stopped, new != url else { return }
        url = new
        dropSource()
        opening = false
        openGeneration += 1   // an open in flight on the old path is closed when it returns
        rearmItem?.cancel(); rearmItem = nil
        rearmDelay = 0.1
        missingSince = nil
        arm()
    }

    /// Asks for another callback (debounced), e.g. when the last one couldn't finish.
    public func poke() {
        guard !stopped else { return }
        schedule()
    }

    public func stop() {
        guard !stopped else { return }
        stopped = true
        openGeneration += 1
        Self.liveWatches -= 1
        dropSource()
        fireItem?.cancel(); fireItem = nil
        rearmItem?.cancel(); rearmItem = nil
    }

    private func dropSource() {
        if source != nil { Self.pendingCloses += 1 }
        source?.cancel()   // its cancel handler closes the descriptor
        source = nil
    }

    /// `open` and `fstat` can block (a file on iCloud, a network volume or a
    /// hung mount), so they run on this watch's own serial queue, never on the
    /// main thread and never on the cooperative pool; the result comes back on
    /// main. A watch whose open hangs ties up only its own queue's thread.
    /// (A test can pass its own queue to hold the open.)
    private let openQueue: DispatchQueue
    /// An open is in flight; bumped by `retarget` so a stale result is closed.
    private var opening = false
    private var openGeneration = 0

    private func arm(fromRearm: Bool = false) {
        guard !stopped, source == nil, !opening else { return }
        opening = true
        openGeneration += 1
        let generation = openGeneration
        let path = url.path
        openQueue.async { [weak self] in
            // O_NONBLOCK: a pipe put in the file's place must not block the open.
            var fd = open(path, O_EVTONLY | O_NONBLOCK)
            if fd >= 0 {
                // Only a regular file is watched (a pipe, a device or a socket there is
                // left alone; a folder is not a document). Looked at again soon.
                var st = Darwin.stat()
                if fstat(fd, &st) != 0 || (st.st_mode & S_IFMT) != S_IFREG { close(fd); fd = -1 }
            }
            let result = fd
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, !self.stopped, generation == self.openGeneration else {
                        if result >= 0 { close(result) }   // stopped or retargeted meanwhile
                        return
                    }
                    self.opening = false
                    self.armed(fd: result, fromRearm: fromRearm)
                }
            }
        }
    }

    /// Main thread: the open finished (`fd` < 0: nothing watchable there).
    private func armed(fd: Int32, fromRearm: Bool) {
        guard fd >= 0 else {
            let since = missingSince ?? Date()
            missingSince = since
            if fromRearm { rearmDelay = Self.nextRearmDelay(after: rearmDelay, missingFor: Date().timeIntervalSince(since)) }
            scheduleRearm()
            return
        }
        Self.openDescriptors += 1
        let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .extend, .delete, .rename, .revoke, .attrib],
                                                          queue: .main)
        s.setEventHandler { [weak self, weak s] in
            MainActor.assumeIsolated {
                guard let self, let s, s === self.source else { return }
                let ev = s.data
                if ev.contains(.delete) || ev.contains(.rename) || ev.contains(.revoke) {
                    // The inode we watch is gone (atomic replace, delete, move).
                    self.dropSource()
                    self.rearmDelay = 0.1
                    self.scheduleRearm()
                }
                self.schedule()
            }
        }
        s.setCancelHandler {
            close(fd)
            MainActor.assumeIsolated {
                FileChangeWatch.openDescriptors -= 1
                FileChangeWatch.pendingCloses -= 1
            }
        }
        source = s
        s.resume()
        rearmDelay = 0.1
        missingSince = nil
        if fromRearm { schedule(); return }   // it is back: check it
        // First arm or after a retarget: was it written while the open was in
        // flight? The state is read from the descriptor AFTER the source is
        // resumed, so a write before this line is seen here and one after it
        // is an event (a stamp taken at open time would leave a gap between
        // the open and the resume). fstat on a descriptor that is already
        // open is a local metadata read, not a path lookup: the open is what
        // can block.
        if let known = knownStamp?() {
            var st = Darwin.stat()
            // Another change time alone too: the callback compares the bytes (DiskCheck).
            if fstat(fd, &st) == 0, DiskStamp.changed(known: known, current: DiskStamp(st))
                || known.changeTime.map({ $0 != DiskStamp.ChangeTime(st) }) == true { schedule() }
        }
    }

    /// A save in progress is over in moments. A file deleted for good is not worth a look every 2 s for as long
    /// as its tab is open; the window checks its file too when it comes to the front.
    nonisolated static func nextRearmDelay(after delay: TimeInterval, missingFor gone: TimeInterval) -> TimeInterval {
        min(delay * 2, gone < 60 ? 2 : 15)
    }

    /// Looks at the path again soon (the new file is usually there within ms).
    private func scheduleRearm() {
        guard !stopped, rearmItem == nil else { return }
        let w = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.stopped else { return }
                self.rearmItem = nil
                self.arm(fromRearm: true)
            }
        }
        rearmItem = w
        DispatchQueue.main.asyncAfter(deadline: .now() + rearmDelay, execute: w)
    }

    private func schedule() {
        guard !stopped else { return }
        let at = coalescer.event(at: Date())
        fireItem?.cancel()
        let w = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.stopped else { return }
                self.fireItem = nil
                self.coalescer.fired()
                self.fireCount += 1
                self.onChange()
            }
        }
        fireItem = w
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, at.timeIntervalSinceNow), execute: w)
    }
}
