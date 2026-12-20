import AppKit
import CedricCore

/// Closing a tab with unsaved edits to a real file keeps the edits for
/// Reopen Closed Tab (ClosedTabs.swift), but the file isn't written. Once
/// per launch, the tab that comes forward says so, with Save Now.
@MainActor
enum CloseNotice {
    static var shown = false
    /// The token of each tab's latest close (ClosedNoticeRules): a notice from an earlier close is refused.
    static var tokens: [UUID: UUID] = [:]
}

extension AppDelegate {
    /// A file tab with unsaved edits was closed: the notice, once per launch.
    func noteClosedUnsaved(_ binding: ClosedNoticeBinding, name: String) {
        guard !CloseNotice.shown else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, !CloseNotice.shown, let tab = self.currentTab ?? self.tabs.last else { return }
            CloseNotice.shown = true
            tab.showNotice(String(localized: "Your changes to “\(name)” weren’t saved to the file. Reopen Closed Tab (⇧⌘T) brings them back."),
                           buttons: [(String(localized: "Save Now"), { [weak self, weak tab] in
                               tab?.noticeBar?.isHidden = true
                               self?.saveClosedTab(binding)
                           })])
        }
    }

    /// Save Now: saves the tab the notice was made for (ClosedNoticeRules decides
    /// which, or none): the reopened tab, or the closed one reopened, saved
    /// (through the ⌘S conflict check) and, if that wrote the file, closed again.
    func saveClosedTab(_ binding: ClosedNoticeBinding) {
        let target = ClosedNoticeRules.target(for: binding, currentToken: CloseNotice.tokens[binding.tabID],
                                              open: tabs.map { (id: $0.doc.id, path: $0.doc.fileURL?.path) },
                                              closed: closedTabs.map { (id: $0.id, path: $0.path) })
        switch target {
        case .saveOpenTab(let i):
            _ = tabs[i].save()
        case .reopenClosedAndSave:
            guard let tab = reopenClosed(binding.tabID) else { return }
            // Reopened as untitled (the file is open again in another tab): leave it for the user.
            guard tab.doc.fileURL != nil else { return }
            if tab.save(later: { [weak tab] saved in if saved { tab?.window?.performClose(nil) } }) { tab.window?.performClose(nil) }
        case .refuse:
            NSSound.beep()
        }
    }

    /// Quit's Save As when only closed tabs' text is at risk: reopens the
    /// closed tab and runs Save As on it. `path` is the closed entry's file
    /// when it was chosen (nil: untitled); a tab that kept the id on another
    /// file is refused (ClosedNoticeRules.quitTarget), never saved over.
    func saveAsClosedTab(_ id: UUID, path: String?) {
        let target = ClosedNoticeRules.quitTarget(id: id, path: path,
                                                  open: tabs.map { (id: $0.doc.id, path: $0.doc.fileURL?.path) },
                                                  closed: closedTabs.map { (id: $0.id, path: $0.path) })
        let tab: EditorWindowController
        switch target {
        case .saveOpenTab(let i): tab = tabs[i]
        case .reopenClosedAndSave:
            guard let t = reopenClosed(id) else { return }
            tab = t
        case .refuse:
            NSSound.beep()
            return
        }
        tab.window?.makeKeyAndOrderFront(nil)
        DispatchQueue.main.async { _ = tab.saveAs() }
    }

    /// Reopens closed tab `id` as ⇧⌘T would (moved to the end of the list,
    /// not passed over): the tab, or nil if it didn't reopen.
    private func reopenClosed(_ id: UUID) -> EditorWindowController? {
        guard let i = closedTabs.lastIndex(where: { $0.id == id }) else { NSSound.beep(); return nil }
        let entry = closedTabs.remove(at: i)
        closedTabs.append(entry)
        closedTabsPassedOver.remove(id)
        let before = tabs.count
        reopenClosedTab(nil)
        guard tabs.count > before, let tab = tabs.last, tab.doc.id == id else { return nil }
        return tab
    }
}

