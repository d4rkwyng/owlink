import Foundation

/// One tab as it was when the session was saved.
public struct SessionTab: Codable, Equatable, Sendable {
    public var id: UUID
    /// The file, or nil for an untitled tab.
    public var path: String?
    /// "Untitled 3": kept so a restored tab keeps its name.
    public var untitledName: String?
    /// `untitledName` is a file's name ("notes.md", opened from a zip): it
    /// tells the language, and Save As suggests it as it is.
    public var namedLikeFile: Bool?
    /// Unsaved changes, kept in the session's buffer file `<id>.txt`.
    public var hasBuffer: Bool
    public var encoding: TextEncoding
    public var lineEnding: LineEnding
    /// A language the user picked by hand (nil: detect again).
    public var language: Language?
    public var selectionLocation: Int
    public var selectionLength: Int
    /// The first visible line, to scroll back to.
    public var topLine: Int
    /// The file's modification date when its buffer was saved; if the
    /// file changed on disk since, the buffer still wins (it is the
    /// user's unsaved work) but the tab says so.
    public var fileModified: Date?
    /// The file's size and identity with `fileModified` (DiskStamp); nil
    /// in sessions saved before 0.5.4, which then compare the date only.
    public var fileSize: Int?
    public var fileID: DiskStamp.FileID?
    /// What the file looked like when the buffer was saved.
    public var diskStamp: DiskStamp {
        DiskStamp(modified: fileModified, size: fileSize, identity: fileID, changeTime: fileChangeTime, digest: fileDigest)
    }
    /// The stamp's change time and content digest (DiskStamp), so an edit
    /// that put the file's date back is still seen after a relaunch; nil in
    /// sessions saved before 0.7.5.
    public var fileChangeTime: DiskStamp.ChangeTime?
    public var fileDigest: Data?
    /// When a stamp without a change time was last known to be the file's:
    /// when the tab was closed or its session saved. Set by `loadForLaunch`
    /// and kept in the session, as the tab can be saved again before it is
    /// rebuilt (DiskStamp.restored). Nil for any other tab.
    public var fileKnownAt: Date?
    /// Bookmarked lines (0-based); nil in sessions saved before bookmarks.
    public var bookmarks: [Int]?
    /// Indentation picked for this tab (nil: the file's own or the default).
    public var indentation: Indentation?
    /// Folded regions, by header line (0-based); nil when none is folded
    /// and in sessions saved before folding.
    public var folds: [Int]?
    /// `folds` for the text the tab opens with. They are line numbers only, so in a file another app has changed since
    /// they would fold whatever is on those lines now: none then (astra-402).
    public func folds(fromBuffer: Bool, file now: DiskStamp?) -> [Int]? {
        fromBuffer || !DiskStamp.changed(known: diskStamp, current: now) ? folds : nil
    }
    /// View › Split Editor: the second pane (nil unsplit and in sessions
    /// saved before 0.3.0).
    public var split: SplitEditorState?
    /// The preview was in its own window (View › Detach Preview), and
    /// that window's frame (NSWindow's frame descriptor). Nil otherwise.
    public var previewDetached: Bool?
    public var previewFrame: String?
    /// The preview was docked beside the text (View › Show Preview).
    /// Nil when it wasn't, and in sessions saved before a docked preview
    /// was remembered: nil means not shown, so those sessions still open
    /// with the preview closed. Only `true` reopens it.
    public var previewShown: Bool?
    /// The docked preview's width in points (the pane, as laid out). Nil
    /// with none shown, or when the split had no size yet; restore then
    /// uses the usual half. The dock is a vertical split with the preview
    /// always to the right of the editor, so there is no side to store.
    public var previewWidth: Double?
    /// A PDF tab (a read-only viewer, never written): its page and zoom.
    /// Nil for text tabs and in sessions saved before PDF tabs.
    public var pdf: PDFTabState?
    /// An image tab (read-only): its zoom and scroll. Nil otherwise.
    public var image: ImageTabState?
    /// An Office / iWork document in a Quick Look tab. Nil otherwise.
    public var office: OfficeTabState?
    /// A binary (DER) certificate or PKCS#7 bundle in a certificate tab. Nil otherwise.
    public var certificate: OfficeTabState?
    /// A zip in a contents tab. Nil otherwise.
    public var archive: OfficeTabState?
    /// An audio or video file in a player tab: its position. Nil otherwise.
    public var media: MediaTabState?
    /// A 3D model (STL, 3MF) in a viewer tab. Nil otherwise.
    public var model: OfficeTabState?
    /// A text tab whose name looks like a PDF; older sessions omit this.
    public var explicitText: Bool?
    /// The encoding was Owlink's guess (not valid UTF-8) and the user
    /// hadn't kept it or picked one. Only `true` is stored.
    public var encodingGuessed: Bool?
    public var encodingChosen: Bool?
    /// The file mixed line endings and saving kept each one (LineBreaks):
    /// the buffer holds the text with those breaks written in, read back
    /// against `lineEnding` (the most common kind), never from the file.
    /// Only `true` is stored.
    public var mixedLineEndings: Bool?
    /// The tab shows a binary property list as XML and saves it back as
    /// binary (`PlistFile`). Only `true` is stored.
    public var binaryPlist: Bool?

    /// View › Writing Mode's switches for this tab (nil: both off, and in
    /// sessions saved before 0.4.0).
    public var writing: WritingModeState?
    /// The stats popover's word goal for an untitled tab (a file's goal is
    /// in `Session.wordGoals`, by path). Never written into the text.
    public var wordGoal: Int?
    /// "Not in This File" on a grammar hint: no automatic sends for this tab. Only `true` is stored.
    public var hintsOff: Bool?

    /// When it was closed (closed tabs only; nil in 0.2.0 sessions).
    public var closed: Date?

    /// A read-only viewer tab (PDF, image, Office, certificate, zip, audio or video, 3D model): no text, no buffer.
    public var isViewer: Bool { pdf != nil || image != nil || office != nil || certificate != nil || archive != nil || media != nil || model != nil }

    /// It holds text that is nowhere else: unsaved edits in a buffer, or a
    /// transcript not saved to a file.
    public var holdsUnsavedText: Bool { hasBuffer || media?.transcript?.isUnsaved == true }

    /// A tab saved as text by a version that had no viewer for its file: the
    /// same tab as that viewer's; nil when it stays text. Only a clean tab
    /// whose file reads as binary (`looksBinary`): text that a viewer also
    /// shows (Open as Text on an STL) stays as it was left.
    public func movedToViewer(looksBinary: Bool, kind: () -> DocumentKind) -> SessionTab? {
        guard looksBinary, !hasBuffer, explicitText != true, !isViewer, path != nil else { return nil }
        var t = self
        switch kind() {
        case .text: return nil
        case .pdf: t.pdf = PDFTabState()
        case .image: t.image = ImageTabState()
        case .office: t.office = OfficeTabState()
        case .certificate: t.certificate = OfficeTabState()
        case .archive: t.archive = OfficeTabState()
        case .media: t.media = MediaTabState()
        case .model: t.model = OfficeTabState()
        }
        return t
    }

    public init(id: UUID = UUID(), path: String? = nil, untitledName: String? = nil, hasBuffer: Bool = false,
                encoding: TextEncoding = .utf8, lineEnding: LineEnding = .lf, language: Language? = nil,
                selectionLocation: Int = 0, selectionLength: Int = 0, topLine: Int = 0, fileModified: Date? = nil,
                fileSize: Int? = nil, fileID: DiskStamp.FileID? = nil,
                fileChangeTime: DiskStamp.ChangeTime? = nil, fileDigest: Data? = nil,
                bookmarks: [Int]? = nil, indentation: Indentation? = nil, previewDetached: Bool? = nil, previewFrame: String? = nil,
                previewShown: Bool? = nil, previewWidth: Double? = nil, pdf: PDFTabState? = nil,
                image: ImageTabState? = nil, office: OfficeTabState? = nil, certificate: OfficeTabState? = nil, archive: OfficeTabState? = nil, media: MediaTabState? = nil, model: OfficeTabState? = nil, folds: [Int]? = nil,
                split: SplitEditorState? = nil, writing: WritingModeState? = nil, wordGoal: Int? = nil, explicitText: Bool? = nil) {
        self.id = id
        self.path = path
        self.untitledName = untitledName
        self.hasBuffer = hasBuffer
        self.encoding = encoding
        self.lineEnding = lineEnding
        self.language = language
        self.selectionLocation = selectionLocation
        self.selectionLength = selectionLength
        self.topLine = topLine
        self.fileModified = fileModified
        self.fileSize = fileSize
        self.fileID = fileID
        self.fileChangeTime = fileChangeTime
        self.fileDigest = fileDigest
        self.bookmarks = bookmarks
        self.indentation = indentation
        self.previewDetached = previewDetached
        self.previewFrame = previewFrame
        self.previewShown = previewShown
        self.previewWidth = previewWidth
        self.pdf = pdf
        self.image = image
        self.office = office
        self.certificate = certificate
        self.archive = archive
        self.media = media
        self.model = model
        self.folds = folds
        self.split = split
        self.writing = writing
        self.wordGoal = wordGoal
        self.explicitText = explicitText
    }
}

