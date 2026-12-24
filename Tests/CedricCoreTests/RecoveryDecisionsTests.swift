import Foundation
import Testing
@testable import CedricCore

/// Mac recovery batch (astra-544, 545, 236, 522, 459, 460/546, 364, 372).
@Suite struct RecoveryDecisionsTests {
    func stamp(_ t: TimeInterval, size: Int = 10) -> DiskStamp {
        DiskStamp(modified: Date(timeIntervalSince1970: t), size: size)
    }
    func edited(dirty: Bool) -> EditedState {
        var e = EditedState(savedText: "text")
        if dirty { e.forceDirty() }
        return e
    }

    // MARK: astra-522 / 544: a reopened tab is unsaved before the disk check runs

    @Test func reopenedTabWithRecoveredTextIsUnsavedWhenShown() {
        let unsaved = ClosedTabRestore.isUnsavedWhenShown(hasBuffer: true, pathGone: false)
        #expect(unsaved)
        // The file changed while the tab was closed: the bar asks, the recovered text stays.
        #expect(ClosedTabRestore.reactionOnShow(unsaved: unsaved, diskChanged: true) == .showChangedBar)
    }

    @Test func reopenedDraftForAGonePathIsUnsavedWhenShown() {
        #expect(ClosedTabRestore.isUnsavedWhenShown(hasBuffer: false, pathGone: true))
    }

    @Test func reopenedCleanTabFromDiskIsNotMarkedUnsaved() {
        #expect(!ClosedTabRestore.isUnsavedWhenShown(hasBuffer: false, pathGone: false))
        #expect(ClosedTabRestore.reactionOnShow(unsaved: false, diskChanged: true) == .reload)
        #expect(ClosedTabRestore.reactionOnShow(unsaved: false, diskChanged: false) == .none)
    }

    /// Save Now on that tab goes through the ⌘S conflict check: it asks, never writes or closes.
    @Test func saveNowOnReopenedTabWithChangedFileAsks() {
        var e = EditedState(savedText: "")
        e.forceDirty()
        #expect(CleanSave.action(edited: e, hasFile: true, fileExists: true, changedOnDisk: true) == .askConflict)
    }

    // MARK: astra-545 / 236: Keep What's in This Tab

    @Test func keepWritesTheVisibleTextOfACleanTab() {
        // A failed reload left the old text visible and the tab clean.
        let s = stamp(100)
        #expect(KeepOverDisk.action(edited: edited(dirty: false), shown: s, now: s) == .write(expecting: s))
    }

    @Test func keepAsksAgainWhenTheFileChangedWhileTheSheetWasOpen() {
        let shown = stamp(100), now = stamp(200, size: 33)
        #expect(KeepOverDisk.action(edited: edited(dirty: true), shown: shown, now: now) == .askAgain)
        #expect(KeepOverDisk.action(edited: edited(dirty: false), shown: shown, now: now) == .askAgain)
    }

    @Test func keepOnADirtyTabWithTheFileUnchangedWritesExpectingTheShownStamp() {
        let s = stamp(100)
        #expect(KeepOverDisk.action(edited: edited(dirty: true), shown: s, now: s) == .write(expecting: s))
    }

    // MARK: astra-460 / 546: one large dirty tab must not stop periodic backups

    typealias T = SessionSaveTiming.TabState

    @Test func largeTabAlreadyBackedUpDoesNotBlockTheLeadingSave() {
        let tabs = [T(isLarge: true, isDirty: true, writtenCurrent: true), T(isLarge: false, isDirty: true, writtenCurrent: false)]
        #expect(SessionSaveTiming.allowsLeadingSave(tabs: tabs))
    }

    @Test func largeTabBeingTypedInNoLongerBlocksTheLeadingSave() { // astra-30
        let tabs = [T(isLarge: true, isDirty: true, writtenCurrent: false), T(isLarge: false, isDirty: true, writtenCurrent: false)]
        // astra-30: the leading save still runs; the large tab is left to the trailing save.
        #expect(SessionSaveTiming.allowsLeadingSave(tabs: tabs))
    }

    @Test func noLargeDirtyTabAllowsTheLeadingSave() {
        #expect(SessionSaveTiming.allowsLeadingSave(tabs: []))
        #expect(SessionSaveTiming.allowsLeadingSave(tabs: [T(isLarge: true, isDirty: false, writtenCurrent: false)]))
    }

    // MARK: astra-459: a hidden tab's file deleted

    @Test func hiddenWatchEventForADeletedFileSchedulesASessionSave() {
        #expect(SessionSaveTiming.schedulesSaveOnHiddenWatchEvent(fileExists: false, alreadyMissing: false))
    }

    @Test func hiddenWatchEventForAnExistingOrAlreadyKnownMissingFileDoesNot() {
        #expect(!SessionSaveTiming.schedulesSaveOnHiddenWatchEvent(fileExists: true, alreadyMissing: false))
        #expect(!SessionSaveTiming.schedulesSaveOnHiddenWatchEvent(fileExists: false, alreadyMissing: true))
    }

