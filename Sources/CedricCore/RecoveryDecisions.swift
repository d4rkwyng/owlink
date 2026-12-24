import Foundation

/// The decisions behind a batch of Mac recovery fixes (astra-544, 545, 236,
/// 522, 459, 460/546, 364, 372), kept here so they are unit tested; the app
/// only acts on them.

/// Reopen Closed Tab (and so Save Now on a closed tab's notice).
public enum ClosedTabRestore {
    public enum DiskReaction: Equatable, Sendable {
        /// Nothing changed on disk.
        case none
        /// A clean tab takes the disk text.
        case reload
        /// Unsaved text stays; the "Changed on disk" bar asks.
        case showChangedBar
    }

    /// Whether the reopened tab must already count as unsaved when it is
    /// first shown. The window becoming key checks the disk at once; a tab
    /// still clean then takes the disk text and the recovered text is gone.
    public static func isUnsavedWhenShown(hasBuffer: Bool, pathGone: Bool) -> Bool {
        hasBuffer || pathGone
    }

    /// What the disk check does when the tab is shown.
    public static func reactionOnShow(unsaved: Bool, diskChanged: Bool) -> DiskReaction {
        guard diskChanged else { return .none }
        return unsaved ? .showChangedBar : .reload
    }
}

/// "Keep What's in This Tab" in the save-conflict sheet.
public enum KeepOverDisk {
    public enum Action: Equatable, Sendable {
        /// Write the tab's text over the file as the sheet saw it.
        case write(expecting: DiskStamp?)
        /// The file changed again while the sheet was open: ask again.
        case askAgain
        /// Nothing to write (never right for an explicit Keep).
        case skip
    }

    /// `shown`: the file's stamp when the sheet was put up; `now`: at the click.
    public static func action(edited: EditedState, shown: DiskStamp?, now: DiskStamp?) -> Action {
        // The file is no longer what the sheet asked about (saved again from
        // another window, say): the answer was for a different file.
        if DiskStamp.changed(known: shown, current: now) { return .askAgain }
        // The file the sheet asked about is gone (renamed or deleted from
        // another window): a nil stamp reads as "unchanged", and writing now
        // would recreate the old path (astra-597). Ask again.
        if shown?.modified != nil, now == nil { return .askAgain }
        // Explicit choice: written even when the tab is clean (a failed reload
        // left the old text on screen), which `CleanSave` would skip.
        return .write(expecting: shown)
    }
}

/// When the session (crash recovery) is saved.
public enum SessionSaveTiming {
    public struct TabState: Sendable {
        public let isLarge: Bool
        public let isDirty: Bool
        /// Its current text is already in the session buffer.
        public let writtenCurrent: Bool
        public init(isLarge: Bool, isDirty: Bool, writtenCurrent: Bool) {
            self.isLarge = isLarge; self.isDirty = isDirty; self.writtenCurrent = writtenCurrent
        }
    }

    /// Whether a change may arm the periodic ("leading") save. Always: a
    /// large tab being typed in used to turn it off for every tab, and a
    /// crash then lost an unrelated draft (astra-30). The leading save
    /// leaves that large tab's text to the trailing save instead
    /// (defersInLeadingSave).
    public static func allowsLeadingSave(tabs: [TabState]) -> Bool {
        true
    }

    /// A leading save doesn't copy this tab's text: a large tab whose
    /// current text isn't in its buffer yet. The trailing save, 1.5 s
    /// after the last change, writes it.
    public static func defersInLeadingSave(isLarge: Bool, writtenCurrent: Bool) -> Bool {
        isLarge && !writtenCurrent
    }

    /// A hidden tab's file watcher fired: whether to schedule a session save.
    /// A hidden tab only marks itself stale, so a deleted file's text, held by
    /// that tab alone, would reach no session save until something else changed.
    public static func schedulesSaveOnHiddenWatchEvent(fileExists: Bool, alreadyMissing: Bool) -> Bool {
        !fileExists && !alreadyMissing
    }


    /// Choices presented when the final session save fails during quit.
    public enum QuitSaveChoice: String, Equatable, Sendable {
        case keepOpen = "keep"
        case saveAs = "saveas"
        case retry = "retry"
        case quitAnyway = "quit"
    }

    /// What to do after the user answers the failed-quit-save alert (astra-288).
    /// saveSession(sync: true, quitting: true) invalidates both autosave timers
    /// and skips failure notice/retry while quitting, so cancelling the quit
    /// (Keep Owlink Open or Save As) must surface the backup notice and rearm
    /// the retry timer immediately without waiting for another edit.
    public struct QuitSaveCancelPlan: Equatable, Sendable {
        public let showBackupNotice: Bool
        public let rearmRetry: Bool
        public init(showBackupNotice: Bool, rearmRetry: Bool) {
            self.showBackupNotice = showBackupNotice
            self.rearmRetry = rearmRetry
        }
    }

