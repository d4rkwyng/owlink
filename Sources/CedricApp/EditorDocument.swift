import AppKit
import CedricCore

/// One open buffer: where it lives (or its untitled name), how to write it
/// back, and whether it has unsaved changes. The text itself lives in the
/// tab's text storage.
///
/// Not NSDocument: Notepad++'s model (quit without prompts, unsaved and
/// untitled tabs restored next launch) fights NSDocument's save-on-quit
/// review and its own untitled autosave locations, so Cedric keeps a small
/// model of its own and its own session store.
@MainActor
final class EditorDocument {
    let id: UUID
    var fileURL: URL? { didSet { if fileURL != oldValue { onFileURLChange?() } } }
    /// The tab re-arms its file watch when the document's file changes (save as, move).
    var onFileURLChange: (() -> Void)?
    var untitledName: String
    /// `untitledName` is a file's name (SessionTab.namedLikeFile).
    var namedLikeFile = false
    var encoding: TextEncoding = .utf8
    var lineEnding: LineEnding = .lf
    /// The text still mixes line endings (`lineEnding` is the most common).
    var mixedLineEndings: Bool { lineBreaks?.isMixed == true }
    /// A mixed file's own line breaks (LineBreaks), kept in step with
    /// every edit by the tab (EditorWindowController.trackLineBreaks): a
    /// save writes each break back as it was, until a line ending is
    /// picked (`convertLineEndings`), which drops them. Kept after a save
    /// that left none odd, so an undo can still bring one back.
    var lineBreaks: LineBreaks?
    /// The encoding is Owlink's guess (not valid UTF-8: an 8-bit one),
    /// until the user keeps it or picks one (the encoding bar).
    var encodingGuessed = false
    /// The user picked this encoding for the tab (Reopen with Encoding,
    /// Keep on the guess, a conversion). Every other tab detects the
    /// encoding again when it reads its file again (`reread`): a file
    /// rewritten by another program may be in another one.
    var encodingChosen = false
    /// The language and who decided it (auto-detected, picked, the file's).
    var languageChoice = LanguageChoice()
    var language: Language { languageChoice.language }
    /// Picked from the menu: never re-detected (typing, paste, save).
    var languageIsManual: Bool { languageChoice.isManual }
    /// What the file looked like when last read or written (DiskStamp:
    /// date, size and identity), set only as a whole by `noteDisk` so a
    /// date never pairs with another file's size or identity.
    private(set) var diskStamp = DiskStamp(modified: nil)
    /// The file's date at the last read or save.
    var fileModified: Date? { diskStamp.modified }
    func noteDisk(_ s: DiskStamp?) { diskStamp = s ?? DiskStamp(modified: nil) }
    /// The stamp this tab's last save left (DiskConflict: "since Owlink
    /// last saved it", and "saved from another Owlink tab" for the others).
    private(set) var lastSavedStamp: DiskStamp?
    /// The file as a failed save from this tab left it, if that save
    /// changed it (an in-place write that stopped part way, put back or
    /// not): the conflict sheet then says Owlink did it, not another app.
    var failedSaveStamp: DiskStamp?

    /// Edits since open (a generation: grammar results, owl proposals
    /// and session buffer writes compare it). Unsaved is `edited`'s call.
    private(set) var changeCount = 0
    /// How many times the whole buffer was replaced (`noteBufferReplacement`): an Ask that began before one
    /// drops its proposals when its answer arrives. Typing does not count.
    private(set) var bufferReplacements = 0
    /// Unsaved edits: the text against the text at the last save or open,
    /// plus format changes and session/missing buffers (EditedState).
    private var edited = EditedState()
    /// The tab's text (its storage, not a copy), set by its window
    /// controller: what a save, open or clean reload remembers.
    var currentText: (() -> NSString?)?
    /// Every change to the tab's text, edits or not: typing, undo, tools,
    /// Follow File's appends (which `changeCount` doesn't count: they
    /// aren't edits and mustn't make a session buffer write) and whole
    /// buffer replacements (`setText`). Work done off the main thread on
    /// a copy of the text checks it is still current by this number, not
    /// by comparing the whole text again on the main thread.
    private(set) var textRevision = 0
    /// How many of those were lines Follow File added at the end: a search running meanwhile still fits the text before
    /// them (`FindDelivery.fit`).
    private(set) var followedAppends = 0
    /// The revision a search is about: Follow File's appends leave it as it is.
    var findRevision: Int { textRevision &- followedAppends }
    /// The storage edits since `revision` were Follow File's append.
    func noteFollowedAppend(since revision: Int) { followedAppends &+= textRevision &- revision }
    /// The change count the session store last saved a buffer for: set
    /// only once that write has succeeded (hot close trusts it to skip
    /// its own write).
    var sessionChangeCount = -1
    /// The change count of a buffer write queued and not yet done, so the
    /// next timed save doesn't queue the same text again; -1 if none.
    var sessionWritingCount = -1
    /// That write's number (AppDelegate.sessionWriteSequence): a later
    /// snapshot that relies on it commits only once the store has seen it
    /// succeed (SessionStore.BufferNeed.written).
    var sessionWritingSequence = 0