extension SessionTab {
    /// Reads what can be read. Only the id and `hasBuffer` must be there: a
    /// value this version doesn't know (a language a newer one added) or a
    /// damaged number costs that one setting, not every tab in the session.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func optional<T: Decodable>(_ key: CodingKeys) -> T? {
            guard let value = try? c.decodeIfPresent(T.self, forKey: key) else { return nil }
            return value
        }
        // Never negative: the caret arithmetic at launch would trap.
        func position(_ key: CodingKeys) -> Int {
            let value: Int? = optional(key)
            return max(0, value ?? 0)
        }
        // There but unreadable: still a tab of that viewer, from its start.
        func viewer<T: Decodable>(_ key: CodingKeys, _ start: T) -> T? {
            guard c.contains(key), (try? c.decodeNil(forKey: key)) != true else { return nil }
            let value: T? = optional(key)
            return value ?? start
        }
        self.init(id: try c.decode(UUID.self, forKey: .id), hasBuffer: try c.decode(Bool.self, forKey: .hasBuffer),
                  selectionLocation: position(.selectionLocation), selectionLength: position(.selectionLength),
                  topLine: position(.topLine))
        path = optional(.path)
        untitledName = optional(.untitledName)
        language = optional(.language)
        fileModified = optional(.fileModified)
        fileSize = optional(.fileSize)
        fileID = optional(.fileID)
        fileChangeTime = optional(.fileChangeTime)
        fileDigest = optional(.fileDigest)
        fileKnownAt = optional(.fileKnownAt)
        bookmarks = optional(.bookmarks)
        indentation = optional(.indentation)
        folds = optional(.folds)
        split = optional(.split)
        previewDetached = optional(.previewDetached)
        previewFrame = optional(.previewFrame)
        previewShown = optional(.previewShown)
        previewWidth = optional(.previewWidth)
        explicitText = optional(.explicitText)
        namedLikeFile = optional(.namedLikeFile)
        encodingGuessed = optional(.encodingGuessed)
        encodingChosen = optional(.encodingChosen)
        mixedLineEndings = optional(.mixedLineEndings)
        binaryPlist = optional(.binaryPlist)
        writing = optional(.writing)
        wordGoal = optional(.wordGoal)
        // There but unreadable: still off, never a send the user had stopped.
        hintsOff = viewer(.hintsOff, true)
        closed = optional(.closed)
        pdf = viewer(.pdf, PDFTabState())
        image = viewer(.image, ImageTabState())
        office = viewer(.office, OfficeTabState())
        certificate = viewer(.certificate, OfficeTabState())
        archive = viewer(.archive, OfficeTabState())
        media = viewer(.media, MediaTabState())
        model = viewer(.model, OfficeTabState())
        if let known: LineEnding = optional(.lineEnding) { lineEnding = known }
        if let known: TextEncoding = optional(.encoding) {
            encoding = known
        } else {
            // Not known here: a guess, which the tab says before it is saved.
            encodingChosen = nil
            encodingGuessed = true
        }
    }
}

/// A list read one element at a time: one that can't be read is left out,
/// and `dropped` says where it was.
private struct SparedList<Element: Decodable>: Decodable {
    var elements: [Element] = []
    var dropped: [Int] = []

    private struct Entry: Decodable {
        let value: Element?
        init(from decoder: Decoder) throws { value = try? Element(from: decoder) }
    }

    init(from decoder: Decoder) throws {
        let entries = try decoder.singleValueContainer().decode([Entry].self)
        for (i, entry) in entries.enumerated() {
            if let value = entry.value { elements.append(value) } else { dropped.append(i) }
        }
    }
}

/// One window's tabs, in order.
public struct SessionWindow: Codable, Equatable, Sendable {
    public var tabs: [SessionTab]
    public var selectedTab: Int
    /// NSWindow's frame descriptor string.
    public var frame: String?
    /// Window › Float on Top. Only `true` is stored; nil (and a session
    /// saved before the key) is off. The app keeps this apart from the
    /// live window level, which full screen changes on its own.
    public var floatOnTop: Bool?
    /// Some of its tabs couldn't be read (`Session.lostTabs`). Never stored.
    var lostTabs = false

    private enum CodingKeys: String, CodingKey { case tabs, selectedTab, frame, floatOnTop }

    public init(tabs: [SessionTab], selectedTab: Int = 0, frame: String? = nil, floatOnTop: Bool? = nil) {
        self.tabs = tabs
        self.selectedTab = selectedTab
        self.frame = frame
        self.floatOnTop = floatOnTop
    }

    /// One damaged tab costs that tab, not its window.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let list = try c.decode(SparedList<SessionTab>.self, forKey: .tabs)
        let selected = (try? c.decode(Int.self, forKey: .selectedTab)) ?? 0
        let droppedBefore = list.dropped.filter { $0 < selected }.count
        self.init(tabs: list.elements, selectedTab: min(max(0, selected - droppedBefore), max(0, list.elements.count - 1)),
                  frame: (try? c.decodeIfPresent(String.self, forKey: .frame)) ?? nil,
                  floatOnTop: (try? c.decodeIfPresent(Bool.self, forKey: .floatOnTop)) ?? nil)
        lostTabs = !list.dropped.isEmpty
    }
}

public struct Session: Codable, Equatable, Sendable {
    public static let currentVersion = 1
    public var version = Session.currentVersion
    public var windows: [SessionWindow]
    /// Unused since untitled names reuse the lowest free number (kept so
    /// older session files still decode).
    public var untitledCounter: Int
    /// Tabs the user closed, oldest first, for File › Reopen Closed Tab.
    /// One with `hasBuffer` keeps its text in its buffer file, so closing
    /// a tab with unsaved changes never loses them. Nil in older sessions.
    public var closedTabs: [SessionTab]?
    /// The folder open in the folder sidebar (File › Open Folder…). Nil
    /// with none open and in sessions saved before 0.2.0.
    public var folder: SessionFolder?
    /// Files' word goals (the stats popover), by path, most recently set
    /// last (`FileWordGoals`). Nil with none and in sessions before 0.4.0.
    public var wordGoals: [FileWordGoal]?
    /// Buffers launch found but couldn't read (permissions, an I/O
    /// error): kept, never pruned, and tried again at the next launch
    /// (`SessionStore.holdBuffer`). Nil with none and in older sessions.
    public var heldBuffers: [UUID]?
    /// Held closed tabs that were reopened (⇧⌘T read the buffer and
    /// journaled it) but whose buffer the next launch couldn't read: the
    /// reopen is still owed. Each launch that can read the buffer opens
    /// the tab (`SessionStore.applyJournal`); until then its closed entry
    /// never expires (`ClosedTabs.expire(keeping:)`) and its buffer stays
    /// held, across any number of commits. Nil with none and in older
    /// sessions (which then keep it held and closed, as before).
    public var heldReopened: [UUID]?
    /// Part of the saved session couldn't be read, so it may not name every
    /// buffer that holds unsaved text: launch brings back the ones it
    /// doesn't name (`SessionStore.loadForLaunch`). Never stored.
    public internal(set) var lostTabs = false

    private enum CodingKeys: String, CodingKey {
        case version, windows, untitledCounter, closedTabs, folder, wordGoals, heldBuffers, heldReopened
    }

    /// One damaged tab, or a damaged folder or goal, costs only itself.
    /// The version and the list of windows must be readable.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        let list = try c.decode(SparedList<SessionWindow>.self, forKey: .windows)
        windows = list.elements
        var lost = !list.dropped.isEmpty || list.elements.contains { $0.lostTabs }
        windows.removeAll { $0.lostTabs && $0.tabs.isEmpty }
        // As written: the marks are told once, for the whole session.
        for i in windows.indices { windows[i].lostTabs = false }
        untitledCounter = (try? c.decode(Int.self, forKey: .untitledCounter)) ?? 0
        /// A value that names buffers: unreadable is not the same as absent.
        func naming<T: Decodable>(_ type: T.Type, _ key: CodingKeys) -> T? {
            do { return try c.decodeIfPresent(type, forKey: key) } catch { lost = true; return nil }
        }
        let closed = naming(SparedList<SessionTab>.self, .closedTabs)
        closedTabs = closed?.elements
        if closed?.dropped.isEmpty == false { lost = true }
        heldBuffers = naming([UUID].self, .heldBuffers)
        heldReopened = naming([UUID].self, .heldReopened)
        folder = (try? c.decodeIfPresent(SessionFolder.self, forKey: .folder)) ?? nil
        wordGoals = (try? c.decodeIfPresent([FileWordGoal].self, forKey: .wordGoals)) ?? nil
        lostTabs = lost
    }

    public init(windows: [SessionWindow], untitledCounter: Int = 0, closedTabs: [SessionTab]? = nil, folder: SessionFolder? = nil,
                wordGoals: [FileWordGoal]? = nil) {
        self.windows = windows
        self.untitledCounter = untitledCounter
        self.closedTabs = closedTabs
        self.folder = folder
        self.wordGoals = wordGoals
    }

    public var allTabs: [SessionTab] { windows.flatMap(\.tabs) }

    /// Every tab id whose unsaved text this session keeps in a buffer
    /// file: open and closed tabs with `hasBuffer`, and held buffers.
    public var bufferIDs: Set<UUID> {
        Set(allTabs.filter(\.hasBuffer).map(\.id) + (closedTabs ?? []).filter(\.hasBuffer).map(\.id) + (heldBuffers ?? []))
    }
}

/// Whether the last session's open tabs should be restored at launch.
public enum SessionReopenPolicy {
    /// The preference's defaults key (Settings › General › Reopen files
    /// from last session).
    public static let key = "reopenFilesFromLastSession"

    /// Owlink's own preference, on until the user turns it off. (0.5.1
    /// followed macOS's global NSQuitAlwaysKeepsWindows while it was unset:
    /// anyone with that set to false had their whole session, unsaved text
    /// included, parked in Reopen Closed Tab without choosing it.)
    public static func shouldReopen(explicit: Bool?) -> Bool {
        explicit ?? true
    }

