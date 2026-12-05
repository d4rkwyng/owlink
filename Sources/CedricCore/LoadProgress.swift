import Foundation

/// How far a big file's read has got, and whether the user has asked to
/// stop it. One is shared between the thread that reads (it reports bytes
/// as they arrive and looks for a cancel between reads) and the main
/// thread (it draws the progress bar and handles Cancel). Reading into a
/// tab creates nothing on disk: a cancelled read just throws
/// `userCancelled` and whatever was read is let go.
public final class LoadProgress: @unchecked Sendable {
    public enum Phase: Sendable, Equatable {
        /// Bytes are coming off the disk (a fraction is known).
        case reading
        /// All bytes are in: decoding, indexing (no fraction).
        case preparing
    }

    /// Files at least this big (bytes) show a notice and progress while
    /// they open, on the Mac (in the background, `AppDelegate.backgroundOpenBytes`)
    /// and on iOS.
    public static let showBytes = 16 * 1024 * 1024
    /// Files at least this big (bytes) are told they will open in large-document
    /// mode (`LargeDocument.sizeThreshold` counts UTF-16 units, about one per
    /// byte of ASCII, so this is "likely", never promised).
    public static let largeModeBytes = LargeDocument.sizeThreshold

    /// The most one `read` call asks for while progress is reported, so a
    /// cancel is seen within one chunk (about 10 ms from a fast disk).
    public static let readChunk = 4 * 1024 * 1024

    private let lock = NSLock()
    private var _total = 0
    private var _done = 0
    private var _cancelled = false
    private var _phase = Phase.reading

    /// Tests only: runs on the reading thread after each report, with bytes
    /// done and total. A test cancels from here, so where a cancel lands
    /// never depends on timing.
    nonisolated(unsafe) public var onAdvanceForTests: (@Sendable (Int, Int) -> Void)?

    /// Check builds only (CEDRIC_OPEN_PACE_MS, set by the app when
    /// `DevEnvironment.checksEnabled`): seconds the reading thread waits after
    /// each chunk, so a VM check can look at the panel and press Cancel
    /// while a file is still being read. Zero in every shipped build.
    nonisolated(unsafe) public var pauseAfterChunkForChecks: TimeInterval = 0

    public init() {}

    public func begin(total: Int) {
        lock.lock(); _total = max(total, 0); _done = 0; _phase = .reading; lock.unlock()
    }

    public func advance(to done: Int) {
        lock.lock(); _done = done; let t = _total; lock.unlock()
        onAdvanceForTests?(done, t)
        if pauseAfterChunkForChecks > 0 { Thread.sleep(forTimeInterval: pauseAfterChunkForChecks) }
    }

    public func setPhase(_ p: Phase) {
        lock.lock(); _phase = p; lock.unlock()
    }

    public func cancel() {
        lock.lock(); _cancelled = true; lock.unlock()
    }

    public var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return _cancelled }
    public var phase: Phase { lock.lock(); defer { lock.unlock() }; return _phase }
    public var bytesDone: Int { lock.lock(); defer { lock.unlock() }; return _done }
    public var bytesTotal: Int { lock.lock(); defer { lock.unlock() }; return _total }

    /// 0...1 while reading a file whose size is known, else nil.
    public var fraction: Double? {
        lock.lock(); defer { lock.unlock() }
        guard _phase == .reading, _total > 0 else { return nil }
        return min(1, Double(_done) / Double(_total))
    }

    /// Throws `userCancelled` once cancelled.
    public func check() throws {
        if isCancelled { throw CocoaError(.userCancelled) }
    }

    public static func isCancel(_ error: Error) -> Bool {
        (error as? CocoaError)?.code == .userCancelled
    }

    /// The text of the notice: what is happening, and, for a file that will
    /// probably open in large-document mode, what that turns off. US English.
    public static func notice(name: String, bytes: Int) -> (title: String, detail: String?) {
        let title = String(localized: "Opening “\(name)”")
        guard bytes >= largeModeBytes else { return (title, nil) }
        return (title, String(localized: "This is a very large file (\(byteCountText(bytes))). Owlink opens it in large-document mode: colors, spell check and the owl are paused so typing stays fast."))
    }

    /// "212.4 MB": decimal megabytes, one decimal place, `.` as the separator (a fixed format, not locale-dependent).
    public static func byteCountText(_ bytes: Int) -> String {
        let mb = Double(bytes) / 1_000_000
        if mb >= 1000 { return String(format: "%.1f GB", mb / 1000) }
        return String(format: "%.0f MB", mb)
    }

    /// "120 of 212 MB" while reading, "Preparing…" after.
    public static func statusText(phase: Phase, done: Int, total: Int) -> String {
        switch phase {
        case .preparing: return String(localized: "Preparing the text…")
        case .reading:
            guard total > 0 else { return String(localized: "Reading…") }
            return String(localized: "Read \(byteCountText(done)) of \(byteCountText(total))")
        }
    }
}
