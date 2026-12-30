import Darwin
import UIKit
import UniformTypeIdentifiers
import CedricCore

/// One window: the Files-style document browser, which presents an editor
/// for the document picked. Every window (iPad scenes, Stage Manager) has
/// its own browser and editor.
final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    /// Set up a scene's window before anything is put in it. Its background
    /// is the system background, not a window's default black, behind the
    /// browser as an editor opens or closes.
    static func configure(_ window: UIWindow) {
        window.backgroundColor = EditorBarStyle.windowBackground
    }

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        MenuBar.log.notice("scene connecting at \(MenuBar.stamp())")
        guard let ws = scene as? UIWindowScene else { return }
        let browser = DocumentBrowserViewController(sessionID: session.persistentIdentifier)
        let w = UIWindow(windowScene: ws)
        Self.configure(w)
        // For the UI tests: which window a sheet went up in (a document
        // window, the browser's or its editor's, or a preview window's).
        w.accessibilityIdentifier = "window.document"
        w.rootViewController = browser
        // Launch opens a file of its own (a URL from another app,
        // `-OwlinkOpen`), or reopens the last document: decided once per
        // process, by the first window whichever it does, so windows
        // opened later start at the browser.
        let openingExplicitFile = !options.urlContexts.isEmpty || TestLaunch.active
        // A window with a document of its own reopens that one, whenever it connects.
        let isFirst = Self.launchReopen.consider(openingExplicitFile: openingExplicitFile,
                                                 reopenSetting: AppSettings.reopenFilesFromLastSession)
        // Off: an earlier version kept the last file's path all the same.
        if !AppSettings.reopenFilesFromLastSession { WindowDocuments.settingChanged() }
        let own = WindowDocuments.record(session)
        let reopen = WindowDocuments.reopen(own: own.storedPath, last: LastOpenDocument.shared.storedPath,
                                            others: WindowDocuments.others(than: session), isFirst: isFirst,
                                            openingExplicitFile: openingExplicitFile, setting: AppSettings.reopenFilesFromLastSession)
        let reopenLast = reopen != .nothing
        // Held before the browser shows: its viewDidAppear mustn't offer
        // recovery copies over the document being reopened.
        if reopenLast { RecoveryOffer.reopenStarted(browser) }
        w.makeKeyAndVisible()
        window = w
        ws.sizeRestrictions?.minimumSize = CGSize(width: 320, height: 400)
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if let index = args.firstIndex(of: "-OwlinkOrientation"), index + 1 < args.count {
            let orientation: UIInterfaceOrientationMask?
            switch args[index + 1] {
            case "landscape": orientation = .landscape
            case "landscapeLeft": orientation = .landscapeLeft
            case "landscapeRight": orientation = .landscapeRight
            case "portrait": orientation = .portrait
            default:
                NSLog("Invalid -OwlinkOrientation: %@", args[index + 1])
                orientation = nil
            }
            if let orientation {
                DispatchQueue.main.async {
                    ws.requestGeometryUpdate(.iOS(interfaceOrientations: orientation)) { error in
                        NSLog("Could not set Owlink orientation: %@", error.localizedDescription)
                    }
                }
            }
        } else if args.contains("-OwlinkOrientation") {
            NSLog("Missing value for -OwlinkOrientation")
        }
        // A debug check or preview instead of the browser: no offer, and
        // no reopen, so the hold ends too.
        func skipLaunchOffer() {
            RecoveryOffer.skipLaunchOffer()
            if reopenLast { RecoveryOffer.reopenCancelled() }
        }
        if let out = SelfCheck.outDir {
            skipLaunchOffer()
            SelfCheck.run(in: w, browser: browser, out: out)
            return
        }
        if let out = RevertCheck.outDir {
            skipLaunchOffer()
            RevertCheck.run(in: w, browser: browser, out: out)
            return
        }
        if let out = SaveCheck.outDir {
            skipLaunchOffer()
            SaveCheck.run(in: w, browser: browser, out: out)
            return
        }
        if let index = args.firstIndex(of: "-OwlinkShowLicence") {
            if index + 1 < args.count, !args[index + 1].hasPrefix("-") {
                if let preview = ModelLicencePreview.resolve(modelID: args[index + 1]) {
                    skipLaunchOffer()
                    w.rootViewController = UIHostingController(rootView: preview)
                    return
                }
            } else {
                NSLog("Missing value for -OwlinkShowLicence")
            }
        }
        #endif
        if openingExplicitFile { RecoveryOffer.skipLaunchOffer() }
        if let ctx = options.urlContexts.first {
            browser.open(ctx.url, importIfNeeded: !ctx.options.openInPlace)
        } else if let url = TestLaunch.documentToOpen() {
            browser.presentDocument(at: url)
        } else if reopenLast {
            if let url = (reopen == .own ? own : LastOpenDocument.shared).resolve() {
                // The hold ends when the open does.
                browser.reopenLastDocument(at: url)
            } else {
                // Nothing to reopen: offer now if the browser already showed.
                RecoveryOffer.reopenFinished(opened: false, browser: browser)
            }
        }
    }

    /// Menu-bar and keyboard commands (⌘, Settings…, ⌘W, ⇧⌘P…) with no
    /// first responder in the editor go up the chain from the window, past
    /// this scene delegate: they go to this window's editor (see
    /// `EditorCommandRouting`). The scene the command came from is the one
    /// that shows the result.
    override func target(forAction action: Selector, withSender sender: Any?) -> Any? {
        if let editor = EditorCommandRouting.editor(presentedBy: window?.rootViewController),
           editor.canPerformAction(action, withSender: sender) {
            return editor
        }
        return super.target(forAction: action, withSender: sender)
    }

    /// The menu bar's Help › Keyboard Shortcuts with no first responder
    /// in this window (the browser alone) or none that answers: the sheet
    /// goes up in this scene's window (HelpCommands). With an editor up,
    /// `target(forAction:)` hands it to the editor.
    @objc func showKeyboardShortcuts(_ sender: Any?) {
        HelpMenu.presentShortcuts(over: window?.rootViewController)
    }

    /// The launch's reopen decision, taken by the process's first window.
    private static var launchReopen = LaunchReopenGate()

    /// The window went away: its documents are no longer open in it.
    func sceneDidDisconnect(_ scene: UIScene) {
        windowGone(sessionID: scene.session.persistentIdentifier)
    }

    /// What `sceneDidDisconnect` does (a test host has no `UIScene` to hand it).
    func windowGone(sessionID: String) {
        // Unsaved typing goes to its recovery copy (and the file, when Save Automatically is on) first.
        EditorCommandRouting.editor(presentedBy: window?.rootViewController)?.flushForWindowClose()
        OpenDocuments.registry.removeAll(window: sessionID)
        // Its documents' detached previews go blank (or follow another
        // window that has the document open).
        DetachedPreviews.editorWindowGone(sessionID)
    }

    func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
        guard let ctx = contexts.first, let browser = window?.rootViewController as? DocumentBrowserViewController else { return }
        Self.openFromOutside(ctx.url, over: browser) { [weak browser] in
            browser?.open(ctx.url, importIfNeeded: !ctx.options.openInPlace)
        }
    }

    /// A file opened from the Files app or another app while this window
    /// shows one: that one closes first, as with its own back button (saved,
    /// or asked about; Cancel keeps it and opens nothing). The browser can't
    /// present a second editor over the first (astra-56).
    static func openFromOutside(_ url: URL, over root: UIViewController, _ open: @escaping () -> Void) {
        if let editor = EditorCommandRouting.editor(presentedBy: root) {
            guard editor.document.fileURL.standardizedFileURL != url.standardizedFileURL else { return }
            editor.close(then: open)
        } else if let viewer = (root.presentedViewController as? UINavigationController)?.viewControllers.first as? FileViewerController {
            viewer.close(open)
        } else {
            open()
        }
    }
}