    /// The preference as stored in `defaults`: nil when unset. Read with
    /// `bool(forKey:)`, so a `-reopenFilesFromLastSession NO` launch
    /// argument (a string) counts as well as a stored Bool.
    public static func explicitPreference(in defaults: UserDefaults) -> Bool? {
        defaults.object(forKey: key) == nil ? nil : defaults.bool(forKey: key)
    }

    public static func shouldReopen(in defaults: UserDefaults) -> Bool {
        shouldReopen(explicit: explicitPreference(in: defaults))
    }

    /// What launch does with the last session's windows. With reopen on,
    /// all of them come back. With it off, only tabs with unsaved text come
    /// back as open tabs (that text is nowhere else, and on the closed
    /// list it would fall under `ClosedTabs.keepDays` / `unsavedLimit`);
    /// every other tab goes to `park`, for File › Reopen Closed Tab. The
    /// selected tab stays selected when it comes back, else the first one.
    public static func plan(_ windows: [SessionWindow], reopen: Bool) -> (windows: [SessionWindow], park: [SessionTab]) {
        guard !reopen else { return (windows, []) }
        var kept: [SessionWindow] = []
        var park: [SessionTab] = []
        for w in windows {
            let selectedID = w.tabs.indices.contains(w.selectedTab) ? w.tabs[w.selectedTab].id : nil
            let unsaved = w.tabs.filter(\.holdsUnsavedText)
            park += w.tabs.filter { !$0.holdsUnsavedText }
            guard !unsaved.isEmpty else { continue }
            var nw = w
            nw.tabs = unsaved
            nw.selectedTab = unsaved.firstIndex { $0.id == selectedID } ?? 0
            kept.append(nw)
        }
        return (kept, park)
    }
}

/// Whether a tab's text has to be kept in a session buffer file.
public enum SessionBufferPolicy {
    /// True for unsaved edits, an untitled tab with text, and a file tab
    /// whose file has vanished from disk: its text then exists only in the
    /// tab (a hidden tab learns of a deletion late, so quitting must not
    /// treat it as clean and drop it).
    public static func needsBuffer(isDirty: Bool, hasFile: Bool, isEmpty: Bool, fileMissing: Bool, binaryBlocksSave: Bool = false) -> Bool {
        // A held binary tab keeps no buffer: its text isn't the file's, so restore must reopen the file.
        if binaryBlocksSave { return false }
        return isDirty || (!hasFile && !isEmpty) || (hasFile && fileMissing)
    }

    /// Whether closing a tab (File › Reopen Closed Tab) keeps its text in a
    /// buffer: same rule as at quit, so a hidden tab whose file was deleted
    /// is not closed as if it were clean (its text is then the only copy).
    public static func keepsTextWhenClosing(isDirty: Bool, hasFile: Bool, isEmpty: Bool, fileMissing: Bool, binaryBlocksSave: Bool = false) -> Bool {
        needsBuffer(isDirty: isDirty, hasFile: hasFile, isEmpty: isEmpty, fileMissing: fileMissing, binaryBlocksSave: binaryBlocksSave)
    }
}

/// Filters tabs that cannot be restored because their file was moved or
/// deleted. Unsaved buffers and untitled tabs remain eligible.
public enum SessionRestoreList {
    public static func openTabs(_ tabs: [SessionTab], fileExists: (String) -> Bool) -> [SessionTab] {
        tabs.filter { tab in
            guard let path = tab.path, !tab.holdsUnsavedText else { return true }
            return fileExists(path)
        }
    }
}

/// The folder sidebar as it was: its folder, whether it showed, its width
/// and the folders expanded in it (paths relative to the folder, parents
/// first, at most `expandedLimit`).
public struct SessionFolder: Codable, Equatable, Sendable {
    public static let expandedLimit = 200
    public var path: String
    public var visible: Bool
    public var width: Double?
    public var expanded: [String]?
    public var showHidden: Bool?

    public init(path: String, visible: Bool = true, width: Double? = nil, expanded: [String]? = nil, showHidden: Bool? = nil) {
        self.path = path
        self.visible = visible
        self.width = width
        self.expanded = expanded.map { Array($0.prefix(Self.expandedLimit)) }
        self.showHidden = showHidden
    }
}

/// Saves and restores the session: `session.json` plus one UTF-8 buffer
/// file per tab with unsaved changes, in a directory under Application
/// Support. Every write is atomic (temp file + rename), so a crash
/// mid-write leaves the previous version intact; buffers are written
/// before the session that refers to them.
///
/// A buffer the committed `session.json` doesn't name yet (a new tab's
/// first text, a file's first edit) is first listed in the journal
/// `pending-buffers.json`, then written. Committing a session clears
/// the journal. If the app dies in between, the older session still
/// reads fine, but launch (`loadForLaunch`) finds the journaled buffers
/// and brings them back instead of leaving them for the next prune.
/// A buffer that was deliberately let go (its tab saved, discarded or
/// closed empty) is not in the journal once a session without it has
/// been committed, so it never comes back.
///
/// A closed tab reopened since the commit (File › Reopen Closed Tab) is
/// journaled too, as `reopened`, before its buffer is written again:
/// launch then opens it, whether or not its closed entry kept a buffer,
/// before closed tabs past `ClosedTabs.keepDays` are let go, so newer
/// text written under an old closing date isn't deleted with it.
///
/// Each commit is numbered (`generation` in `session.json`), and the
/// journal says which commit it waits for. A journal whose commit is
/// already in `session.json` (the app died after the commit, before the
/// journal was removed, or removing it failed) is spent: launch ignores
/// it, so a buffer that commit let go can't come back from it.
///
/// Going back to an older build is not supported for a store with work
/// still pending (a journal, a held run's journal). The 0.5 releases have
/// no journal and prune every buffer their session doesn't name; the
/// unreleased 0.6 builds before the review (1bb8787) read only a bare
/// array in `pending-buffers.json`, so they can't express a reopened
/// tab's promotion or a commit number. What is kept for them: whenever
/// pending ids exist, `pending-buffers.json` exists too, in this format,
/// which those builds read as damaged, so they scan and reopen every
/// buffer their session doesn't name. A held run that found no journal
/// writes there itself (unnumbered) rather than beside it. A closed tab
/// reopened since the commit can still stay closed in those builds.
public final class SessionStore: @unchecked Sendable {
    public internal(set) var directory: URL
    private let fm = FileManager.default
    private let lock = NSLock()

    /// Buffer ids the last committed (or launched) session names.
    private var committed = Set<UUID>()
    /// Buffer ids written (or being written) since: the journal, in order.
    private var pending: [UUID] = []
    /// Closed tabs the last commit lists, and those of them reopened
    /// since (journaled as `reopened`).
    private var committedClosed = Set<UUID>()
    private var pendingReopened: [UUID] = []
    /// Files the committed session names for its open tabs, by tab id.
    private var committedPaths: [UUID: String] = [:]
    /// Journaled paths of buffers written for another file than the
    /// committed one (`Journal.paths`), pending the next commit.
    private var pendingPaths: [UUID: String] = [:]
    /// The write under way for a new path (`Journal.unwritten`).
    private var unwritten: [UUID: Unwritten] = [:]
    /// Tests: stops after the journal is written, as a crash there does.
    var stopBeforeBuffer = false
    /// The number of the last commit (`session.json`'s `generation`, or
    /// above any journal launch found); the next commit is this + 1.
    private var committedGeneration = 0
    /// A commit was renamed into place without its folder flush
    /// (`PrivateDirectory.Unconfirmed`): the journal on disk is numbered
    /// for the commit before, so the commit now on disk may have spent it.
    /// Its ids and reopens stay pending here, but none is relied on as
    /// journaled: the next journal call (a write, a reopen) writes them
    /// all again, numbered above the uncertain commit, first.
    private var journalStale = false
    /// Buffers launch couldn't read: never pruned, saved in the session.
    private var held = Set<UUID>()
    /// Held closed tabs whose reopen is still owed (`Session.heldReopened`):
    /// saved in every commit while they stay held.
    private var heldReopen = Set<UUID>()
    /// Set when launch couldn't make the store safe to write (an unreadable
    /// session it couldn't keep a copy of, a folder it couldn't list):
    /// for the rest of the run `save` refuses to replace `session.json`,
    /// nothing is pruned or removed (`removeBuffer`), and the journal on
    /// disk is never replaced: it may be the only record of buffers launch
    /// couldn't account for. Buffers are still written, journaled in a
    /// file of this run's own (`heldJournalFile`), which the next launch
    /// reads beside the journal and the next commit removes.
    public private(set) var hold: String?
    /// This run's journal while `hold` is set.
    private lazy var heldJournalFile = directory.appendingPathComponent("\(Self.heldJournalPrefix)\(UUID().uuidString).json")
    static let heldJournalPrefix = "pending-buffers.held-"
    /// Held runs' journals launch read: adopted (named in
    /// `adoptedJournals`) and removed by the next commit.
    private var heldJournalsSeen: [URL] = []
    /// Held runs' journals adopted by a commit whose removal didn't
    /// happen: named again in each commit until they are gone.
    private var adoptedLeft = Set<String>()
    /// Launch found no journal at all (`lstat`: no such file). A held run
    /// then journals in the main journal itself, unnumbered (pending until
    /// a commit removes it): there is nothing there to keep, and an older
    /// build, which reads only that file, still sees every pending id.
    private var journalAbsentAtLaunch = false
    /// The newest write sequence (the caller's number for each buffer
    /// write it queues) that succeeded, per buffer. Kept here, on the
    /// serial writer, so a commit can tell a write an earlier snapshot
    /// queued has really landed (`BufferNeed.written`).
    private var writtenSequence: [UUID: Int] = [:]

