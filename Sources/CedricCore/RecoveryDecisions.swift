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

    /// Whether a change may arm the periodic ("leading") save.
    public static func allowsLeadingSave(tabs: [TabState]) -> Bool {
        // A large tab whose current text is already in its buffer costs nothing
        // to save again (the buffer is not rewritten); only one still being typed in does.
        !tabs.contains { $0.isLarge && $0.isDirty && !$0.writtenCurrent }
    }

    /// A hidden tab's file watcher fired: whether to schedule a session save.
    /// A hidden tab only marks itself stale, so a deleted file's text, held by
    /// that tab alone, would reach no session save until something else changed.
    public static func schedulesSaveOnHiddenWatchEvent(fileExists: Bool, alreadyMissing: Bool) -> Bool {
        !fileExists && !alreadyMissing
    }
}

extension CLIHandoff {
    /// `cedric -`: the temp copy is the only copy for a one-shot producer;
    /// it goes only once a tab holds the text.
    public static func removesStdinTempFile(tabTookText: Bool) -> Bool {
        tabTookText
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