/// Debug-build launch arguments for UI tests and screenshots:
/// `-OwlinkOpen <name>` opens Documents/<name>, copying the bundled sample
/// of that name there first if nothing has that name yet. With
/// `-OwlinkFreshSample` it opens a new copy of the sample in a folder of
/// its own inside Documents instead: Documents/<name> can be the user's
/// file at any moment, and is never published over.
enum TestLaunch {
    #if DEBUG
    static let enabled: Bool = true
    #else
    static let enabled: Bool = false
    #endif

    static var active: Bool { active(arguments: ProcessInfo.processInfo.arguments) }

    static func active(arguments: [String], enabled: Bool = TestLaunch.enabled) -> Bool {
        enabled && arguments.contains("-OwlinkOpen")
    }

    #if DEBUG
    nonisolated(unsafe) static var afterStaged: (() -> Void)?
    /// Tests: runs once the documents directory to write into is settled
    /// (the destination looked at) and before anything is created in it,
    /// on the fresh path and the plain copy alike. A test moves or
    /// retargets the directory here.
    nonisolated(unsafe) static var beforeStaging: (() -> Void)?
    #endif

    /// Defaults are the live launch's; the tests pass their own folder,
    /// bundle and store to run the same path (twice, for a second window).
    @MainActor static func documentToOpen(
        arguments args: [String] = ProcessInfo.processInfo.arguments,
        documentsDirectory docs: URL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0],
        bundle: Bundle = .main,
        recovery: RecoveryStore = SaveSafetyStores.recovery,
        queue: DispatchQueue? = SaveSafetyStores.queue,
        now: Date = Date(),
        enabled: Bool = TestLaunch.enabled
    ) -> URL? {
        guard enabled, let i = args.firstIndex(of: "-OwlinkOpen"), i + 1 < args.count else { return nil }
        let name = args[i + 1]
        // One path component, checked before anything is looked at,
        // claimed or written: a name can't lead out of Documents or into
        // a folder inside it.
        guard isSingleComponent(name) else {
            NSLog("Owlink: -OwlinkOpen %@ is not a single file name; nothing is opened", name)
            return nil
        }
        let fm = FileManager.default
        let sample = bundle.url(forResource: (name as NSString).deletingPathExtension,
                                withExtension: (name as NSString).pathExtension, subdirectory: "Samples")
        if args.contains("-OwlinkFreshSample"), let sample {
            // Once per process: a second window (New Window, ⌥⌘N) opens
            // the first one's document; it must not get another copy, or
            // clear a recovery record, under the first one's editor.
            if claimFreshSample(requested: true, enabled: enabled) {
                freshSampleDocument = publishFreshSample(sample, named: name, inside: docs,
                                                         recovery: recovery, queue: queue, now: now)
            }
            guard let document = freshSampleDocument, document.lastPathComponent == name,
                  fm.fileExists(atPath: document.path) else { return nil }
            return document
        }
        let url = docs.appendingPathComponent(name)
        #if DEBUG
        if let megabytes = bigFileMegabytes(arguments: args) { makeBigFile(at: url, megabytes: megabytes) }
        #endif
        if !fm.fileExists(atPath: url.path), let sample {
            // Dated as the bundle's sample (as `copyItem` did), so the
            // recovery offer for this document is as it was.
            let date = (try? fm.attributesOfItem(atPath: sample.path))?[.modificationDate] as? Date
            // Refused (the folder is not the one authorized any more…):
            // whatever is at that path now is not opened either.
            if place(sample, named: name, in: docs, isolated: false, date: date).outcome == .failed { return nil }
        }
        return fm.fileExists(atPath: url.path) ? url : nil
    }

    #if DEBUG
    /// `-OwlinkMakeBigFile <megabytes>` (with `-OwlinkOpen <name>`): Documents/<name>
    /// is made as that many megabytes of text if nothing is there (UI tests of
    /// the big-file notice). Whatever is there already is never touched.
    static func bigFileMegabytes(arguments args: [String]) -> Int? {
        guard let i = args.firstIndex(of: "-OwlinkMakeBigFile"), i + 1 < args.count,
              let n = Int(args[i + 1]), n > 0, n <= 2048 else { return nil }
        return n
    }

    /// Text lines to `megabytes` MB (decimal), created with O_EXCL: never over an existing file.
    @discardableResult
    static func makeBigFile(at url: URL, megabytes: Int) -> Bool {
        let fd = Darwin.open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o644)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }
        var chunk = Data()
        var n = 0
        while chunk.count < 1_000_000 {
            chunk.append(Data("line \(n): the quick brown owl jumps over the lazy dog, again and again\n".utf8))
            n += 1
        }
        for _ in 0..<megabytes {
            let ok = chunk.withUnsafeBytes { raw -> Bool in
                var off = 0
                while off < raw.count {
                    let w = Darwin.write(fd, raw.baseAddress! + off, raw.count - off)
                    if w <= 0 { return false }
                    off += w
                }
                return true
            }
            if !ok { return false }
        }
        return true
    }

    /// `-OwlinkOpenPaceMs <ms>`: seconds a big file's read waits after each chunk, so a
    /// UI test can see the notice and press Cancel mid-read. Debug builds only (like the
    /// Mac's CEDRIC_OPEN_PACE_MS); zero in a release build.
    static func openPace(arguments args: [String] = ProcessInfo.processInfo.arguments,
                         enabled: Bool = TestLaunch.enabled) -> TimeInterval {
        guard enabled, let i = args.firstIndex(of: "-OwlinkOpenPaceMs"), i + 1 < args.count,
              let ms = Double(args[i + 1]), ms > 0 else { return 0 }
        return ms / 1000
    }
    #endif

    /// Whether `-OwlinkFreshSample` has been acted on in this process.
    @MainActor private(set) static var freshSampleConsumed = false

    /// The document the claimed fresh launch published (nil: it couldn't),
    /// which this process's later windows open too.
    @MainActor private static var freshSampleDocument: URL?

    /// Only the first enabled launch requesting a fresh sample claims it.
    @MainActor static func claimFreshSample(requested: Bool, enabled: Bool = TestLaunch.enabled) -> Bool {
        guard enabled, requested, !freshSampleConsumed else { return false }
        freshSampleConsumed = true
        return true
    }

    /// For the tests (any configuration): lets the next launch claim it again.
    @MainActor static func resetFreshSampleClaim() {
        freshSampleConsumed = false
        freshSampleDocument = nil
    }

    /// One path component that names a file: not empty, `.` or `..`, and
    /// with no slash (or NUL) in it.
    static func isSingleComponent(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.utf8.contains(0x2F) && !name.utf8.contains(0)
    }

    /// `-OwlinkOpen <name> -OwlinkFreshSample`: a new copy of the bundled
    /// `sample`, dated `now`, at `<a new folder>/<name>` inside `docs`.
    /// The folder is made for this launch alone (its name is unique), so
    /// nothing of the user's, and no earlier launch's document, is at the
    /// name published to. Only the published path's recovery record is
    /// cleared. Returns the document, or nil with nothing left behind.
    static func publishFreshSample(_ sample: URL, named name: String, inside docs: URL, recovery: RecoveryStore,
                                   queue: DispatchQueue? = nil, now: Date = Date()) -> URL? {
        let placed = place(sample, named: name, in: docs, isolated: true, date: now)
        guard placed.outcome == .published, let url = placed.url else { return nil }
        clearRecovery(of: url, in: recovery, queue: queue)
        return url
    }

    /// Puts the bundled `sample` at `url` as if it were new, only if
    /// nothing is there: whatever has that name already (a file, a
    /// folder, a symlink, dangling or not) is not the app's to replace
    /// and is left exactly as it is, with its recovery record; so is
    /// anything that turns up there while the copy is staged
    /// (`RENAME_EXCL`, never a swap). `url`'s last component must be a
    /// single file name and its parent an existing folder.
    ///
    /// Published, the copy is dated `now` and an earlier test's unsaved
    /// text for that document (its recovery record) is cleared, so no
    /// "Owlink closed with unsaved changes… Restore?" comes up over the
    /// next test. Other documents' records are left alone.
    ///
    /// The record is cleared only once the copy is in place and dated: a
    /// failed fixture keeps it (and says so in the log). With `queue` (the
    /// recovery stores' queue) the clear runs on it, after any write this
    /// process already queued, so such a write can't bring the record back.
    @discardableResult
    static func prepareFreshSample(_ sample: URL, at url: URL, recovery: RecoveryStore,
                                   queue: DispatchQueue? = nil, now: Date = Date()) -> Bool {
        guard !url.hasDirectoryPath else {
            NSLog("Owlink: -OwlinkFreshSample: %@ does not name a file; its recovery record is kept", url.path)
            return false
        }
        let placed = place(sample, named: url.lastPathComponent, in: url.deletingLastPathComponent(),
                           isolated: false, date: now)
        guard placed.outcome == .published else { return false }
        clearRecovery(of: url, in: recovery, queue: queue)
        return true
    }

    private static func clearRecovery(of url: URL, in recovery: RecoveryStore, queue: DispatchQueue?) {
        let paths = Set([url.standardizedFileURL.path, url.resolvingSymlinksInPath().standardizedFileURL.path])
        let clear = { for path in paths { recovery.clear(documentPath: path) } }
        if let queue { queue.sync(execute: clear) } else { clear() }
    }

    // MARK: Exclusive publication into the authorized folder

    private enum Outcome {
        /// Our copy is at the name, which was vacant.
        case published
        /// Something has the name: left as it is, nothing written.
        case occupied
        /// Refused or failed: nothing published, nothing staged left.
        case failed
    }

    private struct Refusal: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
        static func posix(_ what: String, _ code: Int32 = errno) -> Refusal {
            Refusal("\(what): \(String(cString: strerror(code)))")
        }
    }

    /// Copies `sample` to `name` in `directory` (or, `isolated`, to `name`
    /// in a new folder made inside it), dated `date`, without ever
    /// writing outside the folder `directory` was when this began or over
    /// anything in it:
    ///
    /// - `directory` is opened once and bound (`BoundFolder`); everything
    ///   after goes through that descriptor (`openat`, `mkdirat`,
    ///   `renameatx_np`), never through its path again. A folder moved
    ///   away, or a symlink to it pointed elsewhere, before staging
    ///   begins is refused: nothing is written anywhere.
    /// - The name is looked at (no link followed) before anything is
    ///   created; taken, nothing is.
    /// - The bytes go to a hidden staging file (`O_CREAT | O_EXCL |
    ///   O_NOFOLLOW`), held open so its identity can't be reused, and are
    ///   published with `RENAME_EXCL`: a name taken meanwhile (`EEXIST`),
    ///   or a volume that can't do it (`ENOTSUP`), fails closed.
    /// - Cleanup removes only the staging file, and only while the entry
    ///   at its name is still the file created here (device and inode);
    ///   the new folder only if still that folder (and, being removed
    ///   with `AT_REMOVEDIR`, only if empty).
    private static func place(_ sample: URL, named name: String, in directory: URL,
                              isolated: Bool, date: Date?) -> (outcome: Outcome, url: URL?) {
        do {
            guard isSingleComponent(name) else { throw Refusal("\"\(name)\" is not a single file name") }
            // Read first: a sample that can't be read creates nothing.
            let bytes = try Data(contentsOf: sample)
            let docs = try BoundFolder.open(directory)
            defer { close(docs.fd) }
            if !isolated, try Identity.read(docs.fd, name) != nil {
                NSLog("Owlink: %@ already has a %@; it is left as it is", directory.path, name)
                return (.occupied, nil)
            }
            #if DEBUG
            beforeStaging?()
            #endif
            guard docs.stillBound else { throw Refusal("\(directory.path) is no longer the folder it was") }

            // Where the copy goes: the bound folder, or a folder of this
            // launch's own inside it.
            var folder = docs.fd
            var visible = directory.appendingPathComponent(name)
            var keepSubfolder = false
            var subfolder: (name: String, fd: Int32, identity: Identity)?
            defer {
                if let made = subfolder {
                    if !keepSubfolder, (try? Identity.read(docs.fd, made.name)) == made.identity {
                        unlinkat(docs.fd, made.name, AT_REMOVEDIR)
                    }
                    close(made.fd)
                }
            }
            if isolated {
                let sub = "FreshSample-\(UUID().uuidString)"
                // Fails if anything has the name: the folder is new.
                guard mkdirat(docs.fd, sub, 0o755) == 0 else { throw Refusal.posix("mkdir \(sub)") }
                let fd = openat(docs.fd, sub, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard fd >= 0 else { throw Refusal.posix("open \(sub)") }
                guard let identity = Identity.of(fd) else { let code = errno; close(fd); throw Refusal.posix("stat \(sub)", code) }
                subfolder = (sub, fd, identity)
                folder = fd
                visible = directory.appendingPathComponent(sub, isDirectory: true).appendingPathComponent(name)
            }

            let staged = ".fresh-\(UUID().uuidString)-\(name)"
            let sfd = openat(folder, staged, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
            guard sfd >= 0 else { throw Refusal.posix("create \(staged)") }
            // Held open to the end: while it is, no other file can have
            // this device and inode, so the checks below can't be fooled
            // by a reused inode.
            guard let ours = Identity.of(sfd) else { let code = errno; close(sfd); throw Refusal.posix("stat \(staged)", code) }
            var stagedName: String? = staged
            defer {
                if let stagedName, (try? Identity.read(folder, stagedName)) == ours {
                    unlinkat(folder, stagedName, 0)
                }
                close(sfd)
            }
            let written = bytes.withUnsafeBytes { buffer -> Bool in
                var offset = 0
                while offset < buffer.count {
                    let n = write(sfd, buffer.baseAddress! + offset, buffer.count - offset)
                    if n < 0 {
                        if errno == EINTR { continue }
                        return false
                    }
                    offset += n
                }
                return true
            }
            guard written else { throw Refusal.posix("write \(staged)") }
            if let date {
                let t = date.timeIntervalSince1970
                let whole = t.rounded(.down)
                let time = timespec(tv_sec: Int(whole), tv_nsec: Int((t - whole) * 1_000_000_000))
                guard futimens(sfd, [time, time]) == 0 else { throw Refusal.posix("date \(staged)") }
            }
            guard fsync(sfd) == 0 else { throw Refusal.posix("flush \(staged)") }
            #if DEBUG
            afterStaged?()
            #endif
            // Still our file under the staging name: only that is moved.
            guard try Identity.read(folder, staged) == ours else { throw Refusal("the staged copy \(staged) was replaced") }
            guard renameatx_np(folder, staged, folder, name, UInt32(RENAME_EXCL)) == 0 else {
                let code = errno
                if code == EEXIST {
                    NSLog("Owlink: %@ got a %@ meanwhile; it is left as it is", directory.path, name)
                    return (.occupied, nil)
                }
                throw Refusal.posix("publish \(name)", code)
            }
            stagedName = nil
            keepSubfolder = true
            guard try Identity.read(folder, name) == ours else { throw Refusal("\(name) is not the copy that was staged") }
            // The path handed back must lead to the copy. If the folder
            // went elsewhere since it was bound, it doesn't: the copy
            // (ours, in the folder that was authorized) is withdrawn.
            guard try Identity.read(AT_FDCWD, visible.path) == ours else {
                if try Identity.read(folder, name) == ours {
                    unlinkat(folder, name, 0)
                    keepSubfolder = false
                }
                throw Refusal("\(directory.path) is no longer the folder it was")
            }
            return (.published, visible)
        } catch {
            NSLog("Owlink: couldn't put %@ in %@ as %@ (%@); nothing was replaced, and its recovery record is kept",
                  sample.path, directory.path, name, String(describing: error))
            return (.failed, nil)
        }
    }

    /// A folder opened once and bound to where it was asked for, the way
    /// `ImageStore` binds its boundary: the location is resolved once
    /// (`realpath`, so a symlink given for it is followed once), the
    /// given path is opened, and the descriptor's own path (`F_GETPATH`)
    /// must be that resolved path byte for byte, with the entry there (a
    /// final link not followed) the folder held (device and inode).
    private struct BoundFolder {
        let fd: Int32
        /// The resolved path, as bytes.
        let path: [UInt8]
        /// The path asked for (it may go through symlinks).
        let given: String

        static func open(_ url: URL) throws -> BoundFolder {
            let given = url.path
            guard let path = realPath(given) else { throw Refusal.posix("resolve \(given)") }
            let fd = Darwin.open(given, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
            guard fd >= 0 else { throw Refusal.posix("open \(given)") }
            let folder = BoundFolder(fd: fd, path: path, given: given)
            guard folder.atItsPath else {
                close(fd)
                throw Refusal("\(given) changed while it was being opened")
            }
            return folder
        }

        /// The folder held is at the resolved path.
        var atItsPath: Bool {
            var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            guard fcntl(fd, F_GETPATH, &buffer) != -1 else { return false }
            let here = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
            guard here == path, let held = Identity.of(fd) else { return false }
            var info = stat()
            let found = (path.map { CChar(bitPattern: $0) } + [0]).withUnsafeBufferPointer {
                fstatat(AT_FDCWD, $0.baseAddress!, &info, AT_SYMLINK_NOFOLLOW)
            }
            return found == 0 && Identity(info) == held
        }

        /// The folder held is still at the resolved path, and the path
        /// asked for still resolves to it (no symlink on the way was
        /// pointed elsewhere, nothing moved it and took its place).
        var stillBound: Bool {
            guard let now = Self.realPath(given), now == path else { return false }
            return atItsPath
        }

        static func realPath(_ path: String) -> [UInt8]? {
            guard let resolved = Darwin.realpath(path, nil) else { return nil }
            defer { free(resolved) }
            return UnsafeBufferPointer(start: resolved, count: strlen(resolved)).map { UInt8(bitPattern: $0) }
        }
    }

    /// Which file an entry is.
    private struct Identity: Equatable {
        let device: dev_t
        let inode: ino_t

        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
        }

        /// The entry `name` in the folder `directory` has open (a path,
        /// with `AT_FDCWD`), a final link not followed; nil when there is
        /// none.
        static func read(_ directory: Int32, _ name: String) throws -> Identity? {
            var info = stat()
            guard fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                let code = errno
                if code == ENOENT { return nil }
                throw Refusal.posix("stat \(name)", code)
            }
            return Identity(info)
        }

        /// What `fd` has open.
        static func of(_ fd: Int32) -> Identity? {
            var info = stat()
            guard fstat(fd, &info) == 0 else { return nil }
            return Identity(info)
        }
    }

    /// A failed `replaceItemAt` can leave the original moved aside (named
    /// in the error's `NSFileOriginalItemLocationKey`) with nothing at
    /// `url`; this puts it back so the document is never lost. (The key is
    /// documented in NSFileManager.h but not exported as a symbol.)
    static let originalItemLocationKey = "NSFileOriginalItemLocationKey"

    static func restoreOriginalIfRelocated(error: Error, to url: URL, fileManager fm: FileManager = .default) {
        guard !fm.fileExists(atPath: url.path),
              let original = (error as NSError).userInfo[originalItemLocationKey] as? URL,
              fm.fileExists(atPath: original.path) else { return }
        try? fm.moveItem(at: original, to: url)
    }
}

