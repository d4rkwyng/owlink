import Foundation

/// Which reloads of a tab changed on disk may block the main thread
/// (astra-582): selecting a tab reads its file again, and a big file read and
/// decoded there froze every window for as long as the read took.
public enum DiskReloadPolicy {
    /// Files at least this big are read again off the main thread.
    public static let backgroundThreshold: Int64 = 4 << 20

    /// Whether a clean text tab's file (`fileSize` bytes; nil if unknown)
    /// is read again in the background. Small files stay synchronous: the
    /// text is there the moment the tab is shown.
    public static func readsInBackground(fileSize: Int64?) -> Bool {
        (fileSize ?? 0) >= backgroundThreshold
    }

    /// A tab holding a binary file (hex view) changed on disk: only what the
    /// hex view needs is refreshed, the descriptor and the length (pages are
    /// read as they scroll into view). Nothing is read or decoded here.
    /// Returns the stamp of the file now opened, from the same descriptor
    /// as the length, and the held text, which is dropped (empty): Open as
    /// Text reads and decodes the file when it is asked for, as it does for
    /// a binary file that was never decoded.
    public static func refreshHeld(_ source: HexSource) throws -> (stamp: DiskStamp, heldText: String) {
        (try source.reopen(), "")
    }
}
