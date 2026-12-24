import Foundation
import Testing
@testable import CedricCore

@Suite struct EditedIndicatorTests {
    @Test func cleanTitleIsExactlyTheName() {
        #expect(EditedIndicator.windowTitle(displayName: "notes.md", isDirty: false) == "notes.md")
        #expect(EditedIndicator.windowTitle(displayName: "Untitled", isDirty: false) == "Untitled")
        // A name that already ends in a bullet is left as it is.
        #expect(EditedIndicator.windowTitle(displayName: "list •", isDirty: false) == "list •")
    }

    @Test func dirtyTitleEndsInTheMark() {
        #expect(EditedIndicator.windowTitle(displayName: "notes.md", isDirty: true) == "notes.md •")
        #expect(EditedIndicator.windowTitle(displayName: "Untitled 2", isDirty: true) == "Untitled 2 •")
        #expect(EditedIndicator.mark == " •")
    }

    @Test func accessibilityTitleSaysEdited() {
        #expect(EditedIndicator.accessibilityTitle(displayName: "notes.md", isDirty: false, edited: "Edited") == "notes.md")
        #expect(EditedIndicator.accessibilityTitle(displayName: "notes.md", isDirty: true, edited: "Edited") == "notes.md, Edited")
        #expect(EditedIndicator.accessibilityTitle(displayName: "Untitled", isDirty: true, edited: "Bearbeitet") == "Untitled, Bearbeitet")
    }
}

@Suite struct EditedStateTests {
    @Test func newUntitledIsCleanAndEmptyAgainIsClean() {
        var s = EditedState()
        #expect(!s.isDirty)
        s.textChanged(to: "a")
        #expect(s.isDirty)
        // Undo back to empty.
        s.textChanged(to: "")
        #expect(!s.isDirty)
    }

    @Test func undoBackToTheSavedTextIsClean() {
        var s = EditedState()
        s.saved("alpha\n")
        #expect(!s.isDirty)
        s.textChanged(to: "xalpha\n")
        #expect(s.isDirty)
        // Same length, different text: still unsaved.
        s.textChanged(to: "alphb\n")
        #expect(s.isDirty)
        s.textChanged(to: "alpha\n")
        #expect(!s.isDirty)
        // Redo away and back again.
        s.textChanged(to: "xalpha\n")
        #expect(s.isDirty)
        s.textChanged(to: "alpha\n")
        #expect(!s.isDirty)
    }

    @Test func theBaselineIsACopyNotTheLiveBuffer() {
        let buffer = NSMutableString(string: "saved")
        var s = EditedState()
        s.saved(buffer)
        buffer.append(" and typed")
        s.textChanged(to: buffer)
        #expect(s.isDirty)
        buffer.setString("saved")
        s.textChanged(to: buffer)
        #expect(!s.isDirty)
    }

    @Test func aSaveMovesTheBaseline() {
        var s = EditedState()
        s.saved("one")
        s.textChanged(to: "two")
        s.saved("two")
        #expect(!s.isDirty)
        // Undo after a save: the old text is now the unsaved one.
        s.textChanged(to: "one")
        #expect(s.isDirty)
    }

    @Test func aFormatChangeStaysUnsavedUntilSaved() {
        var s = EditedState()
        s.saved("text\n")
        s.noteFormatChange()
        #expect(s.isDirty && s.formatChanged)
        // Typing and undoing doesn't clear a line-ending or encoding change.
        s.textChanged(to: "text\nx")
        s.textChanged(to: "text\n")
        #expect(s.isDirty)
        s.saved("text\n")
        #expect(!s.isDirty && !s.formatChanged)
    }

    @Test func sessionAndMissingBuffersStayUnsaved() {
        var s = EditedState()
        s.saved("restored")
        s.forceDirty()
        #expect(s.isDirty && s.forced)
        s.textChanged(to: "restored!")
        s.textChanged(to: "restored")
        #expect(s.isDirty)
        s.saved("restored")
        #expect(!s.isDirty && !s.forced)
    }