    /// With a save scheduled, the hidden clean tab whose file is gone gets a buffer (the existing policy).
    @Test func missingFileTabNeedsABuffer() {
        #expect(SessionBufferPolicy.needsBuffer(isDirty: false, hasFile: true, isEmpty: false, fileMissing: true))
    }

    // MARK: astra-364: cedric - with undecodable input

    @Test func undecodableStdinKeepsTheTempCopy() {
        let odd = Data([0xFF, 0xFE, 0x41, 0x00, 0x42])
        #expect(TextCodec.decode(odd, as: nil) == nil)
        #expect(!CLIHandoff.removesStdinTempFile(tabTookText: TextCodec.decode(odd, as: nil) != nil))
    }

    @Test func decodedStdinIsRemovedOnceATabHoldsIt() {
        #expect(CLIHandoff.removesStdinTempFile(tabTookText: true))
    }

    /// astra-870: the temp file went before the session held the text.
    @Test func stdinTempFileStaysUntilTheTextIsKept() {
        #expect(!CLIHandoff.stdinTextIsKept(bufferWritten: false, tabOpen: true, unsaved: true))
        #expect(CLIHandoff.stdinTextIsKept(bufferWritten: true, tabOpen: true, unsaved: true))
        #expect(CLIHandoff.stdinTextIsKept(bufferWritten: false, tabOpen: false, unsaved: true))
        #expect(CLIHandoff.stdinTextIsKept(bufferWritten: false, tabOpen: true, unsaved: false))
    }

    // MARK: astra-372: Reopen with Encoding in a hex tab

    @Test func heldTextFollowsTheReopenedEncoding() throws {
        let bytes = Data("name=café".utf8) + Data([0]) + Data("mode=1".utf8)
        let cached = try #require(TextCodec.decode(bytes, as: .utf8)).text
        let reopened = try #require(TextCodec.decode(bytes, as: .latin1)).text
        let held = BinaryHeldPolicy.heldText(afterReopening: reopened, current: cached)
        #expect(held == reopened)
        // Saved in the chosen encoding, the untouched bytes come back as they were.
        #expect(TextCodec.encode(held, encoding: .latin1, lineEnding: .lf) == bytes)
    }

    @Test func heldTextOfAnUnchangedEncodingIsUnchanged() throws {
        let bytes = Data("plain text".utf8)
        let t = try #require(TextCodec.decode(bytes, as: .utf8)).text
        #expect(BinaryHeldPolicy.heldText(afterReopening: t, current: t) == t)
    }

    // MARK: astra-411: Fix Typos after the whole text was replaced

    @Test func spellStepperHasNothingToChangeAfterTheTextIsReplaced() {
        var s = SpellStepper(anchor: 0, chunks: [NSRange(location: 20, length: 10)])
        s.add([SpellStepItem(range: NSRange(location: 0, length: 4), word: "tpyo"),
               SpellStepItem(range: NSRange(location: 5, length: 4), word: "wrod")])
        s.advance()
        #expect(s.current != nil)
        s.textReplaced()
        #expect(s.current == nil)
        #expect(s.pending.isEmpty)
        #expect(s.change(to: "typo") == nil)
        #expect(s.isFinished)
    }

    @Test func spellStepperKeepsItsWordsWhenTheTextIsNotReplaced() {
        var s = SpellStepper(anchor: 0, chunks: [])
        s.add([SpellStepItem(range: NSRange(location: 0, length: 4), word: "tpyo")])
        s.advance()
        #expect(s.change(to: "typo") != nil)
    }

    // MARK: astra-288: Keep Owlink Open after a failed quit save rearms autosave and shows notice

    @Test func cancelledQuitAfterFailedSaveShowsNoticeAndRearmsRetry() {
        let keep = SessionSaveTiming.afterFailedQuitSave(.keepOpen)
        #expect(keep.showBackupNotice && keep.rearmRetry)
        let saveAs = SessionSaveTiming.afterFailedQuitSave(.saveAs)
        #expect(saveAs.showBackupNotice && saveAs.rearmRetry)
        let retry = SessionSaveTiming.afterFailedQuitSave(.retry)
        #expect(!retry.showBackupNotice && !retry.rearmRetry)
        let quit = SessionSaveTiming.afterFailedQuitSave(.quitAnyway)
        #expect(!quit.showBackupNotice && !quit.rearmRetry)
    }

    @Test func appDelegateUsesFailedQuitSavePlanOnCancelledQuit() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let text = try String(contentsOf: root.appendingPathComponent("Sources/CedricApp/AppDelegate.swift"), encoding: .utf8)
        #expect(text.contains("SessionSaveTiming.afterFailedQuitSave("),
                "prepareToQuit must consult SessionSaveTiming.afterFailedQuitSave after a failed quit save")
        #expect(text.contains("if plan.showBackupNotice { noteSessionSave(failure: failure, immediate: true) }"))
        #expect(text.contains("if plan.rearmRetry { retrySessionSaveLater() }"))
    }
}