    /// What a commit needs of a buffer it names (`save(_:requiring:)`).
    public enum BufferNeed: Equatable, Sendable {
        /// The write with this sequence number (or a later one) succeeded.
        case written(Int)
        /// It is on disk already (read back, or written earlier and verified).
        case onDisk
    }

    /// Check builds only (inert otherwise): every write fails, as on a
    /// full disk (`CEDRIC_TEST_SESSION_WRITE_FAIL`, the quitfail check).
    public var checkFailWrites = false
    /// Check builds only: every journal write fails, nothing else (the
    /// quitjournalfail check: a quit whose final save needs a journal entry).
    public var checkFailJournal = false
    /// Check builds only: every write's flush to disk fails (the bytes
    /// were written, the disk didn't confirm them; quitsyncfail).
    public var checkFailSync = false
    /// Check builds only: every folder flush fails (a new folder's entry,
    /// and a replaced file's rename: the rename is done, its flush isn't).
    public var checkFailFolderSync = false
    /// Check builds only: the folders flushed successfully, in order (a
    /// flush that failed, injected or not, isn't listed).
    public private(set) var checkSyncedFolders: [String] = []

    /// Every store file (buffers, the journals, session.json) is written
    /// durably (PrivateDirectory.writePrivateFile), on the session queue:
    /// a buffer and its journal entry are on the disk before the session
    /// naming them is written, and the session before the journal is
    /// removed or anything pruned.
    private func writeDurably(_ data: Data, to url: URL) throws {
        try PrivateDirectory.writePrivateFile(data, to: url, durable: true, failSync: checkFailSync,
                                              syncFolder: { [unowned self] in try self.syncFolder($0) })
    }
    /// Check builds only: runs just before a session is committed while
    /// journaled buffers or reopened tabs wait for it (crash-check kills
    /// the app there).
    public var checkBeforeCommit: (@Sendable () -> Void)?

    /// `durableFrom`: the outermost folder on the store's path whose entry
    /// first use flushes even if it was there already (default: the
    /// store's parent, Cedric, which the CLI token may have made first).
    public init(directory: URL, durableFrom: URL? = nil) {
        self.directory = directory
        self.durableFrom = durableFrom ?? directory.deletingLastPathComponent()
    }
    private let durableFrom: URL
    /// Folders on the store's path made here whose entry flush failed:
    /// flushed again before anything counts as written (`ensureDirectory`).
    private var unconfirmedFolders = Set<String>()

    /// ~/Library/Application Support/Cedric/Session (or `CEDRIC_SESSION_DIR`).
    public static func defaultDirectory(environment: [String: String] = DevEnvironment.values) -> URL {
        if let custom = environment["CEDRIC_SESSION_DIR"], !custom.isEmpty { return URL(fileURLWithPath: custom, isDirectory: true) }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support")
        return base.appendingPathComponent("Cedric/Session", isDirectory: true)
    }

    var sessionFile: URL { directory.appendingPathComponent("session.json") }
    var journalFile: URL { directory.appendingPathComponent("pending-buffers.json") }

    public func bufferURL(_ id: UUID) -> URL { directory.appendingPathComponent("\(id.uuidString).txt") }

    /// Owner-only (0700), like the Cedric folder it is in; checked once
    /// per store, not on every save.
    private var directoryReady = false
    private func ensureDirectory() throws {
        if directoryReady, fm.fileExists(atPath: directory.path) { return }
        // Every folder made for the store (Cedric, Session on first use),
        // and the store's own entry, flushed through its parent: a failed
        // flush fails the write, so quit never counts text as kept in a
        // folder whose path may not be on the disk.
        // A retry after a failed flush flushes again every folder from
        // `durableFrom` down, so it never acknowledges a write in a
        // folder whose own entry (or a parent's) isn't on the disk.
        try PrivateDirectory.make(directory, durableFrom: durableFrom, unconfirmed: &unconfirmedFolders,
                                  syncParent: { [unowned self] in try self.syncFolder($0) })
        // Unsaved tab text: recoverable state on this Mac, not backed up.
        PrivateDirectory.excludeFromBackup(directory)
        directoryReady = true
    }

    /// A folder's entries on the disk (`PrivateDirectory.syncFolder`), or
    /// the failure check builds inject (`checkFailFolderSync`).
    private func syncFolder(_ path: String) throws {
        if DevEnvironment.checksEnabled, checkFailFolderSync { throw CocoaError(.fileWriteUnknown) }
        try PrivateDirectory.syncFolder(path)
        if DevEnvironment.checksEnabled { checkSyncedFolders.append(path) }
    }

    private func injectedFailure() throws {
        if DevEnvironment.checksEnabled, checkFailWrites { throw CocoaError(.fileWriteOutOfSpace) }
    }

    /// The saved session, or nil if there is none or it can't be read.
    public func load() -> Session? {
        lock.lock(); defer { lock.unlock() }
        return loadUnlocked()
    }

    private func loadUnlocked() -> Session? { loadManifest()?.session }

    /// The session, its commit number (0: saved before commits were
    /// numbered; nil: a number no commit can have, so which journals are
    /// spent is unknown) and the held runs' journals it adopted.
    private func loadManifest() -> (session: Session, generation: Int?, adopted: Set<String>)? {
        guard let data = try? Data(contentsOf: sessionFile),
              let s = try? JSONDecoder().decode(Session.self, from: data),
              s.version <= Session.currentVersion else { return nil }
        let g = try? JSONDecoder().decode(Generation.self, from: data)
        let n = g?.generation ?? 0
        return (s, (0...Self.maxGeneration).contains(n) ? n : nil, Set(g?.adoptedJournals ?? []))
    }

    /// Commit numbers go up by one per commit: far below this. A number
    /// outside 0...this (a journal's: 1...this + 1, the one waiting for a
    /// commit after one numbered this) is damaged bookkeeping, never
    /// trusted, and never near overflow.
    ///
    /// Rollover: numbering stops at this + 1 (`nextGeneration`). Every
    /// commit after the one numbered this is numbered this + 1, which
    /// `loadManifest` reads as unknown (no journal counts as spent), and
    /// every journal after it is numbered this + 1 too (never this + 2,
    /// which would read as damaged). So past the end a leftover journal
    /// is applied once more, never skipped: conservative, never lossy.
    static let maxGeneration = 1 << 52

    /// The number after `n`, saturating at `maxGeneration + 1` (rollover).
    static func nextGeneration(_ n: Int) -> Int { min(n, maxGeneration) + 1 }

    /// `session.json`'s commit number and the held runs' journals the
    /// commit adopted (`adoptedJournals`), beside the session's own keys
    /// (older versions ignore them). Not part of `Session`: they are the
    /// store's bookkeeping, not what the user had open.
    private struct Generation: Codable {
        var generation: Int?
        var adoptedJournals: [String]?
    }
    private struct Manifest: Encodable {
        let session: Session
        let generation: Int
        let adopted: [String]
        func encode(to encoder: Encoder) throws {
            try session.encode(to: encoder)
            try Generation(generation: generation, adoptedJournals: adopted.isEmpty ? nil : adopted).encode(to: encoder)
        }
    }

    /// The journal: buffer ids written since commit `generation` - 1, in
    /// order. 0.6 before review wrote a bare array of ids (no number:
    /// always pending).
    struct Journal: Codable, Equatable {
        var generation: Int?
        var ids: [String]
        /// Closed tabs the commit lists that were reopened since.
        var reopened: [String]?
        /// Save As keeps a tab's id: the file a buffer was written for, when
        /// that differs from the one the committed session names for it
        /// (id to path). Replay retargets the tab, never the old file.
        var paths: [String: String]?
        /// Buffers whose write for a new path in `paths` had not begun: the
        /// file there then, and the path it was for. Still that file at the
        /// next launch: the app went before the write, so the buffer is the
        /// older draft and keeps the older path (hunt30-12).
        var unwritten: [String: Unwritten]?
    }

    /// The buffer file a journaled write is about to replace.
    struct Unwritten: Codable, Equatable {
        var inode: UInt64
        var seconds: Int
        var nanoseconds: Int
        /// The journaled path it was written for (nil: the committed session's).
        var path: String?

        init?(at url: URL, path: String?) {
            var st = stat()
            guard lstat(url.path, &st) == 0 else { return nil }
            inode = UInt64(st.st_ino)
            seconds = st.st_mtimespec.tv_sec
            nanoseconds = st.st_mtimespec.tv_nsec
            self.path = path
        }
    }

    /// What launch finds in the store (`loadForLaunch`).
    public enum LaunchLoad: Equatable, Sendable {
        /// No session and no unsaved text: a first launch.
        case none
        /// The session, with any journaled buffer it already names as a
        /// tab marked `hasBuffer`, and `recovered`: journaled buffers it
        /// doesn't name at all (written, then the app died before the
        /// session listing them was committed), oldest first. The caller
        /// opens those as tabs; else the next save's prune deletes them.
        case session(Session, recovered: [UUID])
        /// No session to restore, but unsaved text in the store that no
        /// session now refers to: the session file couldn't be read
        /// (truncated, not JSON, from a newer version) and was moved aside
        /// to `setAside` (nil: there was none, or it couldn't be moved or
        /// copied: then `hold` is set), or the app died between writing
        /// its first buffers and the session that lists them. `buffers`:
        /// those buffers' tab ids, oldest first. The caller opens them as
        /// tabs; else the next save's prune deletes them.
        case recover(setAside: URL?, buffers: [UUID])
    }