    /// astra-102: Keep Mine only updated the disk stamp, so editing back to the
    /// baseline text showed the tab clean while the file held the other version.
    @Test func keepMineStaysUnsavedWhenEditsAreUndoneToTheBaseline() {
        var s = EditedState()
        s.saved("old text\n")                  // baseline; the file then changed on disk
        s.textChanged(to: "my text\n")
        #expect(s.isDirty)
        s.keepMine()
        s.textChanged(to: "old text\n")         // undo back to the baseline text
        #expect(s.isDirty, "the file holds the other version: a save would change it")
        s.textChanged(to: "my text\n")
        #expect(s.isDirty)
        s.saved("my text\n")                    // the save writes this tab's text
        #expect(!s.isDirty && !s.forced)
        s.textChanged(to: "old text\n")
        #expect(s.isDirty, "an ordinary edit after the save is unsaved as before")
    }

    /// A file that comes back (Undo of Move to Trash): letting go of the
    /// forced flag leaves a clean buffer clean and an edited one unsaved.
    /// Missing file, then an edit, then back to exactly the saved text: the
    /// flag from the missing file is all that is left, and the file coming
    /// back (identical bytes) releases it: clean.
    @Test func editedThenRevertedWhileMissingIsCleanWhenTheFileReturns() {
        var s = EditedState()
        s.saved("saved text\n")
        s.fileWentMissing()                        // showFileMissing
        s.textChanged(to: "saved text\nmore")
        s.textChanged(to: "saved text\n")     // reverted
        #expect(s.isDirty && !s.textDiffers)  // still held by the missing-file flag
        s.fileIsBack(unchanged: true)                     // the file is back, same bytes
        #expect(!s.isDirty)
    }

    @Test func releasingTheForcedFlagKeepsRealEdits() {
        var clean = EditedState()
        clean.saved("same bytes")
        clean.fileWentMissing()
        clean.fileIsBack(unchanged: true)
        #expect(!clean.isDirty && !clean.forced)

        var edited = EditedState()
        edited.saved("same bytes")
        edited.fileWentMissing()
        edited.textChanged(to: "same bytes!")
        edited.fileIsBack(unchanged: true)
        #expect(edited.isDirty && !edited.forced)
        edited.textChanged(to: "same bytes")
        #expect(!edited.isDirty)

        var format = EditedState()
        format.saved("x")
        format.fileWentMissing()
        format.noteFormatChange()
        format.fileIsBack(unchanged: true)
        #expect(format.isDirty)
    }

    /// Keep Mine on a file that came back before anything noticed (dl-train-1
    /// round 2, finding 3): the next look found that file unchanged since
    /// and made the tab clean with another text than the file's.
    @Test func theFileBeingBackDoesNotUndoKeepMine_FIXS3() {
        for unchanged in [true, false] {
            var s = EditedState()
            s.saved("mine")
            s.fileWentMissing()
            s.keepMine()
            s.fileIsBack(unchanged: unchanged)
            #expect(s.isDirty)
            s.saved("mine")
            #expect(!s.isDirty)
        }
    }

    /// Keep Open, then another file at the path: the text may be the only
    /// copy, so the tab stays unsaved (asked about, never reloaded over).
    @Test func anotherFileAfterKeepOpenLeavesTheTextUnsaved_FIXS5() {
        var s = EditedState()
        s.saved("the only copy")
        s.fileWentMissing()
        s.keepTextOfMissing()
        s.fileIsBack(unchanged: false)
        #expect(s.isDirty)
        // Still, whatever that file does next; a save settles it.
        s.fileIsBack(unchanged: true)
        #expect(s.isDirty)
        s.saved("the only copy")
        #expect(!s.isDirty)
    }

    /// The same file back, or no choice made: clean again, so the look after it reloads.
    @Test func theSameFileBackOrNoChoiceMadeIsCleanAgain_GUARDS5() {
        var kept = EditedState()
        kept.saved("text")
        kept.fileWentMissing()
        kept.keepTextOfMissing()
        #expect(kept.isDirty)
        kept.fileIsBack(unchanged: true)
        #expect(!kept.isDirty)
        // Gone again: the earlier Keep Open was about the last time.
        kept.fileWentMissing()
        kept.fileIsBack(unchanged: false)
        #expect(!kept.isDirty)
    }

