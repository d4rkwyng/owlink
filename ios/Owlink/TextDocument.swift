import UIKit
import os
import UniformTypeIdentifiers
import CedricCore

/// One text file, opened through the Files app (local, iCloud Drive or
/// any file provider). Reading and writing go through the core's
/// `TextCodec`, as on the Mac: the encoding and line ending are detected on
/// open, the text is held with LF line endings, and saving writes the
/// file's own encoding and line ending back.
///
/// Byte for byte: a save whose text and format are what is on disk writes
/// nothing (`DiskState`); a file that mixes line endings keeps each
/// unchanged line's own; UTF-16 without a byte-order mark gets none.
final class TextDocument: UIDocument {
    /// Accessed only by the safety queue; each read starts a new sequence.
    private final class ReadHistory: @unchecked Sendable {
        var hasCopy = false
    }

    enum OpenError: LocalizedError {
        case binary, undecodable, utf32, directory, tooLarge, changedOnDisk, unencodable(TextEncoding)
        var errorDescription: String? {
            switch self {
            case .binary: return String(localized: "This file looks like a binary file, not text.")
            case .undecodable: return String(localized: "Owlink couldn’t read this file as text.")
            case .utf32: return String(localized: "This file isn’t text Owlink can edit (UTF-32). It was left unchanged.")
            case .directory: return String(localized: "This item is a folder or package, not a text file. It was left unchanged.")
            case .tooLarge: return String(localized: "This file is too large to open with the memory that’s free right now. It was left unchanged.")
            case .changedOnDisk: return String(localized: "The file was changed somewhere else. Nothing was saved over it.")
            case .unencodable(let e): return String(localized: "Some characters can’t be saved as \(e.displayName). Choose UTF-8 in the document menu.")
            }
        }
    }

    /// LF-normalised text.
    var text = ""
    var encoding: TextEncoding = .utf8
    /// Not valid UTF-8: read as the 8-bit encoding TextCodec guessed. The
    /// editor says so (Reopen with Encoding… / Keep), as the Mac's bar.
    var encodingGuessed = false
    /// The encoding the person picked for this file (Reopen with Encoding, Keep). A reload reads the file in it again
    /// while the document still has it (opus-21: iCloud's update was read in the guessed one).
    var pickedEncoding: TextEncoding?
    var lineEnding: LineEnding = .lf
    var mixedLineEndings = false
    /// The line endings as read, while the file mixes them (0.6.0 LineBreaks).
    private var lineBreaks: LineBreaks?
    /// The breaks the text view's own edits took out, for its Undo and Redo.
    private var systemLineBreaks = SystemLineBreaks()
    /// What is on disk: as read, then as last written.
    private(set) var onDisk: DiskState? {
        didSet { onDiskUTF16Length = onDisk?.text.utf16.count }
    }
    private(set) var onDiskUTF16Length: Int?
    private(set) var savesInFlight = 0
    private(set) var diskStateStale = false
    /// Two saves were in flight at once (see `save`).
    private var overlappedSaves = false
    /// A disk comparison is safe only while the snapshot is current.
    var cleanCheckAllowed: Bool {
        savesInFlight == 0 && !diskStateStale && !externalChangePending && !documentState.contains(.inConflict)
    }
    /// What the save in progress writes (becomes `onDisk` if it succeeds).
    private var writing: (state: DiskState, breaks: LineBreaks?, bytes: Data?)?
    /// The bytes as read or last written, unless over the copy store's cap.
    private var bytesOnDisk: Data?
    /// Keep Mine was chosen and the next write must first confirm a copy of what is on disk.
    private var keepMineNeedsCopy = false
    /// The file as this document last read or wrote it, compared just before each save replaces it: UIDocument hears of
    /// another program's change only when that program tells iOS (file coordination).
    private final class DiskWatch: @unchecked Sendable {
        private let lock = NSLock()
        private var stamp: DiskStamp?
        private var changed = false
        var known: DiskStamp? {
            get { lock.withLock { stamp } }
            set { lock.withLock { stamp = newValue } }
        }
        func refuse() { lock.withLock { changed = true } }
        /// Whether a save was refused because the file had changed, once.
        func takeRefusal() -> Bool { lock.withLock { defer { changed = false }; return changed } }
    }
    private nonisolated let diskWatch = DiskWatch()
    /// The file as it was just before the read now running (UIDocument's read queue).
    private var stampBeforeRead: DiskStamp?
    private var readHistory = ReadHistory()
    private var autosaveInProgress = false
    var language = LanguageChoice()
    /// Allows opening a file that looks binary (asked once).
    var openBinaryAnyway = false
    /// The last open was refused as binary because the bytes start with `bplist00`
    /// (a binary property list, or a text file that merely starts that way).
    private(set) var refusedAsBinaryPlist = false
    /// Called on the main queue after the file was (re)read from disk.
    var onReload: (() -> Void)?
    /// Called on the main queue when the file changed on disk while there
    /// were unsaved edits: nothing was reloaded; the editor asks Keep Mine
    /// / Use Theirs.
    var onExternalChange: (() -> Void)?
    /// The app asked for the next revert itself (Use Theirs, Keep Other).
    private var revertChosen = false
    /// Keep Mine / Use Theirs is being asked.
    private(set) var externalChangePending = false
    /// Set by the editor: returns its current text before a save, or nil once the editor is gone
    /// (the document then writes its own `text`, never an empty file).
    var currentText: (() -> String?)?
    private(set) var firstUnsavedEdit: Date?
    /// Called on the main queue when `hasUnsavedChanges` may have changed
    /// (an edit, a save, a revert): the editor's "Edited" mark.
    var onEditedChange: (() -> Void)?
    /// Called on the main queue after a save that succeeded.
    var onSaved: (() -> Void)?
    /// Called on the main queue when a save failed (the error as UIDocument
    /// handed it over; the text stays, unsaved).
    var onSaveError: ((Error) -> Void)?
    /// The version a save replaced could not be kept for Restore Previous
    /// Version. Told once, until one is kept again.
    var onVersionNotKept: (() -> Void)?
    private var versionNotKept = false