    /// The saved session for launch. Unlike `load()`, a session file that
    /// can't be read is never left for the next save to overwrite, and
    /// its unsaved text is never left for the prune to delete: the file
    /// is renamed `session.unreadable-<date>.json` (kept, beside the
    /// buffers; copied there if it can't be moved) and the buffers are
    /// returned for the caller to reopen. When neither works, or the
    /// folder can't be listed, `hold` says why and the store neither
    /// replaces the session file nor prunes until the next launch.
    public func loadForLaunch(now: Date = Date()) -> LaunchLoad {
        lock.lock(); defer { lock.unlock() }
        var journal = readJournal(journalFile)
        var st = stat()
        journalAbsentAtLaunch = lstat(journalFile.path, &st) != 0 && errno == ENOENT
        committedGeneration = max(0, (journal.generation ?? 0) - 1)
        // Journals of runs that were held (heldJournalFile): listed, so a
        // folder that can't be listed holds this run too.
        do {
            heldJournalsSeen = try heldJournalFiles()
        } catch {
            hold = "the session folder couldn’t be listed: \(error.localizedDescription)"
        }
        let heldJournals = heldJournalsSeen.map(readJournal)
        // Before it is read, and long before the next save replaces it.
        let savedAt = DiskStamp.of(sessionFile)?.modified
        for j in heldJournals { committedGeneration = max(committedGeneration, (j.generation ?? 0) - 1) }
        if let (read, generation, adopted) = loadManifest() {
            let s = Self.notingKnownTimes(read, savedAt: savedAt, now: now)
            // An impossible number: no journal counts as spent, and the
            // next commit is numbered from the journals (a journal at or
            // above it is applied once more, then removed by it).
            if let generation { committedGeneration = max(committedGeneration, generation) }
            // Spent: the commit it waited for is in session.json already.
            if let g = journal.generation, let generation, g <= generation, !journal.damaged { journal = ([], [], g, false, [:]) }
            pending = journal.ids
            pendingReopened = journal.reopened
            committedPaths = Self.paths(of: s)
            var journaledPaths = journal.paths
            committed = s.bufferIDs
            committedClosed = Set((s.closedTabs ?? []).map(\.id))
            held = Set(s.heldBuffers ?? [])
            var candidates = journal.ids
            var reopened = Set(journal.reopened)
            // Reopens of held tabs an earlier launch couldn't apply: owed
            // whatever the journal says (a commit since may have cleared it).
            let owed = Set(s.heldReopened ?? [])
            var damaged = journal.damaged
            // A held run's journal is applied whatever its number: that run
            // couldn't read the commit it would have waited for, so its
            // number proves nothing. Only a commit that names it as
            // adopted (made by a launch that applied it) spends it.
            for (url, j) in zip(heldJournalsSeen, heldJournals) where !adopted.contains(url.lastPathComponent) {
                damaged = damaged || j.damaged
                candidates += j.ids.filter { !candidates.contains($0) }
                reopened.formUnion(j.reopened)
                for (k, v) in j.paths where journaledPaths[k] == nil { journaledPaths[k] = v }
            }
            // A journal that can't be read: every buffer the session
            // doesn't name could be one it listed, and every closed tab
            // with a buffer could have been reopened. Bringing back one
            // that was let go beats deleting one that wasn't.
            if damaged {
                do { candidates = try bufferFiles() } catch { hold = "the session folder couldn’t be listed: \(error.localizedDescription)" }
                reopened = Set(candidates)
            } else if s.lostTabs {
                // A tab record that can't be read: its unsaved text, if it
                // has any, is a buffer the session doesn't name. Opened as
                // an untitled tab, never left for the prune.
                let named = s.bufferIDs.union(candidates)
                do { candidates += try bufferFiles().filter { !named.contains($0) } } catch { hold = "the session folder couldn’t be listed: \(error.localizedDescription)" }
            }
            reopened.formUnion(owed)
            // What launch replays is what the journal says from now on: a
            // journal written before the next commit (a new tab's first
            // text) carries every id and reopen this launch found, from a
            // scan or a held run's journal too, so a second crash brings
            // back the same buffers and reopens the same closed tabs.
            pending = candidates
            pendingPaths = journaledPaths
            pendingReopened = reopened.filter(committedClosed.contains).sorted { $0.uuidString < $1.uuidString }
            let r = Self.applyJournal(s, journal: candidates, reopened: reopened, paths: journaledPaths,
                                      bufferReadable: { [self] in if case .text = readBufferResult($0) { true } else { false } }) {
                // lstat (bufferExists): a dangling link in a buffer's place
                // is there, so it is held by the reader, not skipped here and
                // then pruned.
                bufferExists($0)
            }
            held = Set(r.session.heldBuffers ?? [])
            // A reopen of a held tab that stays held and closed (its buffer
            // still unreadable): recorded in the session from now on, so a
            // commit that clears the journal doesn't lose it.
            let closedNow = Set((r.session.closedTabs ?? []).map(\.id))
            heldReopen = reopened.filter { held.contains($0) && closedNow.contains($0) }
            var out = r.session
            out.heldReopened = heldReopen.isEmpty ? nil : heldReopen.sorted { $0.uuidString < $1.uuidString }
            return .session(out, recovered: r.recovered)
        }
        pending = journal.ids
        let listed: [UUID]
        do {
            listed = try bufferFiles()
        } catch {
            // Which buffers are here is unknown: keep the session file
            // where it is and every buffer, and write neither over.
            hold = "the session folder couldn’t be listed: \(error.localizedDescription)"
            return .recover(setAside: nil, buffers: [])
        }
        var aside: URL?
        if fm.fileExists(atPath: sessionFile.path) {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = TimeZone(identifier: "UTC")
            f.dateFormat = "yyyyMMdd-HHmmss"
            let stem = "session.unreadable-\(f.string(from: now))"
            var failure: Error?
            for n in 1...100 {
                let url = directory.appendingPathComponent(n == 1 ? "\(stem).json" : "\(stem)-\(n).json")
                if fm.fileExists(atPath: url.path) { continue }
                do {
                    try fm.moveItem(at: sessionFile, to: url)
                    aside = url
                } catch {
                    // Not movable (a locked file): a copy keeps it as well.
                    do { try fm.copyItem(at: sessionFile, to: url); aside = url } catch let e { failure = e }
                }
                break
            }
            if aside == nil {
                hold = "the unreadable session file couldn’t be kept aside"
                    + (failure.map { ": \($0.localizedDescription)" } ?? "")
            }
        }
        guard aside != nil || hold != nil || !listed.isEmpty else { return .none }
        return .recover(setAside: aside, buffers: listed)
    }

    /// `session` with `fileKnownAt` filled in for the tabs whose stamp has
    /// no change time (a session saved before 0.7.5): clean ones too, as the
    /// journal may hold a first edit. With no usable time the change time
    /// is `unknown` from now on: a time still to come (a clock that was
    /// wrong) must not become usable later.
    static func notingKnownTimes(_ session: Session, savedAt: Date?, now: Date) -> Session {
        func note(_ t: inout SessionTab) {
            guard t.fileModified != nil, t.fileChangeTime == nil else { return }
            t.fileKnownAt = t.fileKnownAt ?? t.closed ?? savedAt
            if t.fileKnownAt.map({ $0 <= now }) != true { t.fileChangeTime = .unknown }
        }
        var s = session
        for w in s.windows.indices { for t in s.windows[w].tabs.indices { note(&s.windows[w].tabs[t]) } }
        for t in (s.closedTabs ?? []).indices { note(&s.closedTabs![t]) }
        return s
    }

    /// `session` with the journaled ids in `journal` (whose buffer files
    /// exist) put back: an open tab gets `hasBuffer`; a closed tab
    /// reopened since (in `reopened`, or without a buffer of its own:
    /// reopened and edited) opens again, in a window of its own, with no
    /// closing date left to expire; any other id is returned in
    /// `recovered`. Ids only in `reopened` count as journaled.
    ///
    /// A held buffer (one an earlier launch couldn't read) is left alone,
    /// unless it was reopened since (⇧⌘T read it, and journaled that) and
    /// `bufferReadable` says it can be read now: then the reopen counts as
    /// for any other tab, and it is no longer held. Else its closed entry,
    /// under its old closing date, could expire it with that text.
    public static func applyJournal(_ session: Session, journal: [UUID], reopened: Set<UUID> = [],
                                    paths: [UUID: String] = [:], bufferReadable: (UUID) -> Bool = { _ in false }, bufferExists: (UUID) -> Bool)
        -> (session: Session, recovered: [UUID]) {
        var s = session
        var recovered: [UUID] = []
        var reopenedTabs: [SessionTab] = []
        var held = Set(s.heldBuffers ?? [])
        var seen = Set<UUID>()
        let order = journal + reopened.sorted { $0.uuidString < $1.uuidString }.filter { !journal.contains($0) }
        for id in order where seen.insert(id).inserted && bufferExists(id) {
            if held.contains(id) {
                guard reopened.contains(id), bufferReadable(id) else { continue }
                held.remove(id)
                s.heldBuffers = held.isEmpty ? nil : s.heldBuffers?.filter { $0 != id }
            }
            if let w = s.windows.firstIndex(where: { $0.tabs.contains { $0.id == id } }),
               let t = s.windows[w].tabs.firstIndex(where: { $0.id == id }) {
                s.windows[w].tabs[t].hasBuffer = true
                // Save As kept the id: the buffer is the copy's text, so the
                // tab follows it to the copy (never the original file). The
                // stamps were the original's.
                if let p = paths[id], let old = s.windows[w].tabs[t].path, old != p {
                    s.windows[w].tabs[t].path = p.isEmpty ? nil : p
                    s.windows[w].tabs[t].fileModified = nil
                    s.windows[w].tabs[t].fileSize = nil
                    s.windows[w].tabs[t].fileID = nil
                    s.windows[w].tabs[t].fileChangeTime = nil
                    s.windows[w].tabs[t].fileDigest = nil
                }
                continue
            }
            if let c = s.closedTabs?.firstIndex(where: { $0.id == id }) {
                guard s.closedTabs?[c].hasBuffer == false || reopened.contains(id), var tab = s.closedTabs?.remove(at: c) else { continue }
                tab.hasBuffer = true
                tab.closed = nil
                reopenedTabs.append(Self.followingSaveAs(tab, journaledPath: paths[id]))
                continue
            }
            recovered.append(id)
        }
        if s.closedTabs?.isEmpty == true { s.closedTabs = nil }
        if !reopenedTabs.isEmpty { s.windows.append(SessionWindow(tabs: reopenedTabs)) }
        return (s, recovered)
    }