final class DocumentBrowserViewController: UIDocumentBrowserViewController, UIDocumentBrowserViewControllerDelegate {
    /// The window it was made for.
    private let sessionID: String?

    init(sessionID: String? = nil) {
        self.sessionID = sessionID
        super.init(forOpening: TextDocument.browsableTypes)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        delegate = self
        allowsDocumentCreation = true
        allowsPickingMultipleItems = false
        shouldShowFileExtensions = true
        let settings = UIBarButtonItem(image: UIImage(systemName: "gear"), primaryAction: UIAction { [weak self] _ in
            let host = UIHostingSettings.make()
            self?.present(host, animated: true)
        })
        settings.accessibilityIdentifier = "browser.settings"
        additionalTrailingNavigationBarButtonItems = [settings]
    }

    /// See `EditorCommandRouting`: with an editor up, the editor's commands.
    override func target(forAction action: Selector, withSender sender: Any?) -> Any? {
        if let editor = EditorCommandRouting.editor(presentedBy: self), editor.canPerformAction(action, withSender: sender) {
            return editor
        }
        return super.target(forAction: action, withSender: sender)
    }

    /// ⌘, Settings… with no editor up (the window's first moments, before the
    /// document the launch opens is on screen, or a browser with nothing
    /// open): Owlink's Settings, from the first frame, not the system's
    /// ⌘, (which opens the system Settings app). With an editor up,
    /// `target(forAction:)` hands it to the editor's own. The key is claimed
    /// here too (`MenuBar.settingsKey`): a hardware keyboard's first ⌘, can
    /// arrive before the menu bar has been built at all (the iOS 27.2
    /// simulator builds it with the first key event).
    @objc func showSettings() {
        MenuBar.log.notice("Settings… (browser) at \(MenuBar.stamp())")
        var top: UIViewController = self
        while let next = top.presentedViewController, !next.isBeingDismissed, !(next is UIAlertController) { top = next }
        guard !(top is SettingsHost) else { return }
        let host = SettingsHost(rootView: SettingsView())
        host.modalPresentationStyle = .formSheet
        top.present(host, animated: true)
    }

