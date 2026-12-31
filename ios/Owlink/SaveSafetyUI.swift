import UIKit
import CedricCore

/// Where the app keeps its safety copies, both private to the app and
/// kept out of iCloud and computer backups:
/// - recovery copies of unsaved text: Application Support/Owlink/Recovery
///   (not Caches: the system may empty Caches, and these must survive a
///   crash until they are offered);
/// - the bytes of each open document as opened (Revert to Opened Version):
///   Caches/Owlink/Opened, deleted when the document closes and at launch;
/// - safety copies made before anything replaces a file's bytes (conflict
///   versions, unsaved text before a reload, save history):
///   Application Support/Owlink/Copies, kept up to 7 days.
enum SaveSafetyStores {
    static let recovery: RecoveryStore = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return RecoveryStore(directory: base.appendingPathComponent("Owlink/Recovery", isDirectory: true))
    }()

    static let revert: RevertStore = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return RevertStore(directory: base.appendingPathComponent("Owlink/Opened", isDirectory: true))
    }()

    #if DEBUG
    /// A var only in debug builds, so a test can point it at its own folder
    /// and size cap. Release builds have no mutable global.
    nonisolated(unsafe) static var copies: SafetyCopyStore = makeCopies()
    #else
    static let copies: SafetyCopyStore = makeCopies()
    #endif

    private static func makeCopies() -> SafetyCopyStore {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return SafetyCopyStore(directory: base.appendingPathComponent("Owlink/Copies", isDirectory: true))
    }

    /// Serializes recovery writes and pre-save history work.
    static let queue = DispatchQueue(label: "app.owlink.recovery", qos: .utility)

    #if DEBUG
    static func flush() { queue.sync {} }
    #endif
}

/// Time to finish the queued recovery writes after the app leaves the
/// screen. iOS suspends the app soon after `didEnterBackground`, and may
/// then end it: a copy still on the queue at that moment was never written.
@MainActor enum RecoveryBackgroundTime {
    struct System {
        var begin: (_ expired: @escaping @MainActor () -> Void) -> UIBackgroundTaskIdentifier
        var end: (UIBackgroundTaskIdentifier) -> Void
    }

    static let real = System(
        begin: { expired in
            UIApplication.shared.beginBackgroundTask(withName: "Recovery copy") { MainActor.assumeIsolated { expired() } }
        },
        end: { UIApplication.shared.endBackgroundTask($0) })

    #if DEBUG
    /// Replaced by tests.
    static var system = real
    #else
    static let system = real
    #endif

    /// Call after the write is queued: the app keeps running until the
    /// recovery queue has got through it, or iOS says the time is up.
    static func holdUntilWritten() {
        let system = self.system
        var task = UIBackgroundTaskIdentifier.invalid
        func finish() {
            guard task != .invalid else { return }
            let t = task
            task = .invalid
            system.end(t)
        }
        task = system.begin { finish() }
        guard task != .invalid else { return }
        SaveSafetyStores.queue.async {
            DispatchQueue.main.async { MainActor.assumeIsolated { finish() } }
        }
    }
}

/// Safety copies of one document, made before anything replaces its text.
enum DocumentCopies {
    /// The unsaved text, in the document's encoding (UTF-8 if it can't hold
    /// it), each line of a mixed file with its own ending. Synchronous: done before the question that could replace it.
    @MainActor @discardableResult
    static func keepUnsaved(_ text: String, of doc: TextDocument) -> Bool {
        let breaks = doc.mixedLineEndings ? doc.currentLineBreaks : nil
        func encoded(_ e: TextEncoding) -> Data? {
            TextCodec.encodeDocument(text, encoding: e, lineEnding: doc.lineEnding, lineBreaks: breaks)
        }
        let enc = encoded(doc.encoding)
        let copy = SafetyCopy(documentPath: doc.recoveryPath, displayName: doc.displayName, kind: .unsavedText,
                              encoding: enc == nil ? .utf8 : doc.encoding)
        return (try? SaveSafetyStores.copies.keep(enc ?? encoded(.utf8) ?? Data(text.utf8), as: copy)) != nil
    }