    /// After a quit the tab comes back from its buffer, unsaved by
    /// definition: no file that turns up makes it clean.
    @Test func aRestoredTabOfAMissingFileStaysUnsaved_GUARDS5() {
        for unchanged in [true, false] {
            var s = EditedState()
            s.saved("text")
            s.forceDirty()
            s.fileWentMissing()
            s.fileIsBack(unchanged: unchanged)
            #expect(s.isDirty)
        }
    }

    /// Edited, the file deleted, the edit undone: the text is the saved one,
    /// but no file holds it, so the tab isn't clean. The same file back: clean.
    @Test func anEditUndoneWhileTheFileIsGoneIsUnsaved_FIXM6() {
        var s = EditedState()
        s.saved("text")
        s.textChanged(to: "text typed")
        let became = s.fileWentMissing()
        #expect(!became, "it was unsaved already")
        s.textChanged(to: "text")
        #expect(!s.textDiffers)
        #expect(s.isDirty)
        s.fileIsBack(unchanged: true)
        #expect(!s.isDirty)
    }

    /// A file that is back never makes a really edited tab clean; a clean
    /// tab says it became unsaved, once.
    @Test func aReallyEditedTabStaysUnsavedWhenTheFileIsBack_GUARDM6() {
        for unchanged in [true, false] {
            var s = EditedState()
            s.saved("text")
            s.textChanged(to: "text typed")
            s.fileWentMissing()
            s.fileIsBack(unchanged: unchanged)
            #expect(s.isDirty)
            s.textChanged(to: "text")
            #expect(!s.isDirty)
            let first = s.fileWentMissing(), again = s.fileWentMissing()
            #expect(first && !again)
        }
    }

    @Test func anUnknownBaselineIsUnsavedAfterAnyChange() {
        var s = EditedState(savedText: nil)
        #expect(!s.isDirty)
        s.textChanged(to: "")
        #expect(s.isDirty)
        var t = EditedState()
        t.saved(nil)
        t.textChanged(to: "same")
        #expect(t.isDirty)
    }
}

/// 0.5.4 QA, should round 2: the text has every break as LF, so a CRLF
/// deleted and Return typed back at the same place was the saved text
/// again: the tab clean, and autosave and closing skipped a change a save
/// writes. The breaks count toward unsaved too.
@Suite struct EditedStateBreaksTests {
    @Test func aChangedBreakIsUnsavedUntilItIsBackOrSaved() {
        let saved = LineBreaks(dominant: .lf, others: [LineBreaks.entry(1, .crlf)])
        var e = EditedState(savedText: "a\nb\n")
        e.saved("a\nb\n" as NSString, breaks: saved)
        #expect(!e.isDirty)
        // The CRLF deleted, an LF typed back: same text, other breaks.
        var now = saved
        now.replace(NSRange(location: 1, length: 1), newLength: 0)
        now.replace(NSRange(location: 1, length: 0), newLength: 1)
        e.textChanged(to: "a\nb\n")
        e.breaksChanged(to: now)
        #expect(!e.textDiffers)
        #expect(e.isDirty, "the break changed: unsaved")
        // Undo gives the CRLF back: clean again.
        e.breaksChanged(to: saved)
        #expect(!e.isDirty)
        // Saved with the LF: that is the baseline now.
        e.breaksChanged(to: now)
        e.saved("a\nb\n" as NSString, breaks: now)
        #expect(!e.isDirty)
        e.breaksChanged(to: now)
        #expect(!e.isDirty)
        // No odd break either way is the same as none at all.
        var plain = EditedState(savedText: "x")
        plain.breaksChanged(to: LineBreaks(dominant: .lf))
        #expect(!plain.isDirty)
        // A fingerprinted (long) baseline keeps its breaks too.
        var long = EditedState(savedText: nil, snapshotLimit: 4, chunk: 4)
        long.saved("abcdef\n" as NSString, breaks: saved)
        long.breaksChanged(to: now)
        #expect(long.isDirty)
    }