    override var keyCommands: [UIKeyCommand]? {
        (super.keyCommands ?? []) + [MenuBar.settingsKey()]
    }

    /// The menu bar's Help › Keyboard Shortcuts in a window showing the
    /// browser: on top of whatever it shows (HelpCommands). With an editor
    /// up, `target(forAction:)` hands it to the editor.
    @objc func showKeyboardShortcuts(_ sender: Any?) {
        HelpMenu.presentShortcuts(over: self)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // Unsaved text left by a crash or a forced quit (once per launch).
        if presentedViewController == nil { RecoveryOffer.offerLeftovers(from: self) }
    }

    // MARK: Delegate

    /// Where a new document is made before the browser moves it (tests: a folder that can't be written).
    static var newDocumentsFolder = FileManager.default.temporaryDirectory

    func documentBrowser(_ controller: UIDocumentBrowserViewController,
                         didRequestDocumentCreationWithHandler importHandler: @escaping (URL?, ImportMode) -> Void) {
        let dir = Self.newDocumentsFolder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let url = dir.appendingPathComponent(String(localized: "Untitled") + ".txt")
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data().write(to: url)
            importHandler(url, .move)
        } catch {
            // The browser takes this for a cancel and says nothing (a full disk, say).
            importHandler(nil, .none)
            alert(String(localized: "Couldn’t create the document"), error.localizedDescription)
        }
    }

    func documentBrowser(_ controller: UIDocumentBrowserViewController, didPickDocumentsAt urls: [URL]) {
        if let url = urls.first { presentDocument(at: url) }
    }

    func documentBrowser(_ controller: UIDocumentBrowserViewController, didImportDocumentAt source: URL, toDestinationURL dest: URL) {
        presentDocument(at: dest)
    }

    func documentBrowser(_ controller: UIDocumentBrowserViewController, failedToImportDocumentAt url: URL, error: Error?) {
        alert(String(localized: "Couldn’t create the document"), error?.localizedDescription)
    }

    // MARK: Opening

    func open(_ url: URL, importIfNeeded: Bool) {
        if importIfNeeded {
            revealDocument(at: url, importIfNeeded: true) { [weak self] revealed, error in
                if let revealed { self?.presentDocument(at: revealed) } else { self?.alert(String(localized: "Couldn’t open the file"), error?.localizedDescription) }
            }
        } else {
            presentDocument(at: url)
        }
    }

    /// `recovered`: unsaved text to put back (Restore at launch chosen).
    /// This window's scene session, the key `OpenDocuments` uses.
    /// From the start: as the app launches the view may not be in its window yet (iOS 26.0).
    private var windowID: String { sessionID ?? view.window?.windowScene?.session.persistentIdentifier ?? "main" }

    /// Already open in another window (iPad): bring that one forward rather
    /// than open a second copy that would overwrite the first's saves.
    private func isOpenElsewhere(_ url: URL) -> Bool {
        OpenDocuments.openElsewhereForTests?(url) == true || OpenDocuments.otherWindow(having: url, than: windowID) != nil
    }

    private func bringForwardIfOpenElsewhere(_ url: URL) -> Bool {
        if OpenDocuments.openElsewhereForTests?(url) == true { return true }
        guard let session = OpenDocuments.otherWindow(having: url, than: windowID) else { return false }
        UIApplication.shared.requestSceneSessionActivation(session, userActivity: nil, options: nil) { [weak self] error in
            self?.alert(String(localized: "\(url.lastPathComponent) is open in another window"), error.localizedDescription)
        }
        return true
    }

    /// Launch with "Reopen files from last session": opens the last
    /// document quietly. If it can't be opened the record is forgotten and
    /// the browser stays, with no alert.
    func reopenLastDocument(at url: URL) {
        RecoveryOffer.reopenStarted(self)
        presentDocument(at: url, reopening: true)
    }

    /// Documents being read, before their editor is up.
    private(set) var opening = 0

    func presentDocument(at url: URL, binaryOK: Bool = false, recovered: RecoveryRecord? = nil, reopening: Bool = false,
                         expecting: Beneath.FileID? = nil, viewerChecked: Bool = false) {
        // Every way a reopen ends clears the hold on the recovery offer,
        // even with this browser gone, and a reopen that failed forgets
        // the record (and its security scope).
        let window = windowID, me = ObjectIdentifier(self)
        let finishReopen: (Bool) -> Void = { [weak self] opened in
            guard reopening else { return }
            if !opened {
                WindowDocuments.record(window)?.forget(url)
                // Not when another window has it open: the record is that window's now (astra-304).
                if self?.isOpenElsewhere(url) != true { LastOpenDocument.shared.forget(url) }
            }
            if let self {
                RecoveryOffer.reopenFinished(opened: opened, browser: self)
            } else {
                RecoveryOffer.reopenCancelled(me)
            }
        }
        // Restore at launch that ends without an editor: the draft is kept, and the next one is offered.
        let restoreFailed: (String?) -> Void = { [weak self] failure in
            guard let recovered, let self else { return }
            RecoveryOffer.restoreDidNotOpen(recovered, failure: failure, from: self)
        }
        if bringForwardIfOpenElsewhere(url) { finishReopen(false); restoreFailed(nil); return }
        // What the Mac opens in a viewer tab (PDF, image, Office / iWork,
        // .xlsx) opens in a read-only viewer; only the rest is text, and
        // only an unknown binary among it gets the binary notice. A linked
        // note (`expecting`), recovered text or Open Anyway is text already.
        if !viewerChecked, !binaryOK, recovered == nil, expecting == nil {
            FileViewer.present(url, over: self, window: window, reopening: reopening, openText: { [weak self] in
                self?.presentDocument(at: url, viewerChecked: true)
            }) { [weak self] shown in
                if shown { finishReopen(true); return }
                self?.presentDocument(at: url, binaryOK: binaryOK, recovered: recovered, reopening: reopening,
                                      expecting: expecting, viewerChecked: true)
            }
            return
        }
        // A big file: a notice with progress and Cancel while it is read.
        let sheet = OpenProgressSheet.make(for: url)
        #if DEBUG
        sheet?.progress.pauseAfterChunkForChecks = TestLaunch.openPace()
        #endif
        sheet?.show(over: self)
        let afterOpen: (DocumentOpening.Outcome) -> Void = { [weak self] outcome in
            if case .cancelled = outcome { finishReopen(false); restoreFailed(nil); return }
            guard let self else {
                if case .opened(let doc) = outcome {
                    doc.close(completionHandler: nil)
                    doc.discardOpenedCopy()
                }
                finishReopen(false)
                return
            }
            guard case .opened(let doc) = outcome else {
                // A reopen at launch stays quiet when it just fails, but not
                // for a file Owlink refuses as binary: say why it didn't come back.
                // Unsaved text from a crash is offered after the answer: its alert
                // came up first and UIKit refused this one, or it was never offered.
                if reopening {
                    guard case .binary = outcome else { finishReopen(false); return }
                    WindowDocuments.record(window)?.forget(url)
                    if !self.isOpenElsewhere(url) { LastOpenDocument.shared.forget(url) }
                }
                switch outcome {
                case .binary(let plist):
                    let name = url.lastPathComponent
                    let a = UIAlertController(
                        title: plist ? String(localized: "“\(name)” is a binary property list")
                                     : String(localized: "This looks like a binary file"),
                        message: DocumentOpening.binaryAlertMessage(plist: plist, reopening: reopening), preferredStyle: .alert)
                    a.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel) { _ in
                        finishReopen(false)
                        restoreFailed(nil)
                    })
                    a.addAction(UIAlertAction(title: String(localized: "Open as Text"), style: .default) { _ in
                        // The offer waits until this one's editor has closed.
                        if reopening { RecoveryOffer.reopenCancelled(me) }
                        self.presentDocument(at: url, binaryOK: true, recovered: recovered, expecting: expecting)
                    })
                    RecoveryOffer.present(a, self)
                case .refused(let message) where recovered != nil:
                    restoreFailed(message)
                case .refused(let message):
                    self.alert(String(localized: "Couldn’t open \(url.lastPathComponent)"), message)
                default:
                    if recovered != nil { restoreFailed(""); return }
                    self.alert(String(localized: "Couldn’t open \(url.lastPathComponent)"), nil)
                }
                return
            }
            // Opened meanwhile in another window: that one keeps it.
            if self.bringForwardIfOpenElsewhere(url) {
                doc.close(completionHandler: nil)
                finishReopen(false)
                restoreFailed(nil)
                return
            }
            // Unsaved text from a crash: restored if asked for at launch, else offered
            // when the editor appears unless the file already holds it.
            let recovery = EditorViewController.reopenRecovery(for: doc, recovered: recovered)
            let editor = EditorViewController(document: doc, recovery: recovery, windowID: self.windowID)
            // Open in an editor: reopened at the next launch until closed.
            WindowDocuments.remember(doc.fileURL, in: window)
            let nav = EditorNavigationController(rootViewController: editor)
            nav.modalPresentationStyle = .fullScreen
            nav.navigationBar.prefersLargeTitles = false
            self.present(nav, animated: true)
            if recovered != nil { RecoveryOffer.restoreOpened() }
            finishReopen(true)
        }
        opening += 1
        DocumentOpening.open(url, binaryOK: binaryOK, expecting: expecting, offerBinary: true, progress: sheet?.progress) { [weak self] outcome in
            self?.opening -= 1
            if let sheet { sheet.close { afterOpen(outcome) } } else { afterOpen(outcome) }
        }
    }

    private func alert(_ title: String, _ message: String?) {
        let a = UIAlertController(title: title, message: message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: String(localized: "OK"), style: .default))
        present(a, animated: true)
    }
}

