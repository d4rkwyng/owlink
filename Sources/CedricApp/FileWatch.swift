import AppKit
import CedricCore

/// A file changed by another process shows its bar without waiting for the
/// app to be activated (0.6.5). One `FileChangeWatch` per open editor tab
/// (all tabs, hidden ones too: a descriptor each, no work until it fires).
/// An event runs the existing `reloadIfChangedOnDisk` (a clean tab reloads,
/// one with edits gets the "Changed on disk" bar, a deleted file the
/// "deleted" bar), so Owlink's own saves, which noted their stamp, change
/// nothing. The tab on screen checks at once; a hidden tab only marks
/// itself stale, and `windowDidBecomeKey` (which always checks) runs it when
/// the tab is shown: no read or decode for a tab nobody is looking at.
extension EditorWindowController {
    func syncFileWatch() {
        guard !fileWatchClosed, tail == nil, let url = doc.fileURL, window != nil else {
            fileWatch?.stop(); fileWatch = nil
            return
        }
        if let w = fileWatch { w.retarget(url); return }
        fileWatch = FileChangeWatch(url: url, knownStamp: { [weak self] in self?.doc.diskStamp }) { [weak self] in self?.fileWatchFired() }
    }

    private func fileWatchFired() {
        guard window?.delegate === self else { return }
        guard isShownTab else {
            diskCheckPending = true
            fileWatchDeferrals += 1
            // A deleted file's text lives only in this tab: get it into a session buffer now, not at the next edit.
            if let url = doc.fileURL, !doc.missingOnDisk {
                missingFileProbe.check(url.path) { [weak self] in
                    guard let self, self.window?.delegate === self, self.doc.fileURL == url,
                          SessionSaveTiming.schedulesSaveOnHiddenWatchEvent(fileExists: false, alreadyMissing: self.doc.missingOnDisk) else { return }
                    self.onChange?(self)
                }
            }
            return
        }
        // A background catch-up read still running: ask again after it.
        if catchUpReads > 0 { fileWatch?.poke(); return }
        fileWatchChecks += 1
        reloadIfChangedOnDisk(inBackground: true)
    }
}