    var isDirty: Bool { edited.isDirty }
    /// What ⌘S does on this tab's own file (CleanSave): a tab with nothing to save never writes.
    func keepOverDiskAction(_ check: DiskCheck) -> KeepOverDisk.Action {
        KeepOverDisk.action(edited: edited, check: check)
    }
    func cleanSaveAction(fileExists: Bool, changedOnDisk: Bool) -> CleanSave.Action {
        CleanSave.action(edited: edited, hasFile: fileURL != nil, fileExists: fileExists, changedOnDisk: changedOnDisk)
    }
    /// Nothing to save and nothing unresolved: ⌘S leaves a big comparison to the background.
    var comparesLater: Bool {
        CleanSave.comparesLater(edited: edited, changedOnDisk: changedOnDisk, missingOnDisk: missingOnDisk,
                                saveFailed: failedSaveStamp != nil, reloadFailed: reloadFailed)
    }
    /// When the document last went from saved to unsaved (the owl's "Save a copy?").
    private(set) var unsavedSince: Date?
    /// The file changed on disk while the tab had unsaved edits (clean tabs just reload).
    var changedOnDisk = false
    /// The last reload didn't happen (the file couldn't be read, or the text
    /// wasn't replaced): the text on screen may be the old one though the
    /// tab is clean. Until the next read or save that worked (`markSaved`).
    var reloadFailed = false
    /// The file was deleted or moved away while open (the "deleted" bar
    /// was shown; the tab was made unsaved so its text survives).
    var missingOnDisk = false
    /// The tab holds a binary file (`binaryBlocksSave`): its text must never be written (`write`).
    var saveBlockedAsBinary = false
    /// The user chose Allow Editing on a binary file: saving its text over it is their call.
    var binaryEditingAllowed = false
    /// Text › Indentation, picked for this tab (nil: the file's own, else Settings').
    var indentation: Indentation?
    /// What the text's first lines use (Indentation.detect), read the first
    /// time it is needed after the text was set, never at launch.
    var detectedIndentation: Indentation??

    init(id: UUID = UUID(), fileURL: URL? = nil, untitledName: String) {
        self.id = id
        self.fileURL = fileURL
        self.untitledName = untitledName
    }

    var displayName: String { fileURL?.lastPathComponent ?? untitledName }

    /// The text changed (typing, paste, a tool, undo, redo): unsaved
    /// unless it is the saved text again.
    func noteChange() {
        changeCount += 1
        updateEdited {
            $0.textChanged(to: currentText?())
            $0.breaksChanged(to: lineBreaks, ending: lineEnding)
            $0.encodingChanged(to: encoding)
        }
    }

    /// The odd line breaks (or, from a reload's ⌘Z or redo, the whole
    /// format) were set apart from an edit (undo or redo gave some back,
    /// or restored a snapshot): unsaved unless they and the encoding are
    /// the saved ones again (EditedState.breaksChanged, encodingChanged).
    func noteBreaksChange() {
        updateEdited {
            $0.breaksChanged(to: lineBreaks, ending: lineEnding)
            $0.encodingChanged(to: encoding)
        }
    }