import SwiftUI

enum UIHostingSettings {
    static func make() -> UIViewController {
        // SettingsHost: ⌘, sees that Settings is already open.
        let host = SettingsHost(rootView: SettingsView())
        host.modalPresentationStyle = .formSheet
        return host
    }
}

/// How the browser opens a document: the outcome its UI acts on.
@MainActor
enum DocumentOpening {
    enum Outcome {
        case opened(TextDocument)
        /// It looks binary: the browser asks before opening it as text.
        /// `plist`: the bytes start with `bplist00` (a binary property list).
        case binary(plist: Bool)
        /// A linked note that is no longer the file it was checked to be.
        case refused(String)
        /// Cancel was pressed while a big file was read: no document, nothing said.
        case cancelled
        case failed
    }

    /// Tests: each outcome, as it is handed to the browser.
    static var outcomeForTests: ((URL, Outcome) -> Void)?
    /// Tests: a document that was just read, before anything asks whether Cancel was pressed.
    static var readForTests: ((TextDocument) -> Void)?

    /// The binary-file alert's body. Opening it shows it as read-only text
    /// and never saves over it (a save is refused), so the choice is only
    /// whether to look at it.
    static func binaryAlertMessage(plist: Bool, reopening: Bool) -> String {
        var message = plist
            ? String(localized: "Owlink doesn’t edit binary property lists as text. It can show the raw bytes as read-only text; the file is never saved over, and Share sends the file itself. (A text file that begins with “bplist00” is treated the same way.)")
            : String(localized: "Owlink can show it as read-only text. The file is never saved over, and Share sends the file itself.")
        if reopening {
            message = String(localized: "It was open when you last quit, so it wasn’t reopened automatically.") + " " + message
        }
        return message
    }