    /// The journal's ids, reopened closed tabs and commit number;
    /// `damaged` if the file is there but can't be read, or names
    /// something that isn't an id (then which buffers it listed is
    /// unknown: the caller scans).
    private func readJournal(_ url: URL) -> (ids: [UUID], reopened: [UUID], generation: Int?, damaged: Bool, paths: [UUID: String]) {
        guard fm.fileExists(atPath: url.path) else { return ([], [], nil, false, [:]) }
        guard let data = try? Data(contentsOf: url) else { return ([], [], nil, true, [:]) }
        let j: Journal
        if let object = try? JSONDecoder().decode(Journal.self, from: data) {
            j = object
        } else if let legacy = try? JSONDecoder().decode([String].self, from: data) {
            j = Journal(generation: nil, ids: legacy)
        } else {
            return ([], [], nil, true, [:])
        }
        // A number no commit waits for (0, negative, past maxGeneration + 1):
        // which commit it waited for is unknown, as for an unreadable one.
        if let g = j.generation, !(1...Self.maxGeneration + 1).contains(g) { return ([], [], nil, true, [:]) }
        let ids = j.ids.compactMap(UUID.init(uuidString:))
        let reopened = (j.reopened ?? []).compactMap(UUID.init(uuidString:))
        guard ids.count == j.ids.count, reopened.count == (j.reopened ?? []).count else { return ([], [], j.generation, true, [:]) }
        var paths: [UUID: String] = [:]
        for (k, v) in j.paths ?? [:] { if let u = UUID(uuidString: k) { paths[u] = v } }
        for (k, v) in j.unwritten ?? [:] {
            if let u = UUID(uuidString: k), Unwritten(at: bufferURL(u), path: v.path) == v { paths[u] = v.path }
        }
        return (ids, reopened, j.generation, false, paths)
    }

    /// A closed entry the journal brings back as a tab: the buffer is the
    /// text of the file the journal names (a Save As since the entry was
    /// made), so the tab follows it, never the entry's older file. The
    /// stamps were that older file's.
    static func followingSaveAs(_ tab: SessionTab, journaledPath: String?) -> SessionTab {
        guard let p = journaledPath, let old = tab.path, old != p else { return tab }
        var t = tab
        t.path = p.isEmpty ? nil : p
        t.fileModified = nil
        t.fileSize = nil
        t.fileID = nil
        t.fileChangeTime = nil
        t.fileDigest = nil
        return t
    }

    /// Where each tab, open or closed, was when the session was committed:
    /// a journaled path that differs from it is a Save As since.
    private static func paths(of s: Session) -> [UUID: String] {
        var out: [UUID: String] = [:]
        for t in s.allTabs + (s.closedTabs ?? []) { if let p = t.path { out[t.id] = p } }
        return out
    }

    private func encodeJournal(_ ids: [UUID], reopened: [UUID], paths: [UUID: String], numbered: Bool = true) throws -> Data {
        var named: [String: String] = [:]
        for (k, v) in paths { named[k.uuidString] = v }
        var waiting: [String: Unwritten] = [:]
        for (k, v) in unwritten { waiting[k.uuidString] = v }
        return try JSONEncoder().encode(Journal(generation: numbered ? Self.nextGeneration(committedGeneration) : nil, ids: ids.map(\.uuidString),
                                         reopened: reopened.isEmpty ? nil : reopened.map(\.uuidString),
                                         paths: named.isEmpty ? nil : named, unwritten: waiting.isEmpty ? nil : waiting))
    }