    /// How the text is written now: encoding (and BOM), the guess, and
    /// line endings. Reload's undo record keeps one for each side
    /// (EditorWindowController.registerFormatSnapshotUndo).
    var format: DocumentFormat {
        DocumentFormat(encoding: encoding, encodingGuessed: encodingGuessed, lineEnding: lineEnding, lineBreaks: lineBreaks)
    }

    /// Sets the whole format back (a reload's ⌘Z or redo). The caller then
    /// calls `noteBreaksChange`, which compares it with the saved one.
    func restore(_ f: DocumentFormat) {
        encoding = f.encoding
        encodingGuessed = f.encodingGuessed
        lineEnding = f.lineEnding
        lineBreaks = f.lineBreaks
    }

    /// Follow File appended `odd` (its breaks of another kind) at
    /// `offset`: the breaks grow in place, and the saved baseline with
    /// them (EditedState.extendSaved; no copy of every break per append).
    func appendFollowedBreaks(_ odd: LineBreaks, at offset: Int) {
        if lineBreaks == nil { lineBreaks = LineBreaks(dominant: lineEnding) }
        edited.extendSaved(breaks: &lineBreaks) { $0?.append(odd, at: offset) }
    }

    /// Encoding or line endings changed: unsaved until written, whatever the text.
    func noteFormatChange() {
        changeCount += 1
        updateEdited { $0.noteFormatChange() }
    }

    var formatMark: EditedState.FormatMark { edited.formatMark }

    /// A picked encoding or line ending was undone or redone (EditedState.formatRestored).
    func noteFormatRestored(to mark: EditedState.FormatMark) {
        changeCount += 1
        updateEdited {
            $0.formatRestored(to: mark)
            $0.breaksChanged(to: lineBreaks, ending: lineEnding)
            $0.encodingChanged(to: encoding)
        }
    }

    /// The whole buffer was replaced (`setText`: disk reload, encoding
    /// reopen, Follow File reset). The edit generation moves so a `.lines`
    /// proposal cannot match the new text by its stored offset. A clean
    /// document stays clean: this is not a user edit.
    func noteBufferReplacement() {
        bufferReplacements += 1
        OwlChatStore.shared.markReplaced(id)
        changeCount = OwlBufferReplacement.generation(after: changeCount)
        textRevision &+= 1
        rebaseIfClean()
    }

    /// The text was set without an edit (open, reload): when clean, it is
    /// what undo has to come back to. `fingerprint`: the text's, made off
    /// the main thread while a large file opened (used when its length is
    /// the text's).
    func rebaseIfClean(fingerprint: TextFingerprint? = nil) {
        guard !isDirty else { return }
        let text = currentText?()
        if let fingerprint, let text, fingerprint.length == text.length, fingerprint.length > edited.snapshotLimit {
            edited.saved(fingerprint: fingerprint, breaks: lineBreaks, ending: lineEnding, encoding: encoding)
        } else {
            edited.saved(text, breaks: lineBreaks, ending: lineEnding, encoding: encoding)
        }
    }

    /// The tab's text storage changed (every change, edits and not):
    /// where the text can now differ from the saved text (EditedState
    /// keeps a long saved text as chunk hashes, not a copy).
    func noteStorageEdit(_ range: NSRange, delta: Int) {
        textRevision &+= 1
        edited.noteEdit(range, delta: delta)
    }

    /// The saved text is kept as chunk hashes, not a copy (checks).
    var keepsSavedFingerprint: Bool { edited.keepsFingerprint }

    func markSaved() { edited.saved(currentText?(), breaks: lineBreaks, ending: lineEnding, encoding: encoding); unsavedSince = nil; changedOnDisk = false; reloadFailed = false; missingOnDisk = false }
    /// Restored from a session buffer: unsaved by definition.
    func markDirtyFromSession() {
        changeCount += 1
        updateEdited { $0.forceDirty() }
    }

    /// Keep Mine over a file that changed on disk: unsaved until the next save,
    /// even if edits are undone back to the baseline text (the file differs).
    func markKeptMineOverDisk() {
        changeCount += 1
        updateEdited { $0.keepMine() }
    }