    private func noteVersionKept(_ kept: Bool) {
        defer { versionNotKept = !kept }
        if !kept, !versionNotKept { onVersionNotKept?() }
    }
    /// Called on the main queue when UIDocument disables or enables editing.
    var onEditingAllowed: ((Bool) -> Void)?
    /// The last save failed for a reason only an edit can change (a
    /// character the encoding can't hold): autosave waits for an edit.
    private(set) var saveBlockedUntilEdited = false
    /// "Save automatically" (Settings): read at each autosave.
    var saveAutomatically: () -> Bool = { AppSettings.saveAutomatically }
    /// The Close alert (Save / Don't Save / Cancel) is up, or Don't Save was
    /// chosen: autosave writes nothing, whatever "Save automatically" is now
    /// (it can be switched on from a second window while the alert is open).
    var autosaveSuspended = false
    /// Close was taken from the "isn't saved" alert: nothing is written for any trigger, including UIKit's
    /// close-time save, which arrives as an explicit save. The recovery copy keeps the text.
    var closeWithoutSaving = false
    /// Called on the main queue when an explicit Save was held because the Keep Mine / Use Theirs
    /// choice is pending: the editor brings the chooser forward. Nothing was written or saved.
    var onSaveHeldForConflict: (() -> Void)?
    /// Called on the main queue when the open document is renamed or moved on disk (opus-13).
    var onFileMoved: ((_ oldURL: URL, _ newURL: URL) -> Void)?
    #if DEBUG
    /// Tests only (debug builds): replaces the encoding of the text a save writes.
    var testEncodeHook: ((String) throws -> Data)?
    /// Tests only (debug builds): runs on the writing queue just before the bytes are written.
    var testBeforeWrite: (() -> Void)?
    /// Tests only (debug builds): runs on the main queue after a save has finished, before the saves that waited for it run.
    var testBeforeWaitingSaves: (() -> Void)?
    #endif
    /// The document for a note opened from a link (`expecting`: the file it
    /// was checked to be, nil for any).
    static func linkedNote(at url: URL, expecting: Beneath.FileID?) -> TextDocument {
        let doc = TextDocument(fileURL: url)
        doc.expectedFile = expecting
        return doc
    }

    /// Set before the first open: the file (device and inode) a link was
    /// checked to lead to. That read opens one descriptor, not following a
    /// final symbolic link, and reads only if it is still that file; later
    /// reads (a change made elsewhere) go the usual way.
    private var expectedFile: Beneath.FileID?

    enum LinkedNoteError: LocalizedError {
        case changed
        var errorDescription: String? { String(localized: "The note changed after it was checked, so it wasn’t opened.") }
    }

    /// Why the last read failed (nil: it didn't): set on UIDocument's read
    /// queue, looked at once the open has finished. The browser decides
    /// from it, not by reading the file again (`DocumentOpening`).
    private(set) var readFailure: Error?

    override func read(from url: URL) throws {
        do {
            try readOnce(from: url)
            readFailure = nil
        } catch {
            readFailure = error
            throw error
        }
    }

    /// Set before `open` for a big file: its read reports how far it has got
    /// and stops when cancelled (nothing is kept or written).
    var loadProgress: LoadProgress?