    #if DEBUG
    static func forceKeepDiskFailure(_ args: [String]) -> Bool {
        guard let i = args.firstIndex(of: "-OwlinkForceKeepDiskFailure"), i + 1 < args.count else { return false }
        return args[i + 1] == "YES"
    }
    #endif

    /// How long the question about two versions waits for a file another app is still writing.
    static let diskReadTimeout: TimeInterval = 10

    /// The file as it is on disk now, read coordinated off the main thread. A read that takes longer than `timeout`
    /// counts as no copy: the editor stays locked until Keep Mine or Use Theirs is asked (astra-599).
    @MainActor static func keepDisk(of doc: TextDocument, kind: SafetyCopy.Kind, timeout: TimeInterval = diskReadTimeout,
                                    done: @escaping (Bool) -> Void) {
        #if DEBUG
        // UI-gate seam: `-OwlinkForceKeepDiskFailure YES` makes the other version's copy fail without copying,
        // so the Keep Mine / Use Theirs alert can be seen saying it was not copied (astra-611).
        if forceKeepDiskFailure(ProcessInfo.processInfo.arguments) {
            DispatchQueue.main.async { done(false) }
            return
        }
        #endif
        let url = doc.fileURL, path = doc.recoveryPath, name = doc.displayName
        let store = SaveSafetyStores.copies
        let coordinator = NSFileCoordinator(filePresenter: doc)
        nonisolated(unsafe) let done = done
        BoundedRead<Bool>(timeout: timeout, onGiveUp: { coordinator.cancel() }, work: {
            var err: NSError?
            var data: Data?
            coordinator.coordinate(readingItemAt: url, options: [], error: &err) { u in
                data = try? Data(contentsOf: u)
            }
            let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            return data.map { (try? store.keep($0, as: SafetyCopy(documentPath: path, displayName: name, kind: kind,
                                                                     sourceDate: modified))) != nil } ?? false
        }, completion: { outcome in
            MainActor.assumeIsolated {
                if case .value(true) = outcome { done(true) } else { done(false) }
            }
        }).start()
    }
}

/// The documents open in an editor in this process, and which window
/// (scene session) has each: their recovery copies are live, not left
/// over from a crash, and a second open goes to that window.
@MainActor enum OpenDocuments {
    static var registry = OpenDocumentRegistry()
    /// Tests: a file another window has (a test host has only one scene).
    static var openElsewhereForTests: ((URL) -> Bool)?

    static func isOpen(_ path: String) -> Bool { registry.contains(path: path) }

    /// The session of a window that is still there. One on screen counts even if `openSessions` lacks it: at some
    /// launches iOS 26.0 lists none.
    static func session(_ window: String) -> UISceneSession? {
        live(window, listed: Array(UIApplication.shared.openSessions), connected: UIApplication.shared.connectedScenes.map(\.session),
             id: \.persistentIdentifier)
    }

    static func live<S>(_ window: String, listed: [S], connected: [S], id: (S) -> String) -> S? {
        listed.first { id($0) == window } ?? connected.first { id($0) == window }
    }

    /// The live window that has `url` open, if another one does. A window
    /// that is gone is forgotten.
    static func otherWindow(having url: URL, than window: String) -> UISceneSession? {
        guard let owner = registry.owner(ofPath: url.path), owner != window else { return nil }
        if let s = session(owner) { return s }
        registry.removeAll(window: owner)
        return nil
    }
}

extension TextDocument {
    /// The key for its recovery copy.
    var recoveryPath: String { fileURL.standardizedFileURL.path }
}

extension EditorViewController {
    /// The draft the editor for a just-opened document starts with: the one Restore chose at launch,
    /// else a stored draft whose text differs from the text the open loaded (whatever the dates say;
    /// one the file already holds is cleared quietly).
    static func reopenRecovery(for doc: TextDocument, recovered: RecoveryRecord?,
                               store: RecoveryStore = SaveSafetyStores.recovery) -> Recovery? {
        if let recovered { return .restore(recovered) }
        guard !OpenDocuments.isOpen(doc.recoveryPath) else { return nil }
        if let r = store.settleAtReopen(for: doc.fileURL, documentModified: doc.fileModificationDate, loadedText: doc.text,
                                        loadedFormat: .init(encoding: doc.encoding, lineEnding: doc.lineEnding, mixedLineEndings: doc.mixedLineEndings),
                                        loadedBreaks: doc.currentLineBreaks) {
            return .offer(r)
        }
        // Made for a file that was here before this one: never restored into it, but its text can be copied.
        return store.draftOfReplacedFile(at: doc.fileURL, loadedText: doc.text).map { .offerText($0) }
    }
}