    /// The file is gone from its path: unsaved so the text survives,
    /// whatever the tab was. True if that made it unsaved.
    func markDirtyForMissing() -> Bool {
        var became = false
        updateEdited { became = $0.fileWentMissing() }
        if became { changeCount += 1 }
        return became
    }

    /// The user chose to keep the text of a file that is gone (Keep Open, a save that failed).
    func keepTextOfMissing() { updateEdited { $0.keepTextOfMissing() } }

    /// There is a file at its path again, `unchanged` or another one: what
    /// that leaves unsaved is EditedState.fileIsBack's decision.
    func fileCameBack(unchanged: Bool) {
        missingOnDisk = false
        changeCount += 1
        updateEdited { $0.fileIsBack(unchanged: unchanged) }
    }

    /// Applies `change` and keeps `unsavedSince` in step with the flag.
    private func updateEdited(_ change: (inout EditedState) -> Void) {
        let was = isDirty
        change(&edited)
        if !was, isDirty { unsavedSince = unsavedSince ?? Date() }
        if was, !isDirty { unsavedSince = nil }
    }

    typealias LoadError = DocumentRead.LoadError

    /// Reads and decodes a file into a tab: the text and the stamp of the
    /// file it came from, both from one open descriptor (DocumentRead).
    nonisolated static func read(_ url: URL, encoding: TextEncoding? = nil, shareBytes: Bool = false,
                                 forOpen: Bool = false, progress: LoadProgress? = nil) throws -> (DecodedText, DiskStamp?) {
        try DocumentRead.read(url, encoding: encoding, shareBytes: shareBytes, forOpen: forOpen, progress: progress)
    }

    /// Reads the tab's file again for a reload, a revert or a restore
    /// (DocumentRead.reread): the tab's encoding only when the user picked
    /// it. `wasBinary`: the tab shows a file that looked binary.
    nonisolated static func reread(_ url: URL, encoding: TextEncoding, chosen: Bool, wasBinary: Bool = false,
                                   shareBytes: Bool = false) throws -> DocumentRead.Reread {
        try DocumentRead.reread(url, encoding: encoding, chosen: chosen, wasBinary: wasBinary, shareBytes: shareBytes)
    }

    func apply(_ d: DecodedText) {
        isBinaryPlist = d.binaryPlist != nil
        plistOriginal = d.binaryPlist.map { ($0, d.text) }
        lineEnding = d.lineEnding
        lineBreaks = d.mixedLineEndings ? d.lineBreaks : nil
        // Read again in the encoding it guessed (a reload): still a guess.
        encodingGuessed = d.encodingGuessed || (encodingGuessed && d.encoding == encoding)
        encoding = d.encoding
    }

    /// A tab restored from the session (or ⇧⌘T): still a guess if it was
    /// one, and, restored from an unsaved buffer that kept a mixed file's
    /// own breaks (`bufferText`), the LF text and those breaks read from
    /// the buffer itself: never from the file, which may have moved or
    /// changed since.
    /// Returns the buffer's text (LF), or nil when there was no buffer.
    func restoreFormat(_ st: SessionTab, buffer: String?) -> String? {
        namedLikeFile = st.namedLikeFile == true && fileURL == nil
        // See PlistFile.restoredFormat: the fresh read decides (`apply` set it).
        isBinaryPlist = PlistFile.restoredFormat(fromRead: isBinaryPlist, savedAsBinary: st.binaryPlist == true,
                                                 hasBuffer: buffer != nil, url: fileURL)
        if st.encodingGuessed == true, st.encoding == encoding { encodingGuessed = true }
        if st.encodingChosen == true, DocumentRead.keepsPick(stored: st.encoding, now: encoding) { encodingChosen = true }
        guard st.mixedLineEndings == true, let written = buffer else { return buffer }
        let (text, breaks) = LineBreaks.read(written, dominant: st.lineEnding)
        lineBreaks = breaks
        lineEnding = st.lineEnding
        return text
    }