    private func readOnce(from url: URL) throws {
        guard let expected = expectedFile else {
            // Before the whole file is read and decoded: a huge database or disk image took its size several times
            // over in memory only to be refused (astra-725). `load` still checks what was read.
            try refuseBinary(head: BinaryHeldPolicy.head(of: url))
            var st = stat()
            stampBeforeRead = nil
            if stat(url.path, &st) == 0 {
                try refuseTooLarge(bytes: Int64(st.st_size))
                stampBeforeRead = DiskStamp(st)
            }
            if let progress = loadProgress {
                let (data, _) = try TextCodec.snapshotStamped(of: url, progress: progress)
                try progress.check()
                return try load(fromContents: data, ofType: fileType)
            }
            return try super.read(from: url)
        }
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw LinkedNoteError.changed }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, Beneath.FileID(fd: fd) == expected else {
            throw LinkedNoteError.changed
        }
        var head = Data(count: TextCodec.binarySample)
        let got = head.withUnsafeMutableBytes { pread(fd, $0.baseAddress, $0.count, 0) }
        try refuseBinary(head: head.prefix(max(got, 0)))
        try refuseTooLarge(bytes: Int64(st.st_size))
        // Cancel stops this read too, not only an ordinary open's (astra-541).
        let data = try TextCodec.contents(of: handle.fileDescriptor, at: url, progress: loadProgress)
        try loadProgress?.check()
        expectedFile = nil
        stampBeforeRead = DiskStamp(st)
        try load(fromContents: data, ofType: fileType)
    }

    /// This document's copy of the file as opened (Revert to Opened Version).
    let openedCopyID = UUID().uuidString
    /// What happened to that copy (nil: not opened yet).
    private(set) var openedCopy: RevertStore.Kept?

    var currentState: DiskState {
        DiskState(text: currentText?() ?? text,
                  format: .init(encoding: encoding, lineEnding: lineEnding, mixedLineEndings: mixedLineEndings),
                  hasBOM: DiskState.includeBOM(encoding: encoding, onDisk: onDisk),
                  lineBreaks: lineBreaksToCompare)
    }

    /// The breaks a check for changes compares with the file's. Undo of
    /// typing that took out a break doesn't say how it was written, so
    /// while the text is the file's again its breaks are too; a version
    /// put in place of the text (`adoptLineBreaks`) has its own (astra-473).
    var lineBreaksToCompare: LineBreaks? {
        !mixedLineEndings ? nil : lineBreaksChosen ? lineBreaks : onDisk?.lineBreaks
    }
    /// The breaks came with a version put in place of the text.
    private var lineBreaksChosen = false

    /// The text and format are the file's again: so are its breaks.
    func textMatchesDisk() {
        if mixedLineEndings, !lineBreaksChosen { lineBreaks = onDisk?.lineBreaks }
    }

    /// The bytes a save writes for `text`: in the document's encoding,
    /// with its BOM, and with mixed line endings each unchanged line's own.
    /// Pure: no save bookkeeping (Share… sends exactly this).
    func serialized(_ text: String) throws -> Data {
        // Mixed line endings: LineBreaks writes each remaining break as it was.
        #if DEBUG
        if let hook = testEncodeHook { return try hook(text) }
        #endif
        guard let data = TextCodec.encodeDocument(text, encoding: encoding, lineEnding: lineEnding,
                                                  lineBreaks: mixedLineEndings ? lineBreaks : nil) else {
            throw OpenError.unencodable(encoding)
        }
        return data
    }

    /// What Share… sends. A document opened as text though it looks binary
    /// (`openBinaryAnyway`, read-only) holds only a lossy decoding of its
    /// file, so it shares the file's own bytes, never that text: a copy
    /// named `x.plist` always is the real property list. Nil when the
    /// file can't be read again. Any other document: what Save writes.
    func shareBytes(_ text: String) throws -> Data? {
        guard openBinaryAnyway else { return try serialized(text) }
        return bytesForReopen()
    }

    /// A version put in place of the whole text (Restore Previous Version):
    /// its own mixed line endings, which the replacement just dropped with
    /// the old text's. Nil when it has none.
    /// Snapshot of the current mixed line breaks (for Undo on Restore/Revert).
    var currentLineBreaks: LineBreaks? { lineBreaks }

    func adoptLineBreaks(_ breaks: LineBreaks?) {
        lineBreaks = breaks
        lineBreaksChosen = breaks != onDisk?.lineBreaks
    }

    /// Keep mixed endings lined up with an edit (`LineBreaks.replace`).
    /// Returns the breaks the edit took out of `old` (empty with no mixed
    /// endings), for Undo and Redo to put back (`restoreLineBreaks`).
    @discardableResult
    func noteTextReplacement(_ old: NSRange, newLength: Int) -> [Int] {
        lineBreaks?.replace(old, newLength: newLength) ?? []
    }

    /// The breaks of a mixed file are followed: `noteSystemEdit` has something to do.
    var followsLineBreaks: Bool { mixedLineEndings && lineBreaks != nil }

    /// The text view changed its text itself (typing, an input method, its own Undo and Redo): see `SystemLineBreaks`.
    func noteSystemEdit(_ old: NSRange, newLength: Int, oldNewlines: [Int], asked: (range: NSRange, newLength: Int)?,
                        in text: NSString, origin: SystemLineBreaks.Origin) {
        guard var breaks = lineBreaks else { return }
        lineBreaks = nil   // changed in place, not copied
        systemLineBreaks.note(old, newLength: newLength, oldNewlines: oldNewlines, asked: asked, in: text, origin: origin, breaks: &breaks)
        lineBreaks = breaks
    }

    /// A command changed the text, not the text view itself.
    func noteCommandEdit() { systemLineBreaks.commandApplied() }

    /// Undo or Redo put text back at `location` (now `within`, in `text`):
    /// the breaks an edit took from it come back (`LineBreaks.restore`).
    func restoreLineBreaks(_ removed: [Int], at location: Int, within: NSRange, in text: NSString) {
        guard !removed.isEmpty else { return }
        _ = lineBreaks?.restore(removed, at: location, within: within, in: text)
    }

    /// An edit about to replace `range` of `text` with `replacement` that
    /// keeps every line (`LineBreaks.keepsLines`: Trim Trailing Whitespace,
    /// indenting) in a file with mixed endings: how each break in `range`
    /// is written, for `placeLineBreaks` once the text is changed. Nil for
    /// any other edit (its breaks are new ones). `sameCount`: as many breaks as before is enough (Cedric's fixes).
    func keptLineBreaks(in range: NSRange, of text: NSString, replacement: String, sameCount: Bool = false) -> [LineEnding]? {
        guard let breaks = lineBreaks, breaks.isMixed, NSMaxRange(range) <= text.length else { return nil }
        let old = text.substring(with: range) as NSString
        guard LineBreaks.keepsLines(old, replacement as NSString)
                || (sameCount && LineBreaks.keepsBreaks(old: [old], new: [replacement as NSString])) else { return nil }
        return breaks.kinds(in: range, of: text)
    }

    /// After `noteTextReplacement`: the breaks now in `range` of `text`
    /// are `kinds` again (`LineBreaks.place`), each as it was written.
    func placeLineBreaks(_ kinds: [LineEnding], newlinesIn range: NSRange, in text: NSString) {
        lineBreaks?.place(kinds, newlinesIn: range, of: text)
    }

    override func contents(forType typeName: String) throws -> Any {
        // Backstop: text never replaces a binary property list on disk (nothing is written).
        try PlistFile.guardSave(to: fileURL, tabIsBinaryPlist: false)
        if let t = currentText?() { text = t }
        var state = currentState
        state.lineBreaks = mixedLineEndings ? lineBreaks : nil
        let data = try serialized(text)
        writing = (state, mixedLineEndings ? lineBreaks : nil,
                   data.count <= SafetyCopyStore.maxBytes ? data : nil)
        return data
    }

    /// The bytes iOS still lets the app use (0: not known, as in the Simulator).
    nonisolated(unsafe) static var availableMemory: () -> Int64 = { Int64(os_proc_available_memory()) }
    /// Opening holds the file's bytes, the text decoded and with its line endings made LF, and the editor's UTF-16
    /// copy: five times the file for plain ASCII.
    static let openMemoryFactor: Int64 = 5

    /// A first open that can't fit is refused before anything is read: iOS would end the app, and with it
    /// whatever else is open (sonnet-13). A reload of an open document is never refused here.
    private func refuseTooLarge(bytes: Int64) throws {
        guard onDisk == nil else { return }
        let free = Self.availableMemory()
        if free > 0, bytes > free / Self.openMemoryFactor { throw OpenError.tooLarge }
    }

    /// What `load` refuses, told from the file's first bytes.
    private func refuseBinary(head: Data) throws {
        // (UTF-32 is told by the file's length too: `load` says that.)
        guard !openBinaryAnyway, !TextCodec.hasUTF32BOM(head) else { return }
        refusedAsBinaryPlist = PlistFile.isBinaryPlist(head.prefix(PlistFile.magic.count))
        if refusedAsBinaryPlist || TextCodec.looksBinary(head) { throw OpenError.binary }
    }

    override func load(fromContents contents: Any, ofType typeName: String?) throws {
        let data: Data
        if let d = contents as? Data {
            data = d
        } else if let w = contents as? FileWrapper {
            // A directory/package wrapper (e.g. an AppleScript .scptd bundle) is not a regular file;
            // reading regularFileContents on a non-regular FileWrapper raises NSInternalInconsistencyException (astra-420).
            guard w.isRegularFile, let d = w.regularFileContents else {
                throw w.isDirectory ? OpenError.directory : OpenError.undecodable
            }
            data = d
        } else {
            throw OpenError.undecodable
        }
        // UTF-32 is refused, never read as UTF-16 (TextCodec.hasUTF32BOM): say so, and nothing is written.
        if TextCodec.hasUTF32BOM(data) { throw OpenError.utf32 }
        var stamp = stampBeforeRead
        stampBeforeRead = nil
        let (digest, read) = ContentHasher.digest(of: data) { TextCodec.decode(data) }
        guard var decoded = read else { throw OpenError.undecodable }
        // What was read, should the file have been written since the look at it.
        stamp?.digest = digest
        stamp?.size = data.count
        // A binary property list (`bplist00`) is never text on iOS: this open path does not decode
        // it to XML (the Mac does, in DocumentRead), so a plist whose first 8 KB happens to hold no
        // NUL or control byte (one long string) must not pass as text and be saved back over the file.
        let isBinaryPlist = PlistFile.isBinaryPlist(data.prefix(PlistFile.magic.count))
        refusedAsBinaryPlist = false
        if (decoded.looksBinary || isBinaryPlist) && !openBinaryAnyway {
            refusedAsBinaryPlist = isBinaryPlist
            throw OpenError.binary
        }
        if let picked = pickedEncoding {
            if picked.base == encoding.base, let again = DocumentRead.inPicked(picked, data, detected: decoded) {
                decoded = again
                decoded.encodingGuessed = false
            } else {
                pickedEncoding = nil
            }
        }
        // The bytes as first opened (not on a reload after a change elsewhere).
        if openedCopy == nil { openedCopy = SaveSafetyStores.revert.keep(data, id: openedCopyID) }
        bytesOnDisk = data.count <= SafetyCopyStore.maxBytes ? data : nil
        diskWatch.known = stamp
        readHistory = ReadHistory()
        text = decoded.text
        encoding = decoded.encoding
        encodingGuessed = decoded.encodingGuessed
        lineEnding = decoded.lineEnding
        mixedLineEndings = decoded.mixedLineEndings
        lineBreaks = decoded.lineBreaks
        systemLineBreaks.removeAll()
        onDisk = DiskState(text: decoded.text, format: .init(encoding: decoded.encoding, lineEnding: decoded.lineEnding,
                                                             mixedLineEndings: decoded.mixedLineEndings),
                           hasBOM: !decoded.encoding.bom.isEmpty,
                           lineBreaks: decoded.mixedLineEndings ? decoded.lineBreaks : nil)
        lineBreaksChosen = false
        diskStateStale = false
        if !language.isManual { language = .forFile(named: fileURL.lastPathComponent, content: decoded.text) }
        firstUnsavedEdit = nil
        if let onReload { DispatchQueue.main.async(execute: onReload) }
    }

    override func updateChangeCount(_ change: UIDocument.ChangeKind) {
        super.updateChangeCount(change)
        if change == .done, firstUnsavedEdit == nil { firstUnsavedEdit = Date() }
        if change == .done { saveBlockedUntilEdited = false }
        if change == .cleared { firstUnsavedEdit = nil }
        notifyEdited()
    }

    private func notifyEdited() {
        guard let onEditedChange else { return }
        if Thread.isMainThread { onEditedChange() } else { DispatchQueue.main.async(execute: onEditedChange) }
    }

    /// UIKit autosaves on a timer, when the app goes to the background and
    /// when the document closes; with "Save automatically" off it doesn't.
    /// Nothing is lost: the editor keeps a recovery copy while there are
    /// unsaved changes, and closing asks Save / Don't Save / Cancel.
    override func autosave(completionHandler: ((Bool) -> Void)? = nil) {
        // A pending Keep Mine / Use Theirs choice holds autosave (astra-51): the other version
        // on disk is not ours to replace before the person chooses. The text stays unsaved
        // (the Edited mark, the recovery copy) and is written after Keep Mine.
        guard !autosaveSuspended,
              SaveGate.decide(trigger: .autosave, conflictPending: externalChangePending,
                              saveInFlight: savesInFlight > 0) != .holdForConflict,
              SavePolicy.shouldAutosave(saveAutomatically: saveAutomatically(), hasUnsavedChanges: hasUnsavedChanges,
                                        blockedUntilEdited: saveBlockedUntilEdited) else {
            // Held for the choice: nothing was written, and the caller hears so.
            completionHandler?(!(externalChangePending && hasUnsavedChanges))
            return
        }
        autosaveInProgress = true
        saveErrorReported = false
        super.autosave { ok in
            DispatchQueue.main.async {
                self.autosaveInProgress = false
                if !ok { self.reportAutosaveFailureIfSilent() }
                completionHandler?(ok)
            }
        }
    }

    /// A save error was reported (handleError) since the last autosave began.
    private var saveErrorReported = false

    /// What the editor shows when UIKit's autosave gives up without saying why.
    struct SaveFailure: LocalizedError {
        var errorDescription: String? { String(localized: "The file can’t be written.") }
    }

    /// UIKit's autosave can return false without ever calling `save(to:)` or `handleError` (the file cannot be
    /// written, e.g. its permissions were taken away after Keep Mine: astra-836). Nothing then said the text was
    /// not saved, and Close closed the tab without asking. Report it like any failed save: the editor's strip says
    /// so (and keeps a recovery copy), and Close asks first. Not when the save was held for a conflict (the chooser
    /// is asking) or the text is not unsaved.
    func reportAutosaveFailureIfSilent() {
        guard hasUnsavedChanges, !externalChangePending, !closeWithoutSaving, !saveErrorReported else { return }
        saveErrorReported = true
        onSaveError?(SaveFailure())
    }

    #if DEBUG
    override func writeContents(_ contents: Any, to url: URL, for saveOperation: UIDocument.SaveOperation,
                                originalContentsURL: URL?) throws {
        testBeforeWrite?()
        try super.writeContents(contents, to: url, for: saveOperation, originalContentsURL: originalContentsURL)
    }
    #endif

    /// The private copy of the file as opened, if one was kept.
    func openedBytes() -> Data? { SaveSafetyStores.revert.load(id: openedCopyID) }

    /// The file's bytes as they are on disk now, for Reopen with Encoding…:
    /// a coordinated read of the document's URL (other writers finish
    /// first) with the access the document already has, not a cached copy.
    /// Nil when it can't be read.
    /// `coordinator`: the one to read through, so a caller that gives up
    /// waiting can `cancel()` it (Share, astra-566).
    func bytesForReopen(coordinator: NSFileCoordinator? = nil) -> Data? {
        let url = fileURL
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var data: Data?
        var error: NSError?
        (coordinator ?? NSFileCoordinator(filePresenter: self)).coordinate(readingItemAt: url, options: [.withoutChanges], error: &error) { u in
            data = try? Data(contentsOf: u)
        }
        return error == nil ? data : nil
    }

    func discardOpenedCopy() { SaveSafetyStores.revert.clear(id: openedCopyID) }

    /// Saves that arrived while one was writing (fable-07). They run as one more save of the
    /// latest text once the one in flight is done, and report that save's result. A nil url means
    /// the document's own file (.forOverwriting to fileURL): it follows the file if it moved meanwhile.
    private var waitingSaves: [(url: URL?, operation: UIDocument.SaveOperation, trigger: SaveGate.Trigger,
                                done: ((Bool) -> Void)?)] = []

    override func save(to url: URL, for saveOperation: UIDocument.SaveOperation, completionHandler: ((Bool) -> Void)? = nil) {
        startSave(to: url, for: saveOperation, trigger: autosaveInProgress ? .autosave : .explicit,
                  completionHandler: completionHandler)
    }

    /// The person asked: Save, or Save when closing. Its own way in, because `save(to:)` takes any save made while
    /// an autosave runs for UIKit's: a Save then told the caller it had saved when another version was waiting for
    /// a choice (and never brought the chooser forward), and kept fewer earlier versions.
    func saveByHand(completionHandler: ((Bool) -> Void)? = nil) {
        startSave(to: fileURL, for: .forOverwriting, trigger: .explicit, completionHandler: completionHandler)
    }

    private func startSave(to url: URL, for saveOperation: UIDocument.SaveOperation, trigger: SaveGate.Trigger,
                           completionHandler: ((Bool) -> Void)?) {
        let isAutosave = trigger == .autosave
        // The root cause of astra-774: UIKit's close-time save reaches here as `.explicit`, past the Save
        // Automatically gate in `autosave`, so Close from the "isn't saved" alert wrote the file and left
        // nothing unsaved for the recovery copy to keep. While this is set no trigger writes anything.
        if closeWithoutSaving {
            completionHandler?(true)
            return
        }
        switch SaveGate.decide(trigger: trigger, conflictPending: externalChangePending, saveInFlight: savesInFlight > 0) {
        case .holdForConflict:
            if isAutosave {
                // Not an error, and not saved: the text stays unsaved (Edited mark, recovery copy).
                completionHandler?(true)
            } else {
                completionHandler?(false)
                DispatchQueue.main.async { self.onSaveHeldForConflict?() }
            }
            return
        case .waitForInFlight:
            let own = saveOperation == .forOverwriting && url == fileURL
            waitingSaves.append((own ? nil : url, saveOperation, trigger, completionHandler))
            return
        case .write:
            break
        }
        // Nothing changed from what is on disk (an edit undone, a format
        // change undone): the file isn't written at all.
        if saveOperation == .forOverwriting, url == fileURL, cleanCheckAllowed,
           !DiskState.needsWrite(currentState, onDisk: onDisk) {
            if hasUnsavedChanges { updateChangeCount(.cleared) }
            firstUnsavedEdit = nil
            completionHandler?(true)
            onSaved?()
            notifyEdited()
            return
        }
        // A save started while another is still writing shares the one `writing` slot: neither completion can
        // say what the disk holds (the first can see the second's state, and the second may fail), so the
        // snapshot is distrusted and the next save writes.
        if savesInFlight > 0 { overlappedSaves = true }
        writing = nil
        if saveOperation == .forOverwriting, url == fileURL {
            // Keep Mine replaces a version nobody confirmed a copy of: the copy is made and checked first, or
            // nothing is written and the person is asked again, now told there is no copy (astra-621).
            if keepMineNeedsCopy {
                guard confirmedCopyOfDisk() else {
                    keepMineNeedsCopy = false
                    externalChangePending = true
                    bytesOnDisk = nil
                    completionHandler?(false)
                    if let onExternalChange { DispatchQueue.main.async(execute: onExternalChange) }
                    return
                }
                keepMineNeedsCopy = false
            } else {
                backUpBeforeWrite(isAutosave: isAutosave)
            }
        }
        savesInFlight += 1
        super.save(to: url, for: saveOperation) { ok in
            self.savesInFlight = max(0, self.savesInFlight - 1)
            // The file had been changed by another program: nothing was written, and the person is asked.
            let changedElsewhere = self.diskWatch.takeRefusal() && !ok
            if changedElsewhere { self.externalChangePending = true }
            if self.overlappedSaves || !ok {
                if self.savesInFlight == 0 { self.overlappedSaves = false }
                if url == self.fileURL { self.markDiskStateStale() }
            } else if ok {
                if !self.hasUnsavedChanges { self.firstUnsavedEdit = nil }
                if let w = self.writing, url == self.fileURL {
                    self.onDisk = w.state
                    if self.lineBreaks == w.state.lineBreaks { self.lineBreaksChosen = false }
                    self.bytesOnDisk = w.bytes
                    self.diskStateStale = false
                    // Not `w.breaks` back over `lineBreaks`: that copy is the map for the text as it was
                    // written, and an edit made while the write ran has been noted on the live map since.
                    // Putting the copy back dropped those edits, so the next save lost the kind of an
                    // untouched CRLF (Astra round 3, item 1).
                }
            }
            self.writing = nil
            // A failed save leaves the text unsaved (the Edited mark, the
            // recovery copy), whatever UIDocument's count says.
            if !ok, !self.hasUnsavedChanges { super.updateChangeCount(.done) }
            completionHandler?(ok)
            if ok { self.onSaved?() }
            if changedElsewhere, let ask = self.onExternalChange { DispatchQueue.main.async(execute: ask) }
            self.notifyEdited()
            self.runWaitingSaves()
        }
    }

    /// After a save: the saves that waited for it run as one save of the text as it is now.
    private func runWaitingSaves() {
        let waiting = waitingSaves
        waitingSaves = []
        guard !waiting.isEmpty else { return }
        #if DEBUG
        testBeforeWaitingSaves?()
        #endif
        guard let trigger = SaveGate.resave(after: waiting.map(\.trigger), conflictPending: externalChangePending) else {
            // A choice is pending: nothing writes. Autosaves report as a hold does; a waiting
            // explicit Save is refused and the chooser comes forward.
            for w in waiting { w.done?(w.trigger == .autosave) }
            if waiting.contains(where: { $0.trigger == .explicit }) {
                DispatchQueue.main.async { self.onSaveHeldForConflict?() }
            }
            return
        }
        // Own-file saves merge into one save to the CURRENT fileURL; any other target runs on its own.
        let own = waiting.filter { $0.url == nil }
        let others = waiting.filter { $0.url != nil }
        if !own.isEmpty {
            let ownTrigger = SaveGate.resave(after: own.map(\.trigger), conflictPending: externalChangePending) ?? trigger
            startSave(to: fileURL, for: .forOverwriting, trigger: ownTrigger) { ok in
                for w in own { w.done?(ok) }
            }
        }
        for w in others {
            if let u = w.url { startSave(to: u, for: w.operation, trigger: w.trigger, completionHandler: w.done) }
        }
    }

    #if DEBUG
    /// Check builds only: the Nth write of this document (1-based, in order) fails
    /// as a full disk does, after `contents(forType:)` ran.
    nonisolated(unsafe) var testFailWrite: (@Sendable (Int) -> Bool)?
    nonisolated(unsafe) private var testWriteCalls = 0
    #endif

    override func writeContents(_ contents: Any, andAttributes additionalFileAttributes: [AnyHashable: Any]?,
                                safelyTo url: URL, for saveOperation: UIDocument.SaveOperation) throws {
        #if DEBUG
        testWriteCalls += 1
        if testFailWrite?(testWriteCalls) == true { throw CocoaError(.fileWriteOutOfSpace) }
        #endif
        // On the writing queue, inside the coordinated write: no program that coordinates can come between.
        if saveOperation == .forOverwriting, let data = contents as? Data,
           !DiskCheck.mayReplace(diskWatch.known, at: url, with: data) {
            diskWatch.refuse()
            throw OpenError.changedOnDisk
        }
        try super.writeContents(contents, andAttributes: additionalFileAttributes, safelyTo: url, for: saveOperation)
        var stamp = DiskStamp.of(url)
        stamp?.digest = (contents as? Data).map(ContentHasher.digest(of:))
        diskWatch.known = stamp
    }

    /// The file's bytes as they are now, if they fit the safety-copy cap (a larger file is not read here).
    private func currentDiskBytesIfCopyable() -> Data? {
        var st = stat()
        guard stat(fileURL.path, &st) == 0, st.st_size <= off_t(SaveSafetyStores.copies.maxBytes) else { return nil }
        return bytesForReopen()
    }

    /// Copies what the file holds now to the safety copies and returns true only once that copy is on disk.
    /// A missing file has nothing to lose (true); anything else that stops the copy (a stat or read error, a
    /// file over the cap, a failed write) is false.
    private func confirmedCopyOfDisk() -> Bool {
        var st = stat()
        guard stat(fileURL.path, &st) == 0 else { return errno == ENOENT }
        let store = SaveSafetyStores.copies
        // Before the read: a change during it no longer matches.
        var copied = DiskStamp.of(fileURL)
        guard st.st_size <= off_t(store.maxBytes), let data = bytesForReopen() else { return false }
        copied?.digest = ContentHasher.digest(of: data)
        let copy = SafetyCopy(documentPath: recoveryPath, displayName: displayName, kind: .original, savedAt: Date(),
                              sourceDate: fileModificationDate, pinned: nil)
        do {
            try store.keep(data, as: copy)
            readHistory.hasCopy = true
            // Only the version copied may be replaced: one that arrives before the write is asked about (hunt30-09).
            diskWatch.known = copied
            return true
        } catch {
            NSLog("Owlink couldn't keep a copy before Keep Mine: %@", error.localizedDescription)
            return false
        }
    }

    /// Keep the last disk bytes for Restore Previous Version before writing.
    private func backUpBeforeWrite(isAutosave: Bool) {
        // No snapshot (Keep Mine drops it, a failed save does): read what the file holds now, so the
        // version about to be replaced is copied even if it arrived after the one the chooser copied (astra-621).
        let fresh = bytesOnDisk == nil
        guard let data = bytesOnDisk ?? currentDiskBytesIfCopyable() else { return }
        let throttled = isAutosave && !fresh
        let path = recoveryPath, name = displayName, modified = fileModificationDate
        let history = readHistory
        let result: @Sendable (Bool) -> Void = { [weak self] kept in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.noteVersionKept(kept) } }
        }
        SaveSafetyStores.queue.async {
            let store = SaveSafetyStores.copies
            let snapshot = store.all()
            let newest = store.copies(forDocumentPath: path, in: snapshot).first { $0.kind == .original }
            let newestBytes = newest.flatMap { $0.byteCount == data.count ? store.data(for: $0) : nil }
            let firstSinceRead = !history.hasCopy
            if firstSinceRead, let newest, newestBytes == data {
                do {
                    if newest.pinned != true { try store.pin(newest) }
                    history.hasCopy = true
                } catch {
                    NSLog("Owlink couldn't pin a pre-save copy: %@", error.localizedDescription)
                    result(false)
                }
                return
            }
            let now = Date()
            guard SaveHistory.shouldKeep(bytesOnDisk: data, newestKept: newestBytes, isAutosave: throttled,
                                         newestSavedAt: newest?.savedAt, now: now, firstSinceRead: firstSinceRead) else { return }
            let copy = SafetyCopy(documentPath: path, displayName: name, kind: .original, savedAt: now,
                                  sourceDate: modified, pinned: firstSinceRead ? true : nil)
            do {
                let kept = try store.keep(data, as: copy)
                history.hasCopy = true
                let updated = (snapshot + [kept]).sorted {
                    if $0.savedAt != $1.savedAt { return $0.savedAt > $1.savedAt }
                    return $0.id < $1.id
                }
                let remaining = store.pruneSaveHistory(forDocumentPath: path, in: updated)
                store.pruneSaveHistoryBudget(in: remaining)
                result(true)
            } catch {
                NSLog("Owlink couldn't keep a pre-save copy: %@", error.localizedDescription)
                result(false)
            }
        }
    }

    /// Save (and revert) errors: UIDocument's default only logs them. The
    /// editor shows them; nothing is presented modally.
    override func handleError(_ error: Error, userInteractionPermitted: Bool) {
        saveErrorReported = true
        // Not a failure to report: the save's completion asks Keep Mine or Use Theirs.
        if case OpenError.changedOnDisk = error { return finishedHandlingError(error, recovered: false) }
        if case OpenError.unencodable = error { saveBlockedUntilEdited = true }
        let report = onSaveError
        DispatchQueue.main.async { report?(error) }
        finishedHandlingError(error, recovered: false)
    }

    /// Counts the times editing was stopped at once: an `enableEditing` from before then doesn't allow it again.
    private var editingStops = 0

    /// The default "does nothing": the editor makes the text read-only.
    override func disableEditing() {
        super.disableEditing()
        // At once: a key pressed before the next turn would go into text the reload is about to replace.
        let f = onEditingAllowed
        guard Thread.isMainThread else { return DispatchQueue.main.async { f?(false) } }
        editingStops += 1
        f?(false)
    }

    override func enableEditing() {
        super.enableEditing()
        // After `onReload`, which is waiting too; not if editing was stopped again meanwhile.
        let stops = editingStops, f = onEditingAllowed
        DispatchQueue.main.async { if stops == self.editingStops { f?(true) } }
    }

    /// UIDocument reverts when the file changed elsewhere, which discards
    /// unsaved edits. With unsaved edits it doesn't, yet: the editor copies
    /// both sides and asks (`onExternalChange`).
    override func presentedItemDidMove(to newURL: URL) {
        let oldURL = fileURL
        super.presentedItemDidMove(to: newURL)
        let oldPath = oldURL.standardizedFileURL.resolvingSymlinksInPath().path
        let newPath = newURL.standardizedFileURL.resolvingSymlinksInPath().path
        guard oldPath != newPath else { return }
        DispatchQueue.main.async { [weak self] in
            self?.onFileMoved?(oldURL, newURL)
        }
    }

    override func revert(toContentsOf url: URL, completionHandler: ((Bool) -> Void)? = nil) {
        switch ExternalChange.onRevert(hasUnsavedChanges: hasUnsavedChanges, chosen: revertChosen, asking: externalChangePending) {
        case .reload:
            revertChosen = false
            externalChangePending = false
            super.revert(toContentsOf: url, completionHandler: completionHandler)
        case .askFirst:
            bytesOnDisk = nil
            externalChangePending = true
            completionHandler?(false)
            if let onExternalChange { DispatchQueue.main.async(execute: onExternalChange) }
        case .ignore:
            completionHandler?(false)
        }
    }

    /// Reads the file again after the person chose its version on disk
    /// (Use Theirs, Keep Other Version in a conflict).
    func revertAfterChoice(_ done: @escaping (Bool) -> Void) {
        revertChosen = true
        revert(toContentsOf: fileURL, completionHandler: done)
    }

    /// The snapshot may not match the file; the next save writes and clears it.
    func markDiskStateStale() {
        diskStateStale = true
        bytesOnDisk = nil
    }

    /// Keep Mine: the edits stay unsaved, and the next save replaces theirs.
    /// `copyDeclined`: the alert said no copy of the other version exists (it could not be made) and the person
    /// chose Keep Mine anyway; otherwise the save first copies what is on disk and writes nothing if it cannot.
    /// `saved`: whether that write worked, with Save Automatically on.
    func keepMineAfterExternalChange(copyDeclined: Bool = false, saved: ((Bool) -> Void)? = nil) {
        keepMineNeedsCopy = !copyDeclined
        externalChangePending = false
        diskWatch.known = nil
        markDiskStateStale()
        updateChangeCount(.done)
        // The held text is written now, not at UIKit's next timer.
        if saveAutomatically() { autosave(completionHandler: saved) }
    }

    var displayName: String { fileURL.lastPathComponent }

    /// The file types the document browser shows: text of any kind, any
    /// other file (opened as text when it is text), and the documents that
    /// are folders (older Pages, Numbers and Keynote ones, RTFD), which are
    /// no `.data` and were grayed out; the viewer shows them (astra-197).
    static let browsableTypes: [UTType] = [.text, .sourceCode, .script, .json, .xml, .yaml, .commaSeparatedText,
                                            .propertyList, .data, .rtfd]
        + ["com.apple.iwork.pages.pages", "com.apple.iwork.numbers.numbers", "com.apple.iwork.keynote.key"].compactMap { UTType($0) }
}
