import Foundation

/// What ⌘S does on a tab (astra-511). A save replaces the file's inode (the
/// writer renames a new file over the name), so a program still appending to
/// the old file (a log, `exec 3>>live.log`) loses every later append, and a
/// hard link is split. A tab with nothing to save therefore never writes:
/// ⌘S on it is a no-op on disk.
public enum CleanSave {
    public enum Action: Equatable, Sendable {
        /// Write the tab's bytes to its file.
        case write
        /// Leave the file alone: the tab is exactly what is on disk.
        case skip
        /// The file changed since it was read or saved here: ask first.
        case askConflict
    }

    /// The whole decision after the read-only check (a separate early
    /// return before any look at the disk, kept in the controller).
    /// Order: a file changed on disk is asked about first, always (even for
    /// a clean tab, so the skip never hides a change); then a tab with
    /// nothing to save is skipped; else write.
    /// `edited`: the tab's unsaved state. It is dirty for an edit, a line
    /// ending or encoding conversion (`noteFormatChange`), Keep Mine over a
    /// disk change, and a file that went missing, so none of those skip.
    /// `hasFile`: the tab has a file of its own (a never-saved tab, and Save
    /// As, write to a new file and always write). `fileExists`: the file is
    /// still at its path (a deleted file is written back).
    /// `changedOnDisk`: `DiskStamp.changed(known:current:)` for the tab's file.
    public static func action(edited: EditedState, hasFile: Bool, fileExists: Bool, changedOnDisk: Bool) -> Action {
        if changedOnDisk { return .askConflict }
        guard hasFile, fileExists, !edited.isDirty else { return .write }
        return .skip
    }
}