    /// Follow File's appends grow the breaks in place: the saved baseline
    /// shared their array, so each append to a growing mixed log copied
    /// every break so far (Sol round 2). In place, the storage moves only
    /// when it grows (log2 of the count), not at every append.
    @Test func followAppendsGrowTheBreaksInPlace() {
        var breaks: LineBreaks? = LineBreaks(dominant: .lf, others: [LineBreaks.entry(1, .crlf)])
        var e = EditedState(savedText: nil)
        e.saved("a\nb\n" as NSString, breaks: breaks, ending: .lf)
        let chunk = LineBreaks(dominant: .lf, others: [LineBreaks.entry(1, .crlf)])
        var moves = 0
        var address = breaks?.othersAddress
        let appends = 2_000
        for k in 0..<appends {
            e.extendSaved(breaks: &breaks) { $0?.append(chunk, at: 4 + 2 * k) }
            #expect(!e.isDirty)
            // What markSaved does after each append: the baseline shares them again.
            e.saved("a\nb\n" as NSString, breaks: breaks, ending: .lf)
            if breaks?.othersAddress != address { moves += 1; address = breaks?.othersAddress }
        }
        #expect(breaks?.others.count == appends + 1)
        #expect(breaks?.others.last == LineBreaks.entry(4 + 2 * (appends - 1) + 1, .crlf))
        #expect(moves < 40, "the breaks were copied \(moves) times for \(appends) appends")
        // The baseline is the grown breaks: an edit back to them is clean.
        e.breaksChanged(to: breaks, ending: .lf)
        #expect(!e.isDirty)
    }

    /// The line ending a save writes counts too, not just the odd breaks:
    /// an LF file rewritten as CRLF with the same text and reloaded, then
    /// ⌘Z, had the same text and no odd breaks either way, and the tab
    /// showed saved though ⌘S would write LF over the CRLF file (Sol round 2).
    @Test func anotherLineEndingThanSavedIsUnsaved() {
        var e = EditedState(savedText: "a\nb\n")
        e.saved("a\nb\n" as NSString, breaks: nil, ending: .lf)
        // Reloaded as CRLF: the new baseline.
        e.textChanged(to: "a\nb\n")
        e.saved("a\nb\n" as NSString, breaks: nil, ending: .crlf)
        #expect(!e.isDirty)
        // ⌘Z of the reload: same text, LF again.
        e.textChanged(to: "a\nb\n")
        e.breaksChanged(to: nil, ending: .lf)
        #expect(!e.textDiffers)
        #expect(e.isDirty, "a save would write LF over the CRLF file")
        // ⌘⇧Z: CRLF, as on disk: clean.
        e.breaksChanged(to: nil, ending: .crlf)
        #expect(!e.isDirty)
        // A mixed text's ending is its dominant one.
        e.breaksChanged(to: LineBreaks(dominant: .lf, others: []), ending: .crlf)
        #expect(e.isDirty)
        e.breaksChanged(to: LineBreaks(dominant: .crlf, others: []), ending: .lf)
        #expect(!e.isDirty)
        // The fingerprinted (long) baseline too.
        var long = EditedState(savedText: nil, snapshotLimit: 4, chunk: 4)
        long.saved("abcdef\n" as NSString, breaks: nil, ending: .crlf)
        long.breaksChanged(to: nil, ending: .lf)
        #expect(long.isDirty)
        // Saved as LF: clean.
        long.saved("abcdef\n" as NSString, breaks: nil, ending: .lf)
        long.breaksChanged(to: nil, ending: .lf)
        #expect(!long.isDirty)
    }

    /// astra-239: Undo of a line-ending change left a clean file marked edited.
    @Test func undoOfAFormatChangeIsAsEditedAsBefore() {
        var s = EditedState()
        s.saved("a\n")
        let before = s.formatMark
        s.noteFormatChange()
        let after = s.formatMark
        #expect(s.isDirty)
        s.formatRestored(to: before)
        #expect(!s.isDirty)
        s.formatRestored(to: after)
        #expect(s.isDirty)
        // Saved in the new format: undoing it is a change, redoing it isn't.
        s.saved("a\n")
        let saved = s.formatMark
        s.formatRestored(to: before)
        #expect(s.isDirty)
        s.formatRestored(to: saved)
        #expect(!s.isDirty)
    }
}