/// Holds the writer weakly for its draft-write result callbacks (astra-15).
@MainActor private final class DraftResultRelay {
    weak var writer: RecoveryWriter?
}

/// Keeps a recovery copy of one editor's unsaved text: the first unsaved
/// edit writes at once, then at most every 3 seconds, off the main thread,
/// atomically and durably; cleared on save and on a clean close.
@MainActor final class RecoveryWriter {
    private weak var document: TextDocument?
    private var path: String
    /// Marks the drafts this writer makes: it alone replaces them in place (astra-829).
    private let token = UUID().uuidString
    private let snapshot: () -> String
    private var timer: Timer?
    private var lastWrite: Date?
    private var bookmark: Data?
    private var stopped = false
    /// When the records this writer made were saved, from the last one known to be on disk to the
    /// newest: the newest may not have been written (a full disk), and then an earlier one is still
    /// there (astra-622). `clear` deletes only a record saved at one of those moments: another one
    /// belongs to an earlier session, another file or another window.
    private var recordsSavedAt: [Date] = []
    private let now: () -> Date
    private let store: (RecoveryRecord) -> Void
    /// The close-time write: returns only once the record is on disk, and throws if it isn't.
    private let confirm: @Sendable (RecoveryRecord) throws -> Void
    /// The same, called on the recovery queue: a large copy is queued there at once, so a draft written after it can't
    /// be replaced by it.
    private let confirmQueued: @Sendable (RecoveryRecord) throws -> Void
    /// Told on the main queue when a draft write fails (true) and when a later one succeeds (false) (astra-15).
    var onDraftWriteFailureChanged: ((Bool) -> Void)?
    /// The last draft write failed: the recovery copy may be missing or stale.
    private(set) var draftWriteFailed = false
    /// The last close-time keep wrote the recovery copy (astra-15).
    private(set) var lastKeptCopyWritten = false
    /// Carries a draft write's result back to the writer (a closure made in init can't capture self).
    private let draftResults = DraftResultRelay()

    /// `now` and `write` are for tests (a fixed clock, a record kept in
    /// memory); by default the store writes on the recovery queue.
    init(document: TextDocument, snapshot: @escaping () -> String, now: @escaping () -> Date = Date.init,
         write: ((RecoveryRecord) -> Void)? = nil, confirm: (@Sendable (RecoveryRecord) throws -> Void)? = nil,
         checkedWrite: (@Sendable (RecoveryRecord) -> Bool)? = nil) {
        self.document = document
        self.path = document.recoveryPath
        self.snapshot = snapshot
        self.now = now
        if let checkedWrite {
            // Tests only: a draft write whose result is known.
            self.store = { [draftResults] record in
                let ok = checkedWrite(record)
                DispatchQueue.main.async { MainActor.assumeIsolated { draftResults.writer?.noteDraftWrite(ok: ok, savedAt: record.savedAt) } }
            }
        } else {
            self.store = write ?? { [draftResults] record in
                let store = SaveSafetyStores.recovery
                SaveSafetyStores.queue.async {
                    let ok: Bool
                    do { try store.write(record); ok = true } catch { ok = false }
                    DispatchQueue.main.async { MainActor.assumeIsolated { draftResults.writer?.noteDraftWrite(ok: ok, savedAt: record.savedAt) } }
                }
            }
        }
        self.confirm = confirm ?? { record in
            if let write { write(record); return }
            let store = SaveSafetyStores.recovery
            try SaveSafetyStores.queue.sync { try store.write(record) }
        }
        self.confirmQueued = confirm ?? { record in
            if let write { write(record) } else { try SaveSafetyStores.recovery.write(record) }
        }
        draftResults.writer = self
    }

    /// A later write is waiting for its timer.
    var isWaiting: Bool { timer != nil }