    /// Opens `url` (`expecting`: see `TextDocument.linkedNote`). A
    /// failure is told apart by what the document's own read found
    /// (`TextDocument.readFailure`): a linked note that is no longer the
    /// file it was checked to be is refused, bytes that look binary are
    /// `.binary` when `offerBinary`. Nothing reads `url` a second time.
    static func open(_ url: URL, binaryOK: Bool, expecting: Beneath.FileID?, offerBinary: Bool = true,
                     progress: LoadProgress? = nil, _ handOver: @escaping (Outcome) -> Void) {
        let done: (Outcome) -> Void = { outcomeForTests?(url, $0); handOver($0) }
        let doc = TextDocument.linkedNote(at: url, expecting: expecting)
        doc.openBinaryAnyway = binaryOK
        doc.loadProgress = progress
        doc.open { ok in
            readForTests?(doc)
            // Cancel pressed: the read stopped, or finished a moment before
            // it was seen. Either way no editor, and nothing is written.
            if progress?.isCancelled == true {
                if ok { doc.close(completionHandler: nil) }
                doc.discardOpenedCopy()
                done(.cancelled)
                return
            }
            if ok { done(.opened(doc)); return }
            // From the read the document made (for a linked note: the one
            // checked descriptor); the path is never read again here.
            switch doc.readFailure {
            case let e as TextDocument.LinkedNoteError:
                done(.refused(e.localizedDescription))
            case TextDocument.OpenError.utf32?:
                done(.refused(TextDocument.OpenError.utf32.localizedDescription))
            case TextDocument.OpenError.directory?:
                done(.refused(TextDocument.OpenError.directory.localizedDescription))
            case TextDocument.OpenError.tooLarge?:
                done(.refused(TextDocument.OpenError.tooLarge.localizedDescription))
            case TextDocument.OpenError.binary? where offerBinary && !binaryOK:
                done(.binary(plist: doc.refusedAsBinaryPlist))
            default:
                done(.failed)
            }
        }
    }
}