    /// Held runs' journals in the store, by name. Throws if the folder is
    /// there but can't be listed (none at all: none).
    private func heldJournalFiles() throws -> [URL] {
        do {
            return try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent.hasPrefix(Self.heldJournalPrefix) && $0.pathExtension == "json" }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
        } catch let e as CocoaError where e.code == .fileReadNoSuchFile {
            return []
        }
    }

    /// The buffer files in the store, oldest first. Throws if the folder
    /// is there but can't be listed (none at all: no buffers).
    private func bufferFiles() throws -> [UUID] {
        let files: [URL]
        do {
            files = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])
        } catch let e as CocoaError where e.code == .fileReadNoSuchFile {
            return []
        }
        let found: [(UUID, Date)] = files.compactMap { f in
            guard f.pathExtension == "txt", let id = UUID(uuidString: f.deletingPathExtension().lastPathComponent) else { return nil }
            let date = (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            return (id, date)
        }
        return found.sorted { $0.1 != $1.1 ? $0.1 < $1.1 : $0.0.uuidString < $1.0.uuidString }.map(\.0)
    }

    /// Commits `session` (with the held buffers): then the journal is
    /// cleared. Throws, writing nothing, while `hold` is set, and unless
    /// every buffer in `needs` is there as needed (a write it depends on
    /// failed or hasn't landed: the older commit and the journal stay,
    /// and the caller prunes nothing).
    public func save(_ session: Session, requiring needs: [UUID: BufferNeed] = [:]) throws {
        lock.lock(); defer { lock.unlock() }
        if let hold { throw SessionStoreError.held(hold) }
        let missing = needs.filter { id, need in
            if held.contains(id) { return false }
            var st = stat()
            guard lstat(bufferURL(id).path, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { return true }
            // A regular file this user can't read is no copy of the text
            // either: the caller holds it (never pruned, never expired).
            if access(bufferURL(id).path, R_OK) != 0 { return true }
            if case .written(let seq) = need { return (writtenSequence[id] ?? Int.min) < seq }
            return false
        }.keys.sorted { $0.uuidString < $1.uuidString }
        guard missing.isEmpty else { throw SessionStoreError.buffersMissing(missing) }
        try ensureDirectory()
        try injectedFailure()
        var s = session
        s.heldBuffers = held.isEmpty ? nil : held.sorted { $0.uuidString < $1.uuidString }
        let owed = heldReopen.intersection(held)
        s.heldReopened = owed.isEmpty ? nil : owed.sorted { $0.uuidString < $1.uuidString }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if DevEnvironment.checksEnabled, !pending.isEmpty || !pendingReopened.isEmpty, let hook = checkBeforeCommit { hook() }
        let generation = Self.nextGeneration(committedGeneration)
        // The held runs' journals launch applied: this commit names what
        // they listed (or let it go), so it says it adopted them.
        let adopting = adoptedLeft.union(heldJournalsSeen.map(\.lastPathComponent)).sorted()
        do {
            try writeDurably(enc.encode(Manifest(session: s, generation: generation, adopted: adopting)), to: sessionFile)
        } catch let e as PrivateDirectory.Unconfirmed {
            // Renamed into place, not confirmed on the disk: session.json
            // is this commit now and may be the one before after a power
            // loss. Either way the next journal must outrank it, so it
            // counts as committed for numbering (a journal numbered above
            // the commit on disk is always applied). For the rest, what
            // either commit could be: a buffer counts as named only if
            // both name it, a tab as closed if either lists it. The
            // journal stays (it may still be needed), and nothing is pruned.
            committedGeneration = generation
            // Either commit could be on the disk: only a path both name stays known.
            let now = Self.paths(of: s)
            committedPaths = committedPaths.filter { now[$0.key] == $0.value }
            committed.formIntersection(s.bufferIDs)
            committedClosed.formUnion((s.closedTabs ?? []).map(\.id))
            journalStale = true
            throw e
        }
        committedGeneration = generation
        committedPaths = Self.paths(of: s)
        pendingPaths = [:]
        committed = s.bufferIDs
        committedClosed = Set((s.closedTabs ?? []).map(\.id))
        journalStale = false
        // Every buffer written before this session's snapshot is named in
        // it or was let go (writes are serialized with saves). If the app
        // dies before this, or it fails, the journal is spent anyway: it
        // waited for this commit.
        if !pending.isEmpty || !pendingReopened.isEmpty || fm.fileExists(atPath: journalFile.path) {
            pending = []
            pendingReopened = []
            pendingPaths = [:]
            try? fm.removeItem(at: journalFile)
        }
        // Held runs' journals: adopted by this commit, so they can go. One
        // that stays (removing it failed) is named again by the next.
        for url in heldJournalsSeen { try? fm.removeItem(at: url) }
        heldJournalsSeen = []
        adoptedLeft = Set(adopting.filter { name in
            var st = stat()
            return lstat(directory.appendingPathComponent(name).path, &st) == 0 || errno != ENOENT
        })
    }

    /// Closing a tab (File › Reopen Closed Tab): its unsaved text, journaled
    /// with the file the tab is on now (`filePath`, nil for an untitled tab),
    /// so recovery after a failed commit attaches it to that file, never to
    /// the one the committed session still names (a Save As since).
    public func writeClosingBuffer(_ id: UUID, text: String, filePath: String?) throws {
        try writeBuffer(id, text: text, open: true, path: filePath)
    }

    /// A closed tab's text kept in memory since its close couldn't write it,
    /// journaled with the file the closed tab is on, as `writeClosingBuffer`
    /// is: after a Save As, the last committed session may still have the tab
    /// open on the file it was copied from.
    public func writeClosedBuffer(_ tab: SessionTab, text: String, sequence: Int) throws {
        try writeBuffer(tab.id, text: text, open: false, sequence: sequence, path: tab.path)
    }

    /// Writes tab `id`'s unsaved text. `open`: the tab is open (false: a
    /// closed tab's text kept in memory since its close couldn't write it).
    /// `sequence`: the caller's number for this write, noted once it has
    /// succeeded (`BufferNeed.written`).
    public func writeBuffer(_ id: UUID, text: String, open: Bool = true, sequence: Int? = nil, path: String? = nil) throws {
        lock.lock(); defer { lock.unlock() }
        try ensureDirectory()
        try injectedFailure()
        // Journaled before the buffer exists, so a buffer is never on
        // disk unnamed by both the session and the journal, nor written
        // for a reopened tab the session still lists as closed.
        let priorPath = pendingPaths[id]
        defer { unwritten[id] = nil }
        try journal(id, reopened: open, path: path, writesBuffer: true)
        if stopBeforeBuffer { throw CocoaError(.fileWriteUnknown) }
        do {
            try writeDurably(Data(text.utf8), to: bufferURL(id))
        } catch {
            // The text never reached the buffer: the journal must not name
            // this path for whatever buffer is there still (astra-588).
            unwritten[id] = nil
            unjournalPath(id, restoring: priorPath)
            throw error
        }
        if let sequence { writtenSequence[id] = max(writtenSequence[id] ?? Int.min, sequence) }
    }

    /// File › Reopen Closed Tab brought `id` back: journaled at once, so
    /// it reopens after a crash even if nothing is written for it before
    /// the next commit (its closing date could expire it meanwhile).
    /// `detached`: the draft came back untitled because its file is open in
    /// another tab; the journal says so (an empty path), so a replay never
    /// points two tabs at one file (astra-594).
    public func noteReopened(_ id: UUID, detached: Bool = false) throws {
        lock.lock(); defer { lock.unlock() }
        guard committedClosed.contains(id), journalStale || !pendingReopened.contains(id) else { return }
        try ensureDirectory()
        try injectedFailure()
        try journal(id, reopened: true, path: detached ? "" : nil)
    }

    /// Puts `id`'s journaled path back to `prior` after a write the journal
    /// was written for failed. If this write fails too, the next write of
    /// any tab puts it right (astra-615).
    private func unjournalPath(_ id: UUID, restoring prior: String?) {
        guard pendingPaths[id] != prior else { return }
        var paths = pendingPaths
        paths[id] = prior
        let main = hold == nil || journalAbsentAtLaunch
        pendingPaths = paths
        guard !failUnjournal, let data = try? encodeJournal(pending, reopened: pendingReopened, paths: paths, numbered: hold == nil),
              (try? writeDurably(data, to: main ? journalFile : heldJournalFile)) != nil else { journalStale = true; return }
    }
    /// Tests: the write in `unjournalPath` fails.
    var failUnjournal = false

    private func journal(_ id: UUID, reopened: Bool, path: String?, writesBuffer: Bool = false) throws {
        let fresh = !committed.contains(id) && !pending.contains(id)
        let reopening = reopened && committedClosed.contains(id) && !pendingReopened.contains(id)
        // After an unconfirmed commit, nothing pending counts as journaled
        // until the journal is written again above it (`journalStale`).
        // Save As gave the tab another file: the text now written is that
        // file's, whatever the committed session says this id is.
        var pathChanged = false
        if let path, let known = pendingPaths[id] ?? committedPaths[id], known != path { pathChanged = true }
        guard fresh || reopening || journalStale || pathChanged else { return }
        let ids = (fresh || pathChanged) && !pending.contains(id) ? pending + [id] : pending, again = reopening ? pendingReopened + [id] : pendingReopened
        // Held: never over the journal launch found (it may be all that
        // says which buffers are pending), but beside it. With none found,
        // in the main journal, unnumbered (`journalAbsentAtLaunch`).
        let main = hold == nil || journalAbsentAtLaunch
        if DevEnvironment.checksEnabled, checkFailJournal { throw CocoaError(.fileWriteNoPermission) }
        let paths = pathChanged ? pendingPaths.merging([id: path ?? ""]) { $1 } : pendingPaths
        if pathChanged, writesBuffer { unwritten[id] = Unwritten(at: bufferURL(id), path: pendingPaths[id]) }
        try writeDurably(encodeJournal(ids, reopened: again, paths: paths, numbered: hold == nil), to: main ? journalFile : heldJournalFile)
        pending = ids
        pendingPaths = paths
        pendingReopened = again
        journalStale = false
    }

    /// What reading a buffer found.
    public enum BufferRead: Equatable, Sendable {
        case text(String)
        /// No such file.
        case missing
        /// It is there but couldn't be read: keep it (`holdBuffer`).
        case unreadable(String)
    }

    /// Reads only a regular file, never following a link, opened without
    /// blocking (O_NONBLOCK): a FIFO, a device or a folder in a buffer's
    /// place is unreadable, never waited on, so this is safe on the main
    /// thread (⇧⌘T, a save's completion).
    public func readBufferResult(_ id: UUID) -> BufferRead {
        let path = bufferURL(id).path
        var st = stat()
        guard lstat(path, &st) == 0 else {
            return errno == ENOENT ? .missing : .unreadable(String(cString: strerror(errno)))
        }
        guard st.st_mode & S_IFMT == S_IFREG else { return .unreadable("not a regular file") }
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return errno == ENOENT ? .missing : .unreadable(String(cString: strerror(errno))) }
        var fst = stat()
        guard fstat(fd, &fst) == 0, fst.st_mode & S_IFMT == S_IFREG else {
            close(fd)
            return .unreadable("not a regular file")
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            let data = try handle.readToEnd() ?? Data()
            let text = String(decoding: data, as: UTF8.self)
            // Damaged: shown with replacement characters, the next save would
            // write those over the bytes that are left (hunt30-13).
            guard text.utf8.elementsEqual(data) else { return .unreadable(String(localized: "it is damaged")) }
            return .text(text)
        } catch {
            return .unreadable(error.localizedDescription)
        }
    }

    /// Whether a buffer file is there at all (lstat only: never opens it).
    public func bufferExists(_ id: UUID) -> Bool {
        var st = stat()
        return lstat(bufferURL(id).path, &st) == 0 || errno != ENOENT
    }

    public func readBuffer(_ id: UUID) -> String? {
        if case .text(let t) = readBufferResult(id) { return t }
        return nil
    }

    /// Keeps a buffer that couldn't be read: never pruned, named in every
    /// session saved from now on, tried again at the next launch.
    public func holdBuffer(_ id: UUID) {
        lock.lock(); defer { lock.unlock() }
        held.insert(id)
    }

    /// Why `holdNeededBuffer` held a buffer.
    public enum HeldBecause: Equatable, Sendable {
        /// Not there right now: a sync or restore may be moving it aside.
        case missing
        /// There, but not a regular file or not readable.
        case unusable
    }

    /// A closed tab's buffer a commit needed (`buffersMissing`), with no
    /// copy of its text in memory: held whatever the reason, missing
    /// included. Let go on one miss, its entry would stop claiming it and
    /// the first prune after it is back (a sync or restore putting it
    /// back) would delete its text. Held, the commit goes ahead without
    /// it, the entry keeps `hasBuffer`, and launch tries it again
    /// (`retryHeldBuffers`). Nil if it was held already (said once).
    public func holdNeededBuffer(_ id: UUID) -> HeldBecause? {
        let because: HeldBecause = bufferExists(id) ? .unusable : .missing
        lock.lock(); defer { lock.unlock() }
        return held.insert(id).inserted ? because : nil
    }

    /// Launch's read of a restored tab's buffer: one that isn't there
    /// right now, or can't be read, is held (never pruned, tried again
    /// next launch), never skipped: else the session committed without
    /// the tab no longer names it, and the first prune after a sync or
    /// restore puts it back deletes its text.
    public func readBufferHoldingMissing(_ id: UUID) -> BufferRead {
        let r = readBufferResult(id)
        if case .text = r { return r }
        holdBuffer(id)
        return r
    }

    /// A held buffer was read after all (or has gone): an ordinary one again.
    public func releaseBuffer(_ id: UUID) {
        lock.lock(); defer { lock.unlock() }
        held.remove(id)
        heldReopen.remove(id)
    }

    /// Launch's second try at the buffers `loadForLaunch` left held, on the
    /// session it returned. One read now that is a closed tab whose reopen
    /// is owed (`Session.heldReopened`) opens again, in a window of its own
    /// with no closing date, as a reopen `loadForLaunch` could read does:
    /// its reopen is never let go with the tab still closed (a later commit
    /// would list it closed, unprotected, under the old date that expires
    /// it). One read now that no tab lists is returned in `recovered`; one
    /// that still can't be read, or isn't there at all, in `unreadable`
    /// (the caller says so; it stays held, and an owed reopen stays owed,
    /// until the tab is recovered or the user lets it go).
    public struct HeldRetry {
        public var session: Session
        public var recovered: [UUID]
        public var unreadable: [(id: UUID, why: String)]
    }

    public func retryHeldBuffers(_ session: Session) -> HeldRetry {
        var s = session
        var recovered: [UUID] = []
        var unreadable: [(id: UUID, why: String)] = []
        var promoted: [SessionTab] = []
        let owed = Set(s.heldReopened ?? [])
        for id in s.heldBuffers ?? [] {
            switch readBufferResult(id) {
            case .text:
                if let c = s.closedTabs?.firstIndex(where: { $0.id == id }) {
                    if owed.contains(id), var tab = s.closedTabs?.remove(at: c) {
                        tab.hasBuffer = true
                        tab.closed = nil
                        promoted.append(tab)
                    }
                } else if !s.windows.contains(where: { $0.tabs.contains { $0.id == id } }) {
                    recovered.append(id)
                }
                releaseBuffer(id)
            // Not there now (a sync or restore may be replacing it): it
            // stays held, and an owed reopen owed, as for an unreadable
            // one. Let go here, the buffer could be back before launch's
            // expiry or a later prune and be deleted with its text.
            case .missing: unreadable.append((id, "it isn’t there right now"))
            case .unreadable(let why): unreadable.append((id, why))
            }
        }
        let still = heldBuffers, stillOwed = heldReopened
        s.heldBuffers = s.heldBuffers?.filter(still.contains)
        if s.heldBuffers?.isEmpty == true { s.heldBuffers = nil }
        s.heldReopened = s.heldReopened?.filter(stillOwed.contains)
        if s.heldReopened?.isEmpty == true { s.heldReopened = nil }
        if s.closedTabs?.isEmpty == true { s.closedTabs = nil }
        if !promoted.isEmpty { s.windows.append(SessionWindow(tabs: promoted)) }
        return HeldRetry(session: s, recovered: recovered, unreadable: unreadable)
    }

    /// Held closed tabs whose reopen is still owed (`Session.heldReopened`):
    /// their closed entries must not expire or be dropped.
    public var heldReopened: Set<UUID> {
        lock.lock(); defer { lock.unlock() }
        return heldReopen.intersection(held)
    }

    public var heldBuffers: Set<UUID> {
        lock.lock(); defer { lock.unlock() }
        return held
    }

    /// Deletes a buffer the app let go (its tab saved, discarded, or a
    /// closed tab expired). Never a held one, and nothing while `hold` is
    /// set: launch couldn't tell which buffers are pending then.
    public func removeBuffer(_ id: UUID) {
        lock.lock(); defer { lock.unlock() }
        guard hold == nil, !held.contains(id) else { return }
        try? fm.removeItem(at: bufferURL(id))
    }

    /// Deletes buffer files no tab refers to (called right after a
    /// commit). Never held ones, and nothing at all while `hold` is set.
    public func pruneBuffers(keeping ids: Set<UUID>) {
        lock.lock(); defer { lock.unlock() }
        guard hold == nil else { return }
        let keep = ids.union(held)
        guard let files = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
        for f in files where f.pathExtension == "txt" {
            if let id = UUID(uuidString: f.deletingPathExtension().lastPathComponent), !keep.contains(id) {
                try? fm.removeItem(at: f)
            }
        }
    }
}