    /// The text changed: the first unsaved edit writes at once (a 0-delay
    /// timer would still wait for the run loop); later ones wait until 3 s
    /// have passed since the last write.
    func textChanged() {
        guard !stopped, timer == nil, document?.hasUnsavedChanges == true else { return }
        let delay = RecoveryThrottle.delay(sinceLastWrite: lastWrite.map { now().timeIntervalSince($0) })
        if delay == 0 {
            writeNow()
            return
        }
        timer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.writeNow() }
        }
    }

    /// Writes at once (the first edit, going to the background, the window closing). The write is
    /// queued on the recovery queue as before; its result comes back to the main queue, and a
    /// failure is reported so a copy that doesn't exist isn't assumed (astra-15).
    func writeNow() {
        timer?.invalidate()
        timer = nil
        guard !stopped, let doc = document, doc.hasUnsavedChanges else { return }
        if bookmark == nil { bookmark = try? doc.fileURL.bookmarkData(options: .minimalBookmark) }
        lastWrite = now()
        store(makeRecord(doc))
    }

    fileprivate func noteDraftWrite(ok: Bool, savedAt: Date) {
        // It replaced every record before it.
        if ok, let k = recordsSavedAt.lastIndex(of: savedAt) { recordsSavedAt.removeFirst(k); clearMovedFrom() }
        guard draftWriteFailed == ok else { return }
        draftWriteFailed = !ok
        onDraftWriteFailureChanged?(!ok)
    }

    /// astra-15: tries to write the recovery copy of the unsaved text now and says whether it is on
    /// disk, so the "isn’t saved" alert only promises a copy that exists. Nothing is stopped. A large
    /// copy is written off the main thread; done runs on the main thread.
    func confirmCopy(done: @escaping (Bool) -> Void) {
        guard !stopped, let doc = document, doc.hasUnsavedChanges else { done(false); return }
        let record = makeRecord(doc)
        if RecoveryClose.writesOffMain(record) {
            let confirm = confirmQueued
            SaveSafetyStores.queue.async(qos: .userInitiated) {
                let ok = RecoveryClose.keepCopy(of: record, write: confirm) == .dismiss
                DispatchQueue.main.async { MainActor.assumeIsolated { if ok { self.lastWrite = self.now(); self.clearMovedFrom() }; done(ok) } }
            }
        } else {
            let ok = RecoveryClose.keepCopy(of: record, write: confirm) == .dismiss
            if ok { lastWrite = now(); clearMovedFrom() }
            done(ok)
        }
    }

    private func makeRecord(_ doc: TextDocument) -> RecoveryRecord {
        if bookmark == nil { bookmark = try? doc.fileURL.bookmarkData(options: .minimalBookmark) }
        let savedAt = now()
        recordsSavedAt.append(savedAt)
        return RecoveryRecord(documentPath: path, displayName: doc.displayName, bookmark: bookmark, savedAt: savedAt,
                              text: snapshot(), encoding: doc.encoding, lineEnding: doc.lineEnding,
                              fileIdentity: RecoveryRecord.identity(of: doc.fileURL), writerToken: token,
                              mixedLineEndings: doc.mixedLineEndings, lineBreaks: doc.currentLineBreaks)
    }

    /// The document was renamed or moved while open (opus-13): key future recovery copies
    /// under the new path, refresh the bookmark, write a copy under the new path if unsaved,
    /// and clear the copy at the old path only once the new one is on disk: until then it is the only one (hunt30-02).
    func documentMoved(to newURL: URL) {
        let oldPath = path
        let newPath = newURL.standardizedFileURL.path
        guard oldPath != newPath else { return }
        if !recordsSavedAt.isEmpty { movedFrom.append((oldPath, recordsSavedAt)) }
        recordsSavedAt = []
        path = newPath
        bookmark = try? newURL.bookmarkData(options: .minimalBookmark)
        if document?.hasUnsavedChanges == true { writeNow() } else { clearMovedFrom() }
    }

    /// Copies left at the paths the document had, while the copy at its new path isn't written yet.
    private var movedFrom: [(path: String, savedAt: [Date])] = []

    private func clearMovedFrom() {
        guard !movedFrom.isEmpty else { return }
        let store = SaveSafetyStores.recovery, old = movedFrom
        movedFrom = []
        SaveSafetyStores.queue.async { for m in old { store.clear(documentPath: m.path, onlyIfSavedAtOneOf: m.savedAt) } }
    }

    /// Saved (or closed cleanly): the copy goes. Later edits write again.
    func clear() {
        timer?.invalidate()
        timer = nil
        lastWrite = nil
        clearMovedFrom()
        guard !recordsSavedAt.isEmpty else { return }
        let savedAt = recordsSavedAt
        let store = SaveSafetyStores.recovery, path = path
        SaveSafetyStores.queue.async { store.clear(documentPath: path, onlyIfSavedAtOneOf: savedAt) }
    }

    /// As `stop(keepingCopy:)`, but a large kept copy (over
    /// `RecoveryClose.mainThreadWriteLimit`) is written off the main thread
    /// and `done` runs on the main thread once the write is confirmed or has
    /// failed. Smaller ones are written at once and `done` runs before returning.
    func stop(keepingCopy: Bool, done: @escaping (RecoveryClose.Outcome) -> Void) {
        guard keepingCopy, let doc = document, doc.hasUnsavedChanges else {
            done(stop(keepingCopy: keepingCopy))
            return
        }
        let record = makeRecord(doc)
        guard RecoveryClose.writesOffMain(record) else {
            done(stop(keepingCopy: true))
            return
        }
        timer?.invalidate()
        timer = nil
        let confirm = confirmQueued
        SaveSafetyStores.queue.async(qos: .userInitiated) {
            let outcome = RecoveryClose.keepCopy(of: record, write: confirm)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if outcome == .dismiss {
                        self.lastWrite = self.now()
                        self.clearMovedFrom()
                        self.stopped = true
                    }
                    self.lastKeptCopyWritten = outcome == .dismiss
                    done(outcome)
                }
            }
        }
    }

    /// The editor closed: clear (or keep, if the save failed) and write no more.
    /// A kept copy is written with the latest edit (it may still be waiting
    /// on the throttle timer) and the write is confirmed: `.stayOpen` if it
    /// failed, and then nothing is stopped or cleared, so the caller keeps
    /// the editor (and the text) up.
    @discardableResult
    func stop(keepingCopy: Bool) -> RecoveryClose.Outcome {
        if keepingCopy {
            timer?.invalidate()
            timer = nil
            if let doc = document, doc.hasUnsavedChanges {
                let record = makeRecord(doc)
                if RecoveryClose.keepCopy(of: record, write: confirm) == .stayOpen { lastKeptCopyWritten = false; return .stayOpen }
                lastKeptCopyWritten = true
                lastWrite = now()
                clearMovedFrom()
            }
        } else {
            clear()
        }
        timer?.invalidate()
        timer = nil
        stopped = true
        return .dismiss
    }
}