/// The editor's navigation controller: the editor decides whether the
/// status bar and home indicator show (hidden in Focus Preview).
/// Opens a note an editor named once that editor has closed (the
/// document browser; tests stand in for it).
@MainActor
protocol LinkedNoteOpener: AnyObject {
    /// `expecting`: the file the note was checked to be, or nil.
    func openLinkedNote(at url: URL, expecting: Beneath.FileID?)
}

extension DocumentBrowserViewController: LinkedNoteOpener {
    func openLinkedNote(at url: URL, expecting: Beneath.FileID?) {
        presentDocument(at: url, expecting: expecting)
    }
}

final class EditorNavigationController: UINavigationController {
    /// See `EditorCommandRouting`: a sheet over the editor (Ask Cedric,
    /// Settings) hands its unhandled commands to its presenter, this
    /// controller, which hands them to the editor it shows.
    override func target(forAction action: Selector, withSender sender: Any?) -> Any? {
        if let editor = topViewController as? EditorViewController, editor.canPerformAction(action, withSender: sender) {
            return editor
        }
        return super.target(forAction: action, withSender: sender)
    }

    /// ⌘, Settings… for the editor and every sheet over it (they hand
    /// their commands to this controller): Owlink's Settings ahead of the
    /// system's ⌘,, which opens the system Settings app, even before the
    /// menu bar has its own (0.5.2 (18)).
    override var keyCommands: [UIKeyCommand]? {
        (super.keyCommands ?? []) + [MenuBar.settingsKey()]
    }

