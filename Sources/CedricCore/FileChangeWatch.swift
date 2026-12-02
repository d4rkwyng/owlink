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
/// is missing, and the callback runs again once it is back. One descriptor
/// per watch, closed by `stop()`.
@MainActor
public final class FileChangeWatch {
    public private(set) var url: URL
    private var coalescer: ChangeCoalescer
    private let onChange: @MainActor () -> Void
    private var source: DispatchSourceFileSystemObject?
    private var fireItem: DispatchWorkItem?
    private var rearmItem: DispatchWorkItem?
    private var rearmDelay: TimeInterval = 0.1
    private var stopped = false
    /// How many times the callback ran (for the checks).
    public private(set) var fireCount = 0

    /// Descriptors held by watches right now, all instances (leak check).
    public private(set) static var openDescriptors = 0
    public private(set) static var liveWatches = 0

    public init(url: URL, debounce: TimeInterval = 0.25, maxWait: TimeInterval = 1.0, onChange: @escaping @MainActor () -> Void) {
        self.url = url
        self.coalescer = ChangeCoalescer(debounce: debounce, maxWait: maxWait)
        self.onChange = onChange
        Self.liveWatches += 1
        arm()
    }

    /// Whether a descriptor is open on the file now.
    public var isArmed: Bool { source != nil }
    public var isStopped: Bool { stopped }

    /// The document moved or was saved elsewhere: watch the new path.
    public func retarget(_ new: URL) {
        guard !stopped, new != url else { return }
        url = new
        dropSource()
        rearmItem?.cancel(); rearmItem = nil
        rearmDelay = 0.1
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
        Self.liveWatches -= 1
        dropSource()
        fireItem?.cancel(); fireItem = nil
        rearmItem?.cancel(); rearmItem = nil
    }

    private func dropSource() {
        source?.cancel()   // its cancel handler closes the descriptor
        source = nil
    }

    private func arm() {
        guard !stopped, source == nil else { return }
        // O_NONBLOCK: a pipe put in the file's place must not block the open.
        let fd = open(url.path, O_EVTONLY | O_NONBLOCK)
        guard fd >= 0 else { scheduleRearm(); return }
        // Only a regular file is watched (a pipe, a device or a socket there is
        // left alone; a folder is not a document). Looked at again soon.
        var st = Darwin.stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { close(fd); scheduleRearm(); return }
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
            MainActor.assumeIsolated { FileChangeWatch.openDescriptors -= 1 }
        }
        source = s
        s.resume()
        rearmDelay = 0.1
    }

    /// Looks at the path again soon (the new file is usually there within ms).
    private func scheduleRearm() {
        guard !stopped, rearmItem == nil else { return }
        let w = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.stopped else { return }
                self.rearmItem = nil
                self.arm()
                if self.source != nil {
                    self.schedule()   // it is back: check it
                } else {
                    self.rearmDelay = min(self.rearmDelay * 2, 2.0)
                    self.scheduleRearm()
                }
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