/// At launch: recovery copies left by a crash or a forced quit, offered
/// one at a time.
@MainActor enum RecoveryOffer {
    private static var offeredAtLaunch = false

    /// Shows one of these alerts.
    static let reallyPresent: (UIAlertController, UIViewController) -> Void = { $1.present($0, animated: true) }
    #if DEBUG
    static var present = reallyPresent
    /// As at launch, before anything was offered.
    static func resetForTests() { offeredAtLaunch = false; restoring = false; waiting = nil; reopenCancelled() }
    #else
    static let present = reallyPresent
    #endif

    /// Launched to open a file, or by a test: no offer this launch (the
    /// file opened still gets its own).
    static func skipLaunchOffer() { offeredAtLaunch = true }

    /// The last document is being reopened at launch (it opens
    /// asynchronously): the browser's offer waits so it doesn't pop up
    /// over the opening document.
    static var reopenInFlight: Bool { !reopening.isEmpty }
    /// The browsers of the windows that are reopening their document.
    private static var reopening: Set<ObjectIdentifier> = []
    /// A browser that showed meanwhile: it makes the offer once they are done.
    private static weak var held: DocumentBrowserViewController?

    /// Restore was chosen and its document is being opened: nothing is offered over that.
    private static var restoring = false
    /// The drafts after the one being restored: offered once the browser shows again.
    private static var waiting: ArraySlice<RecoveryRecord>?