    override var childForStatusBarHidden: UIViewController? { topViewController }
    override var childForHomeIndicatorAutoHidden: UIViewController? { topViewController }
    override var childForScreenEdgesDeferringSystemGestures: UIViewController? { topViewController }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if let owl = (topViewController as? EditorViewController)?.owlSprite,
           owl.superview === view, view.subviews.last !== owl {
            view.bringSubviewToFront(owl)
        }
    }
}

/// Why menu-bar commands need routing to the editor: UIKit sends a key
/// command or menu-bar command to the first responder and up its chain.
/// The editor is the child of a navigation controller the document browser
/// presents. With nothing in the editor first responder (reading, the
/// keyboard hidden, Ask Cedric just closed) the chain starts outside it,
/// and from a sheet over the editor (Ask Cedric, Settings) it goes sheet →
/// presenter (the navigation controller) → browser → window → scene: past
/// the editor, never into it. So ⌘, (Settings…) and the rest did nothing
/// (grayed out in the menu bar), and worked only while Ask Cedric's docked
/// panel, inside the editor, held the keyboard. The navigation controller,
/// the browser and the scene delegate hand such commands to the editor.
@MainActor enum EditorCommandRouting {
    /// The editor `root` (a window's document browser) presents, if any,
    /// and not on its way out.
    static func editor(presentedBy root: UIViewController?) -> EditorViewController? {
        guard let nav = root?.presentedViewController as? UINavigationController, !nav.isBeingDismissed else { return nil }
        return nav.viewControllers.first as? EditorViewController
    }

    /// What the editor's navigation controller shows over the editor: the
    /// topmost presented controller that is on screen and not on its way
    /// out.
    enum Modal: Equatable {
        case none
        /// The Ask Cedric sheet: at half height it leaves the editor in
        /// view, undimmed and in use (the text can keep the keyboard).
        case askCedric
        /// Settings, Open Quickly, Statistics, the share sheet…
        case sheet
        /// An alert (Go to Line, Save / Don't Save…): it takes the keys.
        case alert
    }

    static func modal(over base: UIViewController) -> Modal {
        var top: UIViewController?
        var next = base.presentedViewController
        while let shown = next, !shown.isBeingDismissed, shown.viewIfLoaded?.window != nil {
            top = shown
            next = shown.presentedViewController
        }
        switch top {
        case nil: return .none
        case is UIAlertController: return .alert
        case is AskSheetHost: return .askCedric
        default: return .sheet
        }
    }

    /// Commands that stay available over a sheet other than Ask Cedric:
    /// Settings (it goes on top, or does nothing when it is the sheet), and
    /// Close and Save (Close takes the sheet with the editor; their alerts
    /// go on top of the sheet).
    static let availableOverASheet: Set<Selector> = [
        #selector(EditorViewController.showSettings),
        #selector(EditorViewController.closeDocument),
        #selector(EditorViewController.saveDocument),
    ]

    /// The policy, for the editor's own chain and for the navigation
    /// controller, browser and scene that hand commands to it:
    /// - nothing up: every command;
    /// - Ask Cedric's sheet: every command. The editor is in view and in
    ///   use; what presents goes on top of Ask Cedric (the editor's
    ///   `present`), and Ask Cedric… does nothing (already open);
    /// - another sheet: only `availableOverASheet`;
    /// - an alert: none.
    static func allows(_ action: Selector, over modal: Modal) -> Bool {
        switch modal {
        case .none, .askCedric: return true
        case .sheet: return availableOverASheet.contains(action)
        case .alert: return false
        }
    }

}