    public static func afterFailedQuitSave(_ choice: QuitSaveChoice) -> QuitSaveCancelPlan {
        switch choice {
        case .keepOpen, .saveAs:
            return QuitSaveCancelPlan(showBackupNotice: true, rearmRetry: true)
        case .retry, .quitAnyway:
            return QuitSaveCancelPlan(showBackupNotice: false, rearmRetry: false)
        }
    }
}

extension CLIHandoff {
    /// `cedric -`: the temp copy is the only copy for a one-shot producer;
    /// it goes only once a tab holds the text.
    public static func removesStdinTempFile(tabTookText: Bool) -> Bool {
        tabTookText
    }

    /// After a session save that worked: the text is in the session, saved
    /// to a file, or its tab was closed.
    public static func stdinTextIsKept(bufferWritten: Bool, tabOpen: Bool, unsaved: Bool) -> Bool {
        bufferWritten || !tabOpen || !unsaved
    }
}

extension BinaryHeldPolicy {
    /// The text a held (hex) tab will show for Open as Text after Reopen with
    /// Encoding decoded the file as `reopened`.
    public static func heldText(afterReopening reopened: String, current: String) -> String {
        // Open as Text shows `held`: after a Reopen it must be the new decode,
        // or a save writes the old encoding's text in the new encoding.
        reopened
    }
}

/// A tab whose text differs from its file on disk, or whose file is missing
/// or unreadable, is never clean and always has a session buffer scheduled
/// (astra-586, 595): the text on screen may be the only copy.
public enum DiskLossGuard {
    public struct Plan: Equatable, Sendable {
        /// The tab must count as unsaved (so quit and the session write its buffer).
        public let markUnsaved: Bool
        /// The change must schedule a session save now, not at the next edit.
        public let schedulesSessionSave: Bool
    }

    /// ⌘S found no file at the path and the write failed too (its folder is
    /// gone with an unmounted volume, or a file came back meanwhile): the
    /// text on screen may be the only copy.
    public static func afterFailedSaveOfMissing() -> Plan {
        Plan(markUnsaved: true, schedulesSessionSave: true)
    }

    /// A clean tab's file changed on disk and reading it failed (a folder or
    /// an unreadable file now at the path): the text on screen stays, and it
    /// is the only copy.
    public static func afterFailedReload(isDirty: Bool) -> Plan {
        Plan(markUnsaved: true, schedulesSessionSave: true)
    }

    /// Keep Mine over a changed file: the tab is unsaved until the next save.
    public static func afterKeepMine() -> Plan {
        Plan(markUnsaved: true, schedulesSessionSave: true)
    }
}

extension ClosedTabRestore {
    /// What Reopen Closed Tab does with the read of a closed tab's buffer.
    public enum BufferAction: Equatable, Sendable {
        /// Reopen with this text; the buffer file holds it.
        case reopen(String)
        /// Leave the buffer held and the entry on the list: the text is
        /// not lost, only not readable now (it may come back).
        case holdAndKeepEntry(why: String)
    }

    /// "Remove from Reopen list" on the notice for a held closed tab (astra-614):
    /// only that entry leaves the list; no buffer file is touched (it stays held,
    /// and normal pruning deals with it if it ever comes back). Never timed.
    public struct EntryRemoval: Equatable, Sendable {
        public let remaining: [SessionTab]
        /// Always false: removing an entry never deletes a buffer file.
        public let deletesBufferFile: Bool
    }

    public static func removeEntry(_ id: UUID, from closed: [SessionTab]) -> EntryRemoval {
        EntryRemoval(remaining: closed.filter { $0.id != id }, deletesBufferFile: false)
    }

    public static func action(forBufferRead r: SessionStore.BufferRead) -> BufferAction {
        switch r {
        case .text(let t): return .reopen(t)
        case .missing: return .holdAndKeepEntry(why: "the buffer file isn’t there right now")
        case .unreadable(let why): return .holdAndKeepEntry(why: why)
        }
    }
}

/// Coming back to Owlink (`applicationDidBecomeActive`), astra-53.
public enum ActivationReload {
    public enum Action: Equatable, Sendable {
        /// Check the file now (a big one off the main thread).
        case checkNow
        /// A hidden tab: mark it stale; checked when it is shown.
        case deferUntilShown
    }

    /// Only the tabs on screen are checked when the app comes back; a
    /// hidden tab's check waits until it is shown, so returning never
    /// reads and decodes every changed tab before the window responds.
    public static func action(isShown: Bool) -> Action {
        isShown ? .checkNow : .deferUntilShown
    }
}