    /// Held from before the first window shows (so its browser's
    /// `viewDidAppear` can't offer over the reopen); idempotent.
    static func reopenStarted(_ browser: DocumentBrowserViewController) { reopening.insert(ObjectIdentifier(browser)) }

    /// The reopen ended with no browser to offer from (its window went
    /// away), or launch went another way (a debug check): stop holding the
    /// offer, offering nothing now.
    static func reopenCancelled(_ browser: ObjectIdentifier) { reopening.remove(browser) }
    static func reopenCancelled() { reopening = []; held = nil }

    /// Opened: the offer waits until the browser shows again (the editor
    /// closed). Not opened: offered now if the browser is already showing.
    static func reopenFinished(opened: Bool, browser: DocumentBrowserViewController) {
        reopenCancelled(ObjectIdentifier(browser))
        // Its document is about to cover it (an iPad's browser presents a moment later): it has nothing to offer over.
        if opened, held === browser { held = nil }
        guard let shown = opened ? held : browser else { return }
        if shown.view.window != nil, shown.presentedViewController == nil {
            offerLeftovers(from: shown)
        }
    }

    static func offerLeftovers(from browser: DocumentBrowserViewController) {
        if reopenInFlight { held = browser; return }
        held = nil
        guard !restoring else { return }
        if offeredAtLaunch {
            offerWaiting(from: browser)
            return
        }
        offeredAtLaunch = true
        let records = SaveSafetyStores.recovery.all().filter { !OpenDocuments.isOpen($0.documentPath) }
        offer(records[...], from: browser)
    }

    /// The drafts left when Restore opened an editor, those still as they were: one saved, discarded or
    /// taken over by an editor since is not offered.
    private static func offerWaiting(from browser: DocumentBrowserViewController) {
        guard let left = waiting else { return }
        waiting = nil
        offer(left.filter {
            SaveSafetyStores.recovery.read(documentPath: $0.documentPath)?.savedAt == $0.savedAt && !OpenDocuments.isOpen($0.documentPath)
        }[...], from: browser)
    }

    /// The restored draft's document is open in an editor.
    static func restoreOpened() {
        restoring = false
        restoredScope = nil   // its document may save there for as long as it is open
    }

    /// Restore was chosen but no editor opened. The draft is kept. `failure`: why, to say so and offer its
    /// text (nil: the person cancelled, or it is open in another window). Then the next draft.
    static func restoreDidNotOpen(_ r: RecoveryRecord, failure: String?, from browser: DocumentBrowserViewController) {
        restoring = false
        if let url = restoredScope { restoredScope = nil; stopAccess(url) }
        guard let failure else { offerWaiting(from: browser); return }
        present(couldNotOpenAlert(for: r, failure: failure) { offerWaiting(from: browser) }, browser)
    }

