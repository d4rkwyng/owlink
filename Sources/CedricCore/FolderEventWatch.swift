import Foundation

/// Tells when a folder's own entries change (one kqueue descriptor, no
/// stream of its subfolders). For a repository's `.git`: HEAD and the index
/// are replaced by rename, which is a write to the folder.
///
/// `open` can block for as long as a network volume doesn't answer, so it
/// runs on this watch's own queue, never on the main thread.
@MainActor
public final class FolderEventWatch {
    private let onChange: () -> Void
    private var source: DispatchSourceFileSystemObject?
    private var stopped = false
    /// Opening took longer than this: `onChange` runs once when it is done,
    /// for changes nobody was watching for yet.
    nonisolated static let slowOpen: TimeInterval = 0.5

    /// `opening` is for the tests (an open that hangs).
    public init(path: String, opening: @escaping @Sendable (String) -> Int32 = { open($0, O_EVTONLY | O_CLOEXEC) }, onChange: @escaping () -> Void) {
        self.onChange = onChange
        let started = DispatchTime.now()
        DispatchQueue(label: "owlink.folder-events.open", qos: .utility).async { [weak self] in
            let fd = opening(path)
            guard fd >= 0 else { return }
            let slow = Double(DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds) / 1e9 > Self.slowOpen
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, !self.stopped else { close(fd); return }
                    self.watch(fd)
                    if slow { self.onChange() }
                }
            }
        }
    }

    public var isWatching: Bool { source != nil }

    private func watch(_ fd: Int32) {
        let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete, .attrib], queue: .main)
        s.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.onChange() } }
        s.setCancelHandler { close(fd) }
        s.resume()
        source = s
    }

    /// The owner calls this when it is done: it closes the descriptor.
    public func stop() {
        stopped = true
        source?.cancel()
        source = nil
    }
}
