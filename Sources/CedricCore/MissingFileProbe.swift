import Foundation

/// "Is the file gone?" for a tab nobody is looking at, asked off the main thread: on a network volume that stopped
/// answering, the question itself can take minutes (astra-693). One at a time per tab; an event that comes meanwhile
/// asks once more after it, so the last answer is about the file as it is.
@MainActor
public final class MissingFileProbe {
    private let exists: @Sendable (String) -> Bool
    private var running = false
    private var again: (() -> Void)?

    public init(exists: @escaping @Sendable (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) {
        self.exists = exists
    }

    /// `missing` runs on the main thread, later, and only if nothing is at `path`.
    public func check(_ path: String, missing: @escaping @MainActor () -> Void) {
        guard !running else {
            again = { [weak self] in self?.check(path, missing: missing) }
            return
        }
        running = true
        let exists = exists
        // A thread of its own: a question that waits for minutes must not use up the shared queues' threads, nor wait for one.
        Thread.detachNewThread { [weak self] in
            let there = exists(path)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.running = false
                    if let next = self.again { self.again = nil; next(); return }
                    if !there { missing() }
                }
            }
        }
    }
}