    /// The session's record of this document's format guesses (SessionTab).
    func noteFormat(in st: inout SessionTab) {
        st.encodingGuessed = encodingGuessed ? true : nil
        st.encodingChosen = encodingChosen ? true : nil
        st.mixedLineEndings = lineBreaks != nil ? true : nil
        st.binaryPlist = isBinaryPlist ? true : nil
        st.namedLikeFile = namedLikeFile && fileURL == nil ? true : nil
    }

    /// `text` as the session keeps it while unsaved: with a mixed file's
    /// own breaks written in (read back by `restoreFormat`).
    nonisolated static func bufferText(_ text: String, breaks: LineBreaks?) -> String {
        breaks?.output(text) ?? text
    }

    /// `text` as this document saves it: its encoding, and its line
    /// ending, or each line's own when they are mixed (`lineBreaks`).
    /// Nil if a character can't be represented in the encoding.
    func encoded(_ text: String) -> Data? { format.encoded(text) }

    /// A binary property list shown as XML text (PlistFile): saved as
    /// binary, whatever the encoding and line ending say.
    var isBinaryPlist = false
    /// The file's bytes and the XML shown for them, while the text is as
    /// opened (or last saved): saving it unchanged writes those bytes.
    var plistOriginal: (data: Data, text: String)?

    /// The bytes a save writes for `text`: its encoding and line ending, or
    /// a binary plist (an invalid one throws, so nothing is written).
    func dataToSave(_ text: String, asBinaryPlist: Bool) throws -> Data {
        if asBinaryPlist { return try PlistFile.binaryData(fromXMLText: text, original: plistOriginal) }
        guard let data = encoded(text) else {
            throw NSError(domain: "Cedric", code: 1, userInfo: [NSLocalizedDescriptionKey:
                String(localized: "Some characters can’t be saved as \(encoding.displayName). Choose UTF-8 from the encoding menu in the status bar and save again.")])
        }
        return data
    }

    /// Checks only (DevEnvironment.checksEnabled): a fault for the next
    /// save to hit, once (an in-place save that fails part way).
    static var checkWriteFaults: DocumentWrite.Faults?

    /// Writes `text` to `url` in this document's encoding and line ending.
    /// `expecting`: the stamp ⌘S checked the file against, and `seen` the
    /// file exactly as that check saw it (DocumentWrite).
    func write(_ text: String, to url: URL, expecting: DiskStamp? = nil, seen: DiskStamp.Exact? = nil, confirmedReplace: Bool = false) throws {
        let asPlist = PlistFile.savesAsBinary(tabIsBinaryPlist: isBinaryPlist, text: text, to: url, tabFile: fileURL)
        // Backstop for every save path: the text of a tab holding a binary file is not its content,
        // whether the tab knows it (`saveBlockedAsBinary`) or the file on disk shows it.
        do {
            try BinaryHeldPolicy.checkBeforeWrite(to: url, tabFile: fileURL, binaryBlocksSave: saveBlockedAsBinary,
                                                  confirmedReplace: confirmedReplace, editingAllowed: binaryEditingAllowed,
                                                  tabIsBinaryPlist: asPlist)
        } catch {
            FileHandle.standardError.write(Data("save: refused to write the text of a binary file over \(url.lastPathComponent)\n".utf8))
            throw error
        }
        try PlistFile.guardSave(to: url, tabIsBinaryPlist: asPlist)
        let data = try dataToSave(text, asBinaryPlist: asPlist)
        // Through a symbolic link: replace its target (keeping the link and
        // the target's permissions), not the link itself; never a read-only
        // file (FileWriteAccess: permissions, locked, read-only volume).
        let stamp: DiskStamp
        if DevEnvironment.checksEnabled, let faults = Self.checkWriteFaults {
            Self.checkWriteFaults = nil
            stamp = try DocumentWrite.write(data, to: url, faults: faults, expecting: expecting, seen: seen)
        } else {
            stamp = try DocumentWrite.write(data, to: url, expecting: expecting, seen: seen)
        }
        fileURL = url
        isBinaryPlist = asPlist
        plistOriginal = asPlist ? (data, text) : nil
        noteDisk(stamp)
        lastSavedStamp = stamp
        failedSaveStamp = nil
        // `lineBreaks` stays as it is: it is what was written, and an undo
        // after the save can still bring back a break it took.
        markSaved()
    }
}