    /// The file is there but can't be opened now (not downloaded, no permission): it may open another time,
    /// so the draft stays whatever the answer.
    static func couldNotOpenAlert(for r: RecoveryRecord, failure: String, then: @escaping () -> Void) -> UIAlertController {
        let keeps = String(localized: "The unsaved text is still kept, and Owlink offers it again the next time it starts. You can also copy it to the clipboard now.")
        let a = UIAlertController(title: String(localized: "Couldn’t open \(r.displayName)"),
                                  message: failure.isEmpty ? keeps : failure + "\n\n" + keeps, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: String(localized: "Later"), style: .cancel) { _ in then() })
        a.addAction(UIAlertAction(title: String(localized: "Copy Text"), style: .default) { _ in
            UIPasteboard.general.string = r.text
            then()
        })
        a.preferredAction = a.actions.last
        return a
    }

    private static func offer(_ records: ArraySlice<RecoveryRecord>, from browser: DocumentBrowserViewController) {
        guard let r = records.first else {
            offerSetAside(SaveSafetyStores.recovery.foreignDrafts()[...], from: browser)
            return
        }
        let url = resolve(r)
        let store = SaveSafetyStores.recovery
        weak let shown = browser.presentedViewController
        // Saved since (here or on another device) with this very text: nothing to offer. The whole file is read to
        // know, so not on the main thread (astra-624); one that takes too long to read is offered.
        BoundedRead<Bool>(timeout: settleTimeout, work: { store.settleAtLaunch(r, at: url) }) { [weak browser] outcome in
            MainActor.assumeIsolated {
                guard let browser else { return }
                if case .value(false) = outcome { endAccess(); offer(records.dropFirst(), from: browser); return }
                // A document was opened meanwhile: nothing goes up over it. Offered when the browser shows again.
                guard !reopenInFlight, browser.opening == 0,
                      browser.presentedViewController == nil || browser.presentedViewController === shown else {
                    waiting = records
                    endAccess()
                    return
                }
                ask(r, at: url, rest: records.dropFirst(), from: browser)
            }
        }.start()
    }

    /// How long the check of one draft against its file may take.
    private static let settleTimeout: TimeInterval = 10

    private static func ask(_ r: RecoveryRecord, at url: URL?, rest: ArraySlice<RecoveryRecord>, from browser: DocumentBrowserViewController) {
        // No file to restore it into (gone, or another file is at its path): never asked "Restore?" (astra-880).
        guard let url else {
            notFound(r, from: browser) { offer(rest, from: browser) }
            return
        }
        let a = alert(for: r) { restore in
            if restore {
                // The alert may have been up for long: another file (a newer version from iCloud, say) may be there now.
                guard r.canRestore(into: url) else {
                    endAccess()
                    notFound(r, from: browser) { offer(rest, from: browser) }
                    return
                }
                // The next ones once this is dealt with (after the editor, if one opens).
                waiting = rest
                restoring = true
                restoredScope = scoped
                scoped = nil
                browser.presentDocument(at: url, recovered: r)
                return
            } else {
                // Only the draft this alert showed; a newer one (another window) stays.
                SaveSafetyStores.recovery.clear(documentPath: r.documentPath, onlyIfSavedAt: r.savedAt)
                endAccess()
            }
            offer(rest, from: browser)
        }
        present(a, browser)
    }

    /// Drafts set aside because another file now sits at their path (astra-559/650): never restored into
    /// that file; the text can be copied, or kept for later.
    private static func offerSetAside(_ drafts: ArraySlice<RecoveryStore.SetAsideDraft>, from browser: DocumentBrowserViewController) {
        guard let d = drafts.first else { return }
        let rest = drafts.dropFirst()
        present(setAsideAlert(for: d) { offerSetAside(rest, from: browser) }, browser)
    }

    /// The alert for one set-aside draft; `next` runs after any of its three answers.
    static func setAsideAlert(for d: RecoveryStore.SetAsideDraft, next: @escaping () -> Void) -> UIAlertController {
        let store = SaveSafetyStores.recovery
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        f.doesRelativeDateFormatting = true
        let name = d.record.displayName
        let a = UIAlertController(
            title: String(localized: "Unsaved text from a file that was at this path"),
            message: String(localized: "Owlink kept unsaved text from \(name) (last copied \(f.string(from: d.record.savedAt))). A different file is there now, so it was not restored into it. Copy the text to paste it somewhere?"),
            preferredStyle: .alert)
        a.addAction(UIAlertAction(title: String(localized: "Discard"), style: .destructive) { _ in
            store.discard(d)
            next()
        })
        a.addAction(UIAlertAction(title: String(localized: "Later"), style: .cancel) { _ in next() })
        a.addAction(UIAlertAction(title: String(localized: "Copy Text"), style: .default) { _ in
            // Kept, and offered at the next launch, if the clipboard didn't take it.
            if copyText(d.record.text) { store.discard(d) }
            next()
        })
        a.preferredAction = a.actions.last
        return a
    }

    /// "Owlink closed with unsaved changes in X. Restore?"
    static func alert(for r: RecoveryRecord, done: @escaping (Bool) -> Void) -> UIAlertController {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        f.doesRelativeDateFormatting = true
        let a = UIAlertController(title: String(localized: "Owlink closed with unsaved changes in \(r.displayName). Restore?"),
                                  message: String(localized: "Last copied \(f.string(from: r.savedAt))."), preferredStyle: .alert)
        a.addAction(UIAlertAction(title: String(localized: "Discard"), style: .destructive) { _ in done(false) })
        a.addAction(UIAlertAction(title: String(localized: "Restore"), style: .default) { _ in done(true) })
        a.preferredAction = a.actions.last
        return a
    }

    /// Where Restore may put the draft: the file the draft was made for. Another file at the same path
    /// is not a target (astra-647); with none, the offer is Copy Text.
    /// The access the bookmark gives is held (`scoped`) until the offer is answered, or the next one starts.
    static func resolve(_ r: RecoveryRecord) -> URL? {
        endAccess()
        if let b = r.bookmark {
            var stale = false
            if let u = try? URL(resolvingBookmarkData: b, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) {
                let started = startAccess(u)
                if FileManager.default.fileExists(atPath: u.path), r.canRestore(into: u) {
                    if started { scoped = u }
                    return u
                }
                if started { stopAccess(u) }
            }
        }
        let u = URL(fileURLWithPath: r.documentPath)
        return FileManager.default.fileExists(atPath: u.path) && r.canRestore(into: u) ? u : nil
    }

    /// For the tests: the system calls behind a bookmark's access.
    static var startAccess: (URL) -> Bool = { $0.startAccessingSecurityScopedResource() }
    static var stopAccess: (URL) -> Void = { $0.stopAccessingSecurityScopedResource() }
    /// The file of the offer being made, if its bookmark started access to it.
    private(set) static var scoped: URL?
    /// The same for a draft being restored, until its document has opened or failed to.
    private static var restoredScope: URL?

    static func endAccess() {
        guard let url = scoped else { return }
        scoped = nil
        stopAccess(url)
    }

    /// The document's folder isn't there either, as when its drive is unplugged: the document may come back,
    /// so its draft is kept until Discard (astra-189).
    static func folderIsAway(_ r: RecoveryRecord) -> Bool {
        !FileManager.default.fileExists(atPath: (r.documentPath as NSString).deletingLastPathComponent)
    }

    /// The document can't be found: the text can still be copied.
    private static func notFound(_ r: RecoveryRecord, from browser: UIViewController, then: @escaping () -> Void) {
        present(notFoundAlert(for: r, then: then), browser)
    }

    /// Puts `text` on the clipboard; whether the clipboard took it. Asked by its change count, not by
    /// reading the text back: iOS may refuse an app that reads the clipboard, or ask the person.
    private static func copyText(_ text: String) -> Bool {
        let before = UIPasteboard.general.changeCount
        writeClipboard(text)
        return text.isEmpty || (UIPasteboard.general.changeCount != before && UIPasteboard.general.hasStrings)
    }

    /// Tests: a clipboard that takes nothing.
    static var writeClipboard: (String) -> Void = { UIPasteboard.general.string = $0 }

    /// Later keeps the draft: it is offered again the next time.
    static func notFoundAlert(for r: RecoveryRecord, then: @escaping () -> Void) -> UIAlertController {
        // A file is at the path but it is not the one the draft was made for: not a missing file.
        let elsewhere = FileManager.default.fileExists(atPath: r.documentPath)
        let a = UIAlertController(title: elsewhere ? String(localized: "Unsaved text from a file that was at this path")
                                                   : String(localized: "Couldn’t find \(r.displayName)"),
                                  message: elsewhere
                                    ? String(localized: "A different file (or a rewritten copy of \(r.displayName)) is at that path now, so the text was not restored into it. Copy the unsaved text to the clipboard, to paste it into another document?")
                                    : String(localized: "Owlink closed with unsaved changes in it. Copy the unsaved text to the clipboard, to paste it into another document?"),
                                  preferredStyle: .alert)
        a.addAction(UIAlertAction(title: String(localized: "Discard"), style: .destructive) { _ in
            SaveSafetyStores.recovery.clear(documentPath: r.documentPath, onlyIfSavedAt: r.savedAt)
            then()
        })
        a.addAction(UIAlertAction(title: String(localized: "Later"), style: .cancel) { _ in then() })
        a.addAction(UIAlertAction(title: String(localized: "Copy Text"), style: .default) { _ in
            // The draft may be the only copy: it goes only once the clipboard has the text (astra-831).
            if copyText(r.text), !folderIsAway(r) { SaveSafetyStores.recovery.clear(documentPath: r.documentPath, onlyIfSavedAt: r.savedAt) }
            then()
        })
        return a
    }
}
