import AppKit
import CedricCore

/// Keep Mine and Keep What's in This Tab write over a version another app
/// saved. It is copied first (SafetyCopyStore.keepFile), kept for 30 days,
/// and opens from the notice or File › Open Overwritten Version….
@MainActor
enum OverwrittenVersions {
    /// Beside Replace in Files' undo copies when a check moves those.
    static var store = SafetyCopyStore(directory: DevEnvironment.values["CEDRIC_REPLACE_UNDO_DIR"].map {
        URL(fileURLWithPath: $0).deletingLastPathComponent().appendingPathComponent("overwritten", isDirectory: true)
    } ?? SafetyCopyStore.overwrittenRoot)

    private static let queue = DispatchQueue(label: "owlink.overwritten-versions", qos: .utility)

    static func pruneInBackground() {
        let store = store
        queue.async { store.pruneOverwritten() }
    }
}

extension EditorWindowController {
    /// Copies the file at `url`, then calls `proceed`, at once unless many
    /// bytes must be read. If no copy can be made, asks first: `proceed`
    /// then runs without one only if the user says so.
    func copyBeforeOverwriting(_ url: URL, saves: Bool, stale: @escaping @MainActor () -> Void,
                               proceed: @escaping @MainActor (SafetyCopy?) -> Void) {
        let store = OverwrittenVersions.store
        let quick = Result { try store.keepFile(at: url, readingBelow: DiskReloadPolicy.backgroundThreshold) }
        guard case .success(.bigRead) = quick else { finishCopy(quick, proceed: proceed); return }
        checkOffMain(url, saves: saves, read: { _ in Result { try store.keepFile(at: url) } }, cancelled: {}, stale: stale,
                     done: { [weak self] result in self?.finishCopy(result, proceed: proceed) })
    }

    private func finishCopy(_ result: Result<SafetyCopyStore.FileCopy, Error>, proceed: @escaping @MainActor (SafetyCopy?) -> Void) {
        switch result {
        case .success(.kept(let copy)):
            OverwrittenVersions.pruneInBackground()
            proceed(copy)
        case .success(.noFile): proceed(nil)
        case .success(.bigRead), .failure: askToOverwriteWithoutCopy { proceed(nil) }
        }
    }

    private func askToOverwriteWithoutCopy(_ proceed: @escaping @MainActor () -> Void) {
        guard let window, window.attachedSheet == nil else { NSSound.beep(); return }
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = String(localized: "Owlink couldn’t keep a copy of the other version of “\(doc.displayName)”.")
        a.informativeText = String(localized: "If you keep this tab’s text, the version on disk is replaced for good. To save both, cancel and use Save As….")
        // Escape cancels; replacing takes a click.
        a.addButton(withTitle: String(localized: "Cancel")).keyEquivalent = "\u{1b}"
        let replace = a.addButton(withTitle: String(localized: "Replace Without a Copy"))
        replace.keyEquivalent = ""
        replace.hasDestructiveAction = true
        a.beginSheetModal(for: window) { response in
            MainActor.assumeIsolated { if response == .alertSecondButtonReturn { proceed() } }
        }
    }

    func showOverwrittenNotice(_ copy: SafetyCopy) {
        showNotice(String(localized: "The other version of “\(copy.displayName)” is kept for \(SafetyCopyStore.overwrittenDays) days."),
                   buttons: [(String(localized: "Open Copy"), { [weak self] in
                       self?.noticeBar?.isHidden = true
                       (NSApp.delegate as? AppDelegate)?.openOverwrittenVersion(copy)
                   })])
    }
}

extension AppDelegate {
    /// File › Open Overwritten Version…: the only copy, or a choice of them.
    @objc func openOverwrittenVersionMenu(_ sender: Any?) {
        guard let tab = currentTab, let url = tab.doc.fileURL, let window = tab.window, window.attachedSheet == nil else { NSSound.beep(); return }
        let copies = OverwrittenVersions.store.copies(forDocumentPath: SafetyCopyStore.overwrittenPath(url))
        guard let first = copies.first else {
            tab.showNotice(String(localized: "No overwritten versions of “\(tab.doc.displayName)” are kept."), buttons: [])
            return
        }
        guard copies.count > 1 else { openOverwrittenVersion(first); return }
        let a = NSAlert()
        a.messageText = String(localized: "Open which version of “\(tab.doc.displayName)”?")
        a.informativeText = String(localized: "Each was on disk when you chose to keep your own text. It opens in a new tab.")
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 280, height: 26), pullsDown: false)
        for copy in copies {
            // Added to the menu itself: addItem(withTitle:) drops one with the same title.
            popup.menu?.addItem(NSMenuItem(title: String(localized: "Replaced \(copy.savedAt.formatted(date: .abbreviated, time: .standard))"),
                                           action: nil, keyEquivalent: ""))
        }
        popup.setAccessibilityLabel(String(localized: "Version"))
        a.accessoryView = popup
        a.addButton(withTitle: String(localized: "Open"))
        a.addButton(withTitle: String(localized: "Cancel"))
        a.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                guard response == .alertFirstButtonReturn, copies.indices.contains(popup.indexOfSelectedItem) else { return }
                self?.openOverwrittenVersion(copies[popup.indexOfSelectedItem])
            }
        }
    }

    /// The copy's text in a new untitled tab, so saving it never touches
    /// the file or the copy. Read off the main thread.
    func openOverwrittenVersion(_ copy: SafetyCopy) {
        let url = OverwrittenVersions.store.fileURL(of: copy)
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try DocumentRead.read(url).0 }
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.showOverwrittenVersion(copy, at: url, result) }
            }
        }
    }

    private func showOverwrittenVersion(_ copy: SafetyCopy, at url: URL, _ result: Result<DecodedText, Error>) {
        guard !terminating else { return }
        guard case .success(let read) = result, !read.looksBinary else {
            let a = NSAlert()
            a.messageText = String(localized: "The kept version of “\(copy.displayName)” can’t be opened as text.")
            a.addButton(withTitle: String(localized: "Show in Finder"))
            a.addButton(withTitle: String(localized: "Cancel"))
            if a.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            return
        }
        let stem = (copy.displayName as NSString).deletingPathExtension
        let open = tabs.filter { $0.doc.fileURL == nil }.map(\.doc.untitledName)
        let doc = EditorDocument(untitledName: UntitledNames.next(open: open, base: String(localized: "\(stem) (other version)")))
        doc.apply(read)
        doc.languageChoice = .forFile(named: copy.displayName, content: read.text)
        let tab = makeTab(doc, text: read.text)
        doc.markDirtyFromSession()
        tab.updateTitle()
    }
}