public enum SessionStoreError: Error, LocalizedError, Equatable {
    /// `SessionStore.hold`: the session isn't written this run.
    case held(String)
    /// A commit's buffers that aren't on disk as it needs (`save(_:requiring:)`).
    case buffersMissing([UUID])

    public var errorDescription: String? {
        switch self {
        case .held(let why): return "Owlink isn’t saving its session this run: \(why)."
        case .buffersMissing(let ids): return "\(ids.count) unsaved text(s) aren’t on disk yet, so the session wasn’t updated."
        }
    }
}

/// The closed-tabs list behind File › Reopen Closed Tab.
public enum ClosedTabs {
    /// How many closed tabs are remembered.
    public static let limit = 50
    /// Closed tabs with unsaved text: at most this many (the oldest go
    /// first) and for at most `keepDays` days after closing.
    public static let unsavedLimit = 100
    public static let keepDays = 30

    /// The buffer files the session save must keep for closed tabs: every closed
    /// tab that still holds unsaved text. AppDelegate.saveSession passes this
    /// (with the open tabs' ids) to `SessionStore.pruneBuffers(keeping:)`, which
    /// deletes every other buffer (astra-243).
    public static func bufferIDsToKeep(_ closed: [SessionTab]) -> Set<UUID> {
        Set(closed.filter(\.hasBuffer).map(\.id))
    }

    /// A rename or move in the sidebar: closed tabs of those files reopen
    /// at the new place, as the open ones follow it (not whatever takes the
    /// old name later).
    public static func follow(_ list: inout [SessionTab], from old: URL, to new: URL, directory: Bool) {
        for i in list.indices {
            guard let path = list[i].path,
                  let moved = FolderActions.movedURL(URL(fileURLWithPath: path), from: old, to: new, directory: directory) else { continue }
            list[i].path = moved.path
        }
    }

    /// `list` without the tabs closed more than `keepDays` before `now`
    /// (and their unsaved text, which the caller deletes). A tab with no
    /// closing date (saved by 0.2.0 or older) gets `now`, so it goes
    /// `keepDays` after this version first sees it. A tab in `keeping` (a
    /// held tab whose reopen is owed, `Session.heldReopened`) never goes.
    public static func expire(_ list: [SessionTab], now: Date = Date(), keeping: Set<UUID> = []) -> (list: [SessionTab], dropped: [SessionTab]) {
        var kept: [SessionTab] = []
        var dropped: [SessionTab] = []
        for var t in list {
            let closed = t.closed ?? now
            if now.timeIntervalSince(closed) > Double(keepDays) * 86_400, !keeping.contains(t.id) { dropped.append(t); continue }
            t.closed = closed
            kept.append(t)
        }
        return (kept, dropped)
    }

    /// `tab` pushed on `list` (newest last). Past `limit`, the oldest tabs
    /// without unsaved text go. A tab with unsaved text is never dropped
    /// (its buffer would be deleted, and that text is nowhere else): when
    /// they alone pass the limit, the list grows past it. Returns the new
    /// list and what was dropped (whose buffers the caller deletes).
    /// Tabs in `keeping` (`expire`) are never dropped, by date or count,
    /// and don't count toward `unsavedLimit`; nor is `tab` ever dropped.
    public static func push(_ tab: SessionTab, onto list: [SessionTab], limit: Int = ClosedTabs.limit, keeping: Set<UUID> = [])
        -> (list: [SessionTab], dropped: [SessionTab]) {
        push(tab, onto: list, limit: limit, now: Date(), keeping: keeping)
    }

    public static func push(_ tab: SessionTab, onto list: [SessionTab], limit: Int = ClosedTabs.limit, unsavedLimit: Int = ClosedTabs.unsavedLimit,
                            now: Date, keeping: Set<UUID> = []) -> (list: [SessionTab], dropped: [SessionTab]) {
        // Reopening and closing the same tab again: one entry.
        // Tabs past `keepDays` go now too, as at launch, so a session that
        // runs for weeks doesn't keep them until the next launch.
        let fresh = expire(list.filter { $0.id != tab.id }, now: now, keeping: keeping)
        var out = fresh.list
        var tab = tab
        tab.closed = now
        out.append(tab)
        var dropped: [SessionTab] = fresh.dropped
        // The tab being closed is never dropped (its text would go with
        // it, the moment it was kept).
        while out.count > max(1, limit), let i = out.firstIndex(where: { !$0.holdsUnsavedText && $0.id != tab.id }) {
            dropped.append(out.remove(at: i))
        }
        // Unsaved text is kept, but not without end: past `unsavedLimit`
        // the oldest goes (and then `keepDays`, see `expire`). Only
        // ordinary entries count: one in `keeping` is never dropped, so
        // counting it would only make room for fewer of the others (and,
        // with `unsavedLimit` of them, none: not even this one).
        var unsaved = out.filter { $0.holdsUnsavedText && !keeping.contains($0.id) }.count
        while unsaved > max(1, unsavedLimit),
              let i = out.firstIndex(where: { $0.holdsUnsavedText && !keeping.contains($0.id) && $0.id != tab.id }) {
            dropped.append(out.remove(at: i))
            unsaved -= 1
        }
        return (out, dropped)
    }
}

/// Untitled tab names, as TextEdit numbers them: the first is "Untitled",
/// then the lowest free "Untitled N" (N ≥ 2) among the untitled tabs open
/// now, so numbers are reused once their tabs close.
public enum UntitledNames {
    public static func next(open: [String], base: String = "Untitled") -> String {
        let taken = Set(open)
        if !taken.contains(base) { return base }
        var n = 2
        while taken.contains("\(base) \(n)") { n += 1 }
        return "\(base) \(n)"
    }

    /// For text named after a file that isn't on disk (one in a zip): the
    /// number goes before the extension, "notes 2.md".
    public static func next(open: [String], file: String) -> String {
        let taken = Set(open)
        return (1...).lazy.map { ZipExtractor.candidate(file, $0) }.first { !taken.contains($0) } ?? file
    }

    /// The name Save As suggests for an untitled tab: a file's name as it
    /// is (`namedLikeFile`: "Makefile", "notes.md"), else with an extension.
    public static func suggestedFileName(_ name: String, namedLikeFile: Bool, markdown: Bool) -> String {
        namedLikeFile ? name : name + (markdown ? ".md" : ".txt")
    }
}
