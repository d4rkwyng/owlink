import AppKit
import CedricCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    /// The key window when it can host a new document tab: never a panel
    /// (Ask Cedric, Find), Settings or any other window that doesn't tab.
    /// 0.1.1 (rc1 VM): a file opened while Ask Cedric was key became a tab
    /// inside the panel.
    static var documentKeyWindow: NSWindow? { documentWindow(for: NSApp.keyWindow) }

    /// `window` if a new tab can join it. A detached preview (key after
    /// Detach) stands for its tab's editor window: the new tab joins the
    /// window that owns the preview, never the preview itself.
    static func documentWindow(for window: NSWindow?) -> NSWindow? {
        guard let w = window, !(w is NSPanel) else { return nil }
        if w.tabbingMode != .disallowed { return w }
        let owner = (NSApp.delegate as? AppDelegate)?.tabs.first { $0.previewWindow?.window === w }
        return owner?.window
    }

    private(set) var tabs: [EditorWindowController] = []
    /// PDF viewer tabs (PDFTab.swift), in the same windows' tab groups.
    var pdfTabs: [PDFTabController] = []
    /// Image tabs (ImageTab.swift) and Office / iWork Quick Look tabs
    /// (OfficeTab.swift), likewise. `viewerTabs` is all three (ViewerTabs.swift).
    var imageTabs: [ImageTabController] = []
    var officeTabs: [OfficeTabController] = []
    var certificateTabs: [CertificateTabController] = []
    var zipTabs: [ZipTabController] = []
    var mediaTabs: [MediaTabController] = []
    /// 3D models (ModelTab.swift).
    var modelTabs: [ModelTabController] = []
    let store = SessionStore(directory: SessionStore.defaultDirectory())
    /// The files opened from a zip's list that viewer tabs show.
    private(set) lazy var zipCopies = ZipItemCopies(session: store.directory)
    /// The lock on the session folder this copy owns (astra-286).
    private let instanceLock = SessionInstanceLock()
    /// Viewer tabs whose disk check waits until they are shown (astra-53).
    var deferredViewerReloads = Set<ObjectIdentifier>()

    /// Whether `w` is on screen: the selected tab of its group, or a lone visible window.
    static func isShownWindow(_ w: NSWindow?) -> Bool {
        guard let w else { return false }
        if let g = w.tabGroup, g.windows.count > 1 { return g.selectedWindow === w && !w.isMiniaturized }
        return w.isVisible && !w.isMiniaturized
    }

    /// A viewer tab shown: a disk check put off while it was hidden runs now.
    func viewerTabShown(_ v: any ViewerTab) {
        if deferredViewerReloads.remove(ObjectIdentifier(v)) != nil { v.reloadIfChangedOnDisk() }
    }

    /// Sessions left by earlier second copies, claimed at launch and
    /// opened by `restoreSession`.
    private var claimedSessions: [SessionInstanceLock.Claimed] = []
    private let env = DevEnvironment.values
    /// The trailing save: 1.5 s after the last change (scheduleSessionSave).
    private var sessionTimer: Timer?
    /// The leading save: the first change after a quiet spell, a few ms
    /// on. Armed apart from the trailing one, so later changes never
    /// cancel or postpone it.
    private var leadingSaveTimer: Timer?
    /// What went wrong at launch reading the last session (shown on the
    /// front tab: `noteRecoveryProblem`).
    private var recoveryProblems: [String] = []
    private var recoveryProblemButtons: [(String, () -> Void)] = []
    /// When the last session save started (system uptime).
    private var lastSessionSave: TimeInterval = -.infinity
    /// A first save after a quiet spell is waiting for the first frame.
    private var leadingSaveAfterFirstFrame = false
    private var appearanceObservation: NSKeyValueObservation?
    /// Files handed over before launch finished (Finder, `open`).
    private var pendingOpen: [URL] = []
    private var launched = false
    /// Open Recent rebuild queued (EditorTools.swift).
    var recentRebuildScheduled = false
    /// Set once quitting: windows closed by termination keep their buffers.
    private(set) var terminating = false
    /// File › Reopen Closed Tab (ClosedTabs.swift): closed tabs, newest
    /// last, saved with the session; their unsaved text stays in their
    /// buffer files. `closedTexts` holds the text in memory instead when
    /// session saving is off (the checks).
    var closedTabs: [SessionTab] = []
    /// `cedric -`: the script's temp files whose text only an open tab holds yet.
    private var pipedFiles: [(file: CLIHandoff.Handoff, doc: EditorDocument)] = []

    /// A session save went through: the temp files it made unnecessary go.
    private func removeSavedPipedFiles() {
        pipedFiles.removeAll { piped in
            let open = tabs.contains { $0.doc === piped.doc }
            guard CLIHandoff.stdinTextIsKept(bufferWritten: piped.doc.sessionChangeCount >= 0, tabOpen: open, unsaved: piped.doc.isDirty) else { return false }
            CLIHandoff.remove(piped.file)
            return true
        }
    }

    /// Closed tabs ⇧⌘T couldn't read this run: passed over by the next
    /// ⇧⌘T (so one that stays unreadable doesn't block every older one),
    /// kept on the list with their buffers held. Once every entry has
    /// been passed over, ⇧⌘T tries them again from the newest.
    var closedTabsPassedOver = Set<UUID>()
    /// Files' word goals (the stats popover), from and to the session.
    var fileWordGoals: [FileWordGoal] = []
    /// Words written today, across documents (the stats popover's second ring).
    let dailyWords = DailyWordCounter()
    /// Window › Float on Top, per window (FloatOnTop.swift). The set, not
    /// the live level: full screen changes the level on its own.
    var floatingWindows = Set<ObjectIdentifier>()
    /// Set only through `keepClosedText` / `dropClosedText`, which keep
    /// each entry's revision: a save that wrote an older copy may clear
    /// only that copy, never text kept since (a later close that failed).
    private(set) var closedTexts: [UUID: String] = [:]
    private var closedTextRevision: [UUID: Int] = [:]
    private var closedTextRevisions = 0

    /// Keeps a closed tab's text in memory (its buffer couldn't be written).
    func keepClosedText(_ id: UUID, _ text: String) {
        closedTextRevisions += 1
        closedTexts[id] = text
        closedTextRevision[id] = closedTextRevisions
    }

    func dropClosedText(_ id: UUID) {
        closedTexts[id] = nil
        closedTextRevision[id] = nil
    }

    // MARK: Launch

    func applicationWillFinishLaunching(_ notification: Notification) {
        LaunchTrace.mark("will_finish")
        // A save past the file-size limit fails with an error the save
        // recovers from, instead of SIGXFSZ ending the app mid-write.
        // Caught, not ignored: git and other programs Owlink starts get
        // the default action back.
        DocumentWrite.catchFileSizeSignal()
        DevHooks.configureSessionStore(store)
        claimSessionFolder()
        NSWindow.allowsAutomaticWindowTabbing = true
        dailyWords.onChange = { [weak self] in self?.refreshOpenStatsPopovers() }
        NotificationCenter.default.addObserver(self, selector: #selector(windowExitedFullScreen(_:)),
                                               name: NSWindow.didExitFullScreenNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(noteWindowWillClose(_:)),
                                               name: NSWindow.willCloseNotification, object: nil)
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(handleURL(_:reply:)),
                                                     forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
        rotateCLIToken()
    }

    /// A fresh `cedric` script token every launch (the old one counts for
    /// CLIToken.rotationGrace more, for a script that started this launch).
    /// Not for a test run with its own session folder: that leaves the
    /// user's token alone.
    private func rotateCLIToken() {
        guard DevEnvironment.values["CEDRIC_SESSION_DIR"] == nil else { return }
        Self.previousCLIToken = CLIToken.read(CLIToken.defaultURL)
        Self.cliTokenRotated = Date()
        CLIToken.rotate()
        DispatchQueue.global(qos: .utility).async { CLIHandoff.sweepAuth() }
    }

    nonisolated(unsafe) static var previousCLIToken: String?
    nonisolated(unsafe) static var cliTokenRotated = Date.distantPast

    func applicationDidFinishLaunching(_ notification: Notification) {
        LaunchTrace.mark("did_finish")
        appearanceObservation = NSApp.observe(\.effectiveAppearance) { _, _ in
            Task { @MainActor in NotificationCenter.default.post(name: .cedricAppearanceChanged, object: nil) }
        }
        // The owl hub listens for Cedric › Show Cedric; it must exist
        // before the first toggle (it was created lazily, so with the owl
        // off and only untitled tabs the menu item did nothing). Not needed
        // for the first frame (a tab with the owl on creates it at once).
        AfterFirstFrame.run { _ = OwlHub.shared }
        // Replace in Files' undo copies past 7 days (or the newest 5) go
        // even when no replace follows: after the first frame, off the
        // main thread, on the queue the replaces use.
        // Sparkle, only in a release build set up for updates (Updater.swift):
        // otherwise nothing is loaded and nothing goes to the network.
        AfterFirstFrame.run { Updater.shared.startIfConfigured() }
        // Translocated, on a disk image, or a download outside
        // Applications: offer to move there (MoveToApplications.swift).
        AfterFirstFrame.run { MoveToApplications.offerIfNeeded() }
        AfterFirstFrame.run {
            let store = ReplaceInFiles.store
            ReplaceInFiles.queue.async { store.pruneAtLaunch() }
        }
        AfterFirstFrame.run { OverwrittenVersions.pruneInBackground() }
        if env["CEDRIC_NO_RESTORE"] != "1" { restoreSession() }
        LaunchTrace.mark("restored")
        var toOpen = pendingOpen
        if let list = env["CEDRIC_OPEN"], !list.isEmpty {
            toOpen += list.split(separator: ":").map { URL(fileURLWithPath: String($0)) }
        }
        openFromOutside(toOpen)
        pendingOpen = []
        // A big file still reading: its tab is the launch's window.
        if tabs.isEmpty && viewerTabs.isEmpty && backgroundOpens.isEmpty { newTab(nil) }
        schedulePendingRestore()
        LaunchTrace.mark("tabs_ready")
        recentMenu?.delegate = self
        scheduleRecentMenuRebuild()
        launched = true
        DevHooks.afterLaunch(self)
        LaunchTrace.afterLaunch(self)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard launched else { pendingOpen += urls; return }
        openFromOutside(urls)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { newTab(nil) }
        return true
    }

    /// AppKit asks once no window at all is left (Settings, About and the
    /// like included). Closing the last document tab quits on its own
    /// (`quitAfterLastClose`), whatever auxiliary windows are open; this
    /// covers, say, Settings closed last after the setting was turned on.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        quitsOnLastClose && tabs.isEmpty && viewerTabs.isEmpty
    }

    /// No "save changes?" on quit: unsaved text is kept in the session and
    /// comes back as open tabs next launch, reopen on or off (with it off,
    /// only clean files go to Reopen Closed Tab: SessionReopenPolicy.plan).
    /// Unless that save fails: then the app stays open (`prepareToQuit`).
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Closing the last window already saved (quitAfterLastClose / a
        // last-window terminate started from windowShouldClose).
        if !terminating, !prepareToQuit() { return .terminateCancel }
        // An AI settings change is already saved when it is made; this only lets an engine switch
        // that is still running finish, for at most two seconds, then the quit goes on.
        if AISettingsSection.applier.isBusy {
            Task { @MainActor in
                _ = await AISettingsSection.applier.idle(timeout: SettingsQuit.engineSwitchWaitSeconds)
                sender.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        }
        return .terminateNow
    }

    /// The quit path: the session (unsaved buffers included) written and
    /// waited for, `cedric -w` waiters released.
    /// An open stats popover follows today's count (the ring, not a recount
    /// of the document on the keystroke path).
    func refreshOpenStatsPopovers() {
        for tab in tabs where tab.editing.statsPopover?.popover.isShown == true {
            tab.editing.statsPopover?.refresh()
        }
    }

    /// False, with the app left open, when the session (unsaved text
    /// included) couldn't be written and the user didn't choose to quit
    /// anyway (`askAfterFailedQuitSave`).
    private func prepareToQuit() -> Bool {
        // Replace in Files' disk writes under way finish first.
        ReplaceInFiles.waitForWrites()
        // The last words of the day, if typing hadn't paused yet.
        tabs.forEach { $0.commitDailyWords() }
        // The whole session, whatever Reopen files from last session says:
        // launch decides what comes back (SessionReopenPolicy.plan; with it
        // off, files go to Reopen Closed Tab there and unsaved text reopens).
        // Waits for the queued writes, then writes every unsaved text not
        // yet on disk again (one whose earlier write failed included).
        while let failure = saveSession(sync: true, quitting: true) {
            FileHandle.standardError.write(Data("session: quit save failed: \(failure)\n".utf8))
            let choice = askAfterFailedQuitSave(failure)
            let plan = SessionSaveTiming.afterFailedQuitSave(choice)
            if plan.showBackupNotice { noteSessionSave(failure: failure, immediate: true) }
            if plan.rearmRetry { retrySessionSaveLater() }
            switch choice {
            case .retry: continue
            case .quitAnyway: break
            case .keepOpen: return false
            case .saveAs:
                if let t = firstUnsavedTab() {
                    t.window?.makeKeyAndOrderFront(nil)
                    DispatchQueue.main.async { _ = t.saveAs() }
                } else if let c = closedTabs.last(where: { closedTexts[$0.id] != nil }) {
                    // Only a closed tab's text kept in memory is at risk:
                    // reopen it (from memory) and Save As that.
                    saveAsClosedTab(c.id, path: c.path)
                }
                return false
            }
            break
        }
        releaseAllWaiters()
        failPendingBackgroundOpens()
        // Copies of zipped files that no tab, open or closed, shows any more.
        if store.hold == nil {
            zipCopies.prune(keeping: viewerTabs.map(\.fileURL.path) + closedTabs.compactMap(\.path) + pendingRestore.compactMap(\.tab.path))
        }
        terminating = true
        sessionTimer?.invalidate()
        leadingSaveTimer?.invalidate()
        return true
    }

    typealias QuitSaveChoice = SessionSaveTiming.QuitSaveChoice
    /// Check builds: answers the alert instead of the user.
    static var checkQuitSaveChoice: ((String) -> QuitSaveChoice)?

    /// The tab whose unsaved text is in most danger: the first with any.
    private func firstUnsavedTab() -> EditorWindowController? {
        tabs.first { $0.doc.isDirty || $0.doc.fileURL == nil && ($0.textView.textStorage?.length ?? 0) > 0 }
    }

    /// Quitting, the session couldn't be written: say so and let the user
    /// keep Owlink open (the default), Save As, try again, or quit anyway.
    private func askAfterFailedQuitSave(_ failure: String) -> QuitSaveChoice {
        if DevEnvironment.checksEnabled {
            let choice = Self.checkQuitSaveChoice?(failure)
                ?? env["CEDRIC_TEST_QUIT_SAVE_CHOICE"].flatMap(QuitSaveChoice.init(rawValue:))
            if let choice {
                print("quit: session save failed, choice=\(choice.rawValue)")
                fflush(stdout)
                return choice
            }
        }
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = String(localized: "Owlink couldn’t save your unsaved work")
        alert.informativeText = String(localized: "Its session couldn’t be written: \(failure)\n\nIf you quit now, unsaved text may be lost. Keep Owlink open and save your tabs with File › Save As…, or try again.")
        alert.addButton(withTitle: String(localized: "Keep Owlink Open"))
        alert.addButton(withTitle: String(localized: "Save As…"))
        alert.addButton(withTitle: String(localized: "Try Again"))
        let quit = alert.addButton(withTitle: String(localized: "Quit Anyway"))
        quit.hasDestructiveAction = true
        switch alert.runModal() {
        case .alertSecondButtonReturn: return .saveAs
        case .alertThirdButtonReturn: return .retry
        case NSApplication.ModalResponse(rawValue: NSApplication.ModalResponse.alertThirdButtonReturn.rawValue + 1): return .quitAnyway
        default: return .keepOpen
        }
    }

    /// Settings › "Quit when the last window closes", once launch is done
    /// (an alert for a file that failed to open closes before any tab
    /// exists) and not while restored tabs are still to be built. The
    /// dev hooks drive tabs open and shut, so it is off under them unless
    /// CEDRIC_TEST_QUIT_ON_LAST_CLOSE=1.
    var quitsOnLastClose: Bool {
        lastCloseMayQuit && DevHooks.allowsQuitOnLastClose && Settings.shared.quitWhenLastWindowCloses
    }

    /// Nothing still to come that a last close would throw away: launch
    /// done, restored tabs built, no big file reading in the background
    /// (its tab is on its way: closing the only other tab must not quit).
    var lastCloseMayQuit: Bool {
        launched && !terminating && pendingRestore.isEmpty && backgroundOpens.isEmpty
    }

    /// The document tabs' windows other than `window` (text and viewer tabs:
    /// PDF, image, Office;
    /// detached previews, Settings, panels and the owl don't count).
    private func otherDocumentWindows(than window: NSWindow?) -> Int {
        (tabs.compactMap(\.window) + viewerTabs.compactMap(\.window)).filter { $0 !== window }.count
    }

    /// A document tab is closing (its views still intact): whether it is
    /// the last one, so the app quits once it has closed. Ask before the
    /// tab leaves `tabs`/`viewerTabs`.
    func isClosingLastDocument(_ window: NSWindow?) -> Bool {
        quitsOnLastClose && otherDocumentWindows(than: window) == 0
    }

    /// The last document tab has closed: only a fallback (windowShouldClose
    /// / Close Window usually quit first, while the tabs were still open).
    func quitAfterLastClose() {
        guard prepareToQuit() else { return }
        DispatchQueue.main.async { NSApp.terminate(nil) }
    }

    /// Close Window (⇧⌘W) and the traffic-light / last-tab close, when that
    /// close will quit the app: save the session while the tabs are still
    /// open, then terminate instead of tearing them down one by one. With
    /// reopen off too: launch then parks the files and reopens unsaved
    /// text (SessionReopenPolicy.plan), where hot-closing each tab would
    /// leave that text to the closed list's 30-day / 100-tab limits.
    /// Returns `false` when the close should be cancelled because quit is
    /// already under way.
    func shouldCloseDocumentWindow(_ window: NSWindow) -> Bool? {
        guard !terminating else { return false }
        guard quitsOnLastClose else { return nil }
        let onlyGroup = windowGroups().count == 1
        let lastTab = otherDocumentWindows(than: window) == 0
        if onlyGroup, lastTab || isClosingWholeWindow(window) {
            // The session couldn't be saved: nothing closes.
            guard prepareToQuit() else { return false }
            DispatchQueue.main.async { NSApp.terminate(nil) }
            return false
        }
        return nil
    }

    /// File › Close Window (⇧⌘W): every tab in this window. On a
    /// quit-causing last window, terminate with the session already saved.
    func closeDocumentWindows(in window: NSWindow) {
        if quitsOnLastClose, windowGroups().count == 1 {
            guard prepareToQuit() else { return }
            DispatchQueue.main.async { NSApp.terminate(nil) }
            return
        }
        for win in window.tabbedWindows ?? [window] { win.performClose(nil) }
    }

    /// The red close button on a tabbed window closes the whole group;
    /// a tab's own close, or ⌘W, closes only that tab. AppKit closes the
    /// group only for a real click (performClick closes just the front
    /// tab), and every tab's windowShouldClose
    /// then sees that click as the current event (session-check step 8d).
    /// Known gap: if this ever missed it, the group's other tabs would be
    /// hot-closed onto the closed list before the last one quits.
    private func isClosingWholeWindow(_ window: NSWindow) -> Bool {
        let group = window.tabbedWindows ?? [window]
        guard group.count > 1 else { return false }
        guard let event = NSApp.currentEvent,
              event.type == .leftMouseUp || event.type == .leftMouseDown,
              let btn = window.standardWindowButton(.closeButton) else { return false }
        return btn.bounds.contains(btn.convert(event.locationInWindow, from: nil))
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        // Left open across local midnight: today's ring starts at zero.
        dailyWords.rollToNow()
        // The tabs on screen are checked now; a hidden tab only marks
        // itself stale and is checked when it is shown, as for its file
        // watcher, so coming back never reads and decodes every changed
        // tab, hidden ones included, before the window responds (astra-53).
        // A big file is read again off the main thread, as when its
        // window becomes key.
        var hiddenFileGone = false
        for t in tabs {
            guard ActivationReload.action(isShown: t.isShownTab) == .checkNow else {
                t.diskCheckPending = true
                // A deleted file's text lives only in this tab: get it into a session buffer.
                if !t.doc.missingOnDisk, let url = t.doc.fileURL, !FileManager.default.fileExists(atPath: url.path) { hiddenFileGone = true }
                continue
            }
            let size = t.doc.fileURL.flatMap { DiskStamp.of($0)?.size }.map(Int64.init)
            t.reloadIfChangedOnDisk(inBackground: DiskReloadPolicy.readsInBackground(fileSize: size))
        }
        for v in viewerTabs {
            if ActivationReload.action(isShown: Self.isShownWindow(v.window)) == .checkNow { v.reloadIfChangedOnDisk() } else { deferredViewerReloads.insert(ObjectIdentifier(v)) }
        }
        if hiddenFileGone { scheduleSessionSave() }
        tabs.forEach { $0.gitState?.scheduleRefresh() }
    }

    /// `cedric://open?path=/abs/file&line=12` (the command-line launcher)
    /// and `cedric://open?untitled=<temp file>` (stdin: opened as a new
    /// untitled tab, then the temp file is deleted).
    ///
    /// Any app or web page can send a cedric:// URL, so (CLIHandoff,
    /// CLIToken in CedricCore): the `cedric` script adds `auth=`, a 0600
    /// temp file holding a secret only this user can read (rotated at
    /// every launch). Without it, `untitled=` and `wait=` are
    /// refused and `path=` asks first ("Open … requested by a link?", one
    /// question at a time). A file is deleted only if it is the script's
    /// own temp file (cedric-stdin.* / cedric-wait.* in the user's temp
    /// folder, checked after resolving `..` and symlinks, on an O_NOFOLLOW
    /// descriptor: regular, one link, this user's) and still the same
    /// inode when it is deleted.
    @objc func handleURL(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let s = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue,
              let comps = URLComponents(string: s), comps.scheme == "cedric" else { return }
        let q = Dictionary((comps.queryItems ?? []).compactMap { i in i.value.map { (i.name, $0) } }, uniquingKeysWith: { a, _ in a })
        // The script's token comes in a hand-off file (`auth=`), read once
        // and deleted; never on the command line (`token=` is ignored).
        let given = q["auth"].flatMap { CLIHandoff.takeAuth($0) }
        let trusted = CLIToken.matches(given, CLIToken.ensure())
            || (Date().timeIntervalSince(Self.cliTokenRotated) < CLIToken.rotationGrace && CLIToken.matches(given, Self.previousCLIToken))
        if let raw = q["path"] {
            // Absolute by its first byte: "/" then a combining mark is one
            // Swift character, which a text test refused as relative.
            guard raw.utf8.first == 0x2f else { refuseURL("path isn’t absolute"); return }
            let path = (raw as NSString).standardizingPath
            if trusted {
                openFromURL(path, q)
            } else {
                askToOpenFromLink(path, q)
                return
            }
        } else if let tmp = q["untitled"] {
            guard trusted else { refuseURL("untitled= without the cedric script’s token"); return }
            guard let h = CLIHandoff.inspect(tmp, kind: .stdin, read: true) else {
                refuseURL("untitled= isn’t the cedric script’s temp file: \(tmp)")
                return
            }
            // The read failed (not an empty file): the temp copy may be the only one, so it is kept and the user is told.
            guard let data = h.data else {
                NSApp.activate(ignoringOtherApps: true)
                let a = NSAlert()
                a.messageText = String(localized: "Owlink couldn’t read the text piped to it.")
                a.informativeText = String(localized: "Reading it failed. The data is kept at \(h.url.path); open it with File › Open or Open as Hex.")
                a.runModal()
                return
            }
            let decoded = TextCodec.decode(data, as: nil)
            if let d = decoded {
                let doc = newDocument()
                doc.apply(d)
                doc.languageChoice = .untitled(content: d.text)
                makeTab(doc, text: d.text)
                doc.markDirtyFromSession()
                tabs.last?.updateTitle()
            } else {
                // The temp copy is the only copy for a one-shot producer: keep it and say where.
                NSApp.activate(ignoringOtherApps: true)
                let a = NSAlert()
                a.messageText = String(localized: "Owlink couldn’t read the text piped to it.")
                a.informativeText = String(localized: "It isn’t valid in any encoding Owlink detects. The data is kept at \(h.url.path); open it with File › Open or Open as Hex.")
                a.runModal()
            }
            // Kept until the session holds the tab's text too: until then a crash would lose the only copy.
            if CLIHandoff.removesStdinTempFile(tabTookText: decoded != nil) {
                if let doc = tabs.last?.doc, !data.isEmpty, env["CEDRIC_NO_SESSION_SAVE"] != "1" {
                    pipedFiles.append((h, doc))
                    scheduleSessionSave()
                } else {
                    CLIHandoff.remove(h)
                }
            }
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    /// The last cedric:// refusal's reason (the checks read it).
    static var lastURLRefusal: String?

    private func refuseURL(_ why: String) {
        Self.lastURLRefusal = why
        FileHandle.standardError.write(Data((CLIToken.refusal(why, secret: CLIToken.ensure()) + "\n").utf8))
    }

    /// A tokenless `path=` (a link, not the cedric script): ask, one at a time; never with `wait=`.
    private func askToOpenFromLink(_ path: String, _ q: [String: String]) {
        guard !Self.askingAboutLink else { refuseURL("a link is already being asked about"); return }
        if Self.linkAnswerForChecks == false { refuseURL(CLIToken.declined + path); return }
        Self.askingAboutLink = true
        defer { Self.askingAboutLink = false }
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        // The full path, so a link to ~/.ssh/config reads as exactly that;
        // bidi and control characters shown as escapes so they can't disguise it.
        let shown = PromptText.visible(path)
        a.messageText = String(localized: "Open “\(shown)” requested by a link?")
        a.informativeText = String(localized: "Another app or a web page asked Owlink to open this file. Open it only if you expected this.")
        a.addButton(withTitle: String(localized: "Open"))
        a.addButton(withTitle: String(localized: "Cancel"))
        guard a.runModal() == .alertFirstButtonReturn else { refuseURL(CLIToken.declined + path); return }
        var q = q
        q["wait"] = nil
        openFromURL(path, q)
    }

    private static var askingAboutLink = false
    /// The checks' answer to the question (set in-process by DevChecks only; nil: ask).
    static var linkAnswerForChecks: Bool?

    private func openFromURL(_ path: String, _ q: [String: String]) {
        let url = URL(fileURLWithPath: path)
        // `cedric some/dir`: the folder sidebar. A folder has no tab to wait
        // for, so `cedric -w some/dir` returns at once: its marker goes now
        // (the script waits only for files, documented as "each file's tab").
        if Self.isFolder(url.standardizedFileURL) {
            open(url)
            if let marker = q["wait"], let h = CLIHandoff.inspect(marker, kind: .wait) { CLIHandoff.remove(h) }
            return
        }
        let line = q["line"].flatMap(Int.init).map { max(1, $0) }
        let col = q["col"].flatMap(Int.init).map { max(1, $0) } ?? 1
        // The file's tab, now or (a big file read in the background) when it is ready.
        let arrived: (EditorWindowController) -> Void = { [weak self] tab in
            if let line { tab.goToLine(line, column: col) }
            // `cedric -w`: the script waits until this marker file goes.
            if let marker = q["wait"] { self?.addWaiter(marker, for: tab) }
        }
        // No tab after all (unreadable, gone before it was read): the
        // script stops waiting rather than hang.
        let failed = {
            if let marker = q["wait"], let h = CLIHandoff.inspect(marker, kind: .wait) { CLIHandoff.remove(h) }
        }
        let pendingStd = url.standardizedFileURL
        restorePendingTab(for: pendingStd)
        // Already open, being read in the background, or on disk: reuse the
        // existing tab (including an unsaved new-file draft for this path) or
        // open from disk, even if a background-opened file is gone meanwhile.
        if tabs.contains(where: { $0.doc.fileURL?.standardizedFileURL == pendingStd })
            || backgroundOpens[pendingStd] != nil
            || FileManager.default.fileExists(atPath: path) {
            openFromOutside(url, then: arrived, failed: failed)
        } else {
            // A new file: an empty tab that saves there.
            let doc = EditorDocument(fileURL: url, untitledName: url.lastPathComponent)
            doc.languageChoice = .forFile(named: url.lastPathComponent, content: "")
            let tab = makeTab(doc, text: "")
            doc.markDirtyFromSession()
            tab.updateTitle()
            arrived(tab)
        }
        let std = url.standardizedFileURL
        guard !tabs.contains(where: { $0.doc.fileURL?.standardizedFileURL == std }), backgroundOpens[std] == nil else { return }
        // A PDF: `cedric file.pdf:3` opens it at page 3; -w waits for its tab.
        if let pdf = pdfTab(for: url) {
            if let line { pdf.goToPage(OneBased.index(line, count: Int.max)) }
            if let marker = q["wait"] { addWaiter(marker, forID: pdf.id) }
        } else if let viewer = viewerTab(for: url), let marker = q["wait"] {
            // An image or Office tab: -w waits for it too.
            addWaiter(marker, forID: viewer.id)
        }
    }

    // MARK: Tabs

    func newDocument() -> EditorDocument {
        // The lowest free number among the untitled tabs open now (not a
        // counter that only grows: that gave "Untitled 3" with none open).
        let open = tabs.filter { $0.doc.fileURL == nil }.map(\.doc.untitledName)
        let name = UntitledNames.next(open: open, base: String(localized: "Untitled"))
        return EditorDocument(untitledName: name)
    }

    @discardableResult
    func makeTab(_ doc: EditorDocument, text: String, in group: NSWindow? = nil, newWindow: Bool = false, show: Bool = true,
                 tabIndex: Int? = nil, prepared: EditorWindowController.PreparedText? = nil) -> EditorWindowController {
        let tab = OpenSignpost.interval("tab init") { EditorWindowController(doc: doc, text: text, prepared: prepared) }
        if let path = doc.fileURL?.path { tab.editing.wordGoal = FileWordGoals.goal(for: path, in: fileWordGoals) }
        tab.onChange = { [weak self] _ in self?.scheduleSessionSave() }
        tab.onClose = { [weak self] t in
            self?.releaseWaiters(for: t.doc.id)
            // A compare still reading for this tab is dropped with it.
            _ = self?.compareJobs.cancel(key: t.doc.id)
            guard let self, !self.terminating else { return }
            let last = self.isClosingLastDocument(t.window)
            self.tabs.removeAll { $0 === t }
            // Hot close: remembered for Reopen Closed Tab, unsaved text and all.
            self.rememberClosed(t)
            // The last document window: quit. Only a fallback, for a close
            // that skipped windowShouldClose (shouldCloseDocumentWindow
            // already terminated with the tabs still open, reopen on or
            // off); this tab was hot-closed above and stays closed.
            if last { self.quitAfterLastClose() }
        }
        tabs.append(tab)
        // Checks: every tab as it is registered, before it is shown.
        if DevEnvironment.checksEnabled { Self.tabMadeForChecks?(tab) }
        guard let window = tab.window else { return tab }
        let host = newWindow ? nil : group ?? Self.documentKeyWindow ?? tabs.dropLast().last?.window
        if let tabIndex, let host = group, host !== window, let tg = host.tabGroup {
            // A restored tab built after launch: its saved place in the tab bar.
            tg.insertWindow(window, at: min(tabIndex, tg.windows.count))
            adoptFloat(of: host, for: window)
        } else if let host, host !== window, host.isVisible {
            OpenSignpost.interval("addTabbedWindow") { host.addTabbedWindow(window, ordered: .above) }
            adoptFloat(of: host, for: window)
        } else {
            window.center()
        }
        PerfTrace.mark("tab_built")
        if show {
            // File › New Window: on its own, or AppKit makes it a tab of the window in front.
            OpenSignpost.interval("makeKeyAndOrderFront") {
                if newWindow { orderInAlone(window) } else { window.makeKeyAndOrderFront(nil) }
            }
            // A check (and a launch that never becomes key) still has this
            // tab current once it is ordered front. The bar was refreshed
            // earlier, while it was not, so its buttons stayed disabled.
            tab.contextBar?.refreshStates()
        }
        PerfTrace.mark("order_front")
        scheduleSessionSave()
        return tab
    }

    @objc func newTab(_ sender: Any?) {
        makeTab(newDocument(), text: "")
    }

    @objc func newWindow(_ sender: Any?) {
        makeTab(newDocument(), text: "", newWindow: true)
    }

    /// The "+" in the tab bar.
    @objc func newWindowForTab(_ sender: Any?) { newTab(sender) }

    @objc func openDocument(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        if let dir = currentTab?.doc.fileURL?.deletingLastPathComponent() { panel.directoryURL = dir }
        guard panel.runModal() == .OK else { return }
        openFromOutside(panel.urls)
    }

    /// Set while the command palette validates the whole menu, or the
    /// Context Bar its buttons, in one go (nothing changes windows in
    /// between): the current tab and viewer tab are worked out once, not
    /// once per menu item. Without a key
    /// window that is a window-server round trip (orderedWindows) each.
    var validationPass: (tab: EditorWindowController?, viewer: (any ViewerTab)?)?

    /// Inside a pass already: that one stands (its end clears it).
    func withValidationPass<T>(_ body: () -> T) -> T {
        guard validationPass == nil else { return body() }
        let viewer = currentViewerTab
        let tab = currentTab
        validationPass = (tab, viewer)
        defer { validationPass = nil }
        return body()
    }

    var currentTab: EditorWindowController? {
        if let pass = validationPass { return pass.tab }
        // A detached preview's window: its tab (View › Attach Preview).
        if let key = NSApp.keyWindow, let t = tabs.first(where: { $0.previewWindow?.window === key }) { return t }
        // A viewer tab (PDF, image, Office) in front: no text tab is current (the editor's commands are off).
        if currentViewerTab != nil { return nil }
        if let t = tabs.first(where: { $0.window === NSApp.keyWindow }) { return t }
        if let t = tabs.first(where: { $0.window === NSApp.mainWindow }) { return t }
        // Not active (launched from a script, screen locked): the
        // frontmost tab. The owl check (CEDRIC_OWL_ASSUME_VISIBLE) may
        // run with no window ordered in; it falls back to the newest tab.
        let assumeVisible = OwlController.assumeVisible
        guard (NSApp.keyWindow == nil && NSApp.mainWindow == nil) || assumeVisible else { return nil }
        for w in NSApp.orderedWindows {
            if let t = tabs.first(where: { $0.window === w }) { return t }
        }
        return assumeVisible ? tabs.last : nil
    }

    /// Opens a file in a new tab, or focuses the tab that has it. An empty,
    /// untouched untitled tab is replaced, as in Notepad++.
    /// The last file refused as special (for checks).
    static var lastSpecialRefusal: String?

    func refuseSpecialFile(_ url: URL, _ kind: String) {
        let text = String(localized: "“\(url.lastPathComponent)” is \(kind), not a regular file, so Owlink won’t open it.")
        Self.lastSpecialRefusal = text
        if DevEnvironment.values["CEDRIC_CHECK"] != nil { print("check: note: \(text)"); return }
        let a = NSAlert()
        a.messageText = text
        if let w = NSApp.keyWindow, w.attachedSheet == nil { a.beginSheetModal(for: w) } else { a.runModal() }
    }

    /// Opens a file. `background`: a text file of `backgroundOpenBytes`
    /// or more is read, decoded and indexed off the main thread, and its
    /// tab appears only when the text is ready (`then` runs with it), so
    /// there is never a half-loaded tab to edit, save or close; this
    /// returns nil for it. Otherwise the tab is made at once and returned
    /// (and `then` runs with it too). `failed` runs instead if the file
    /// can't be opened as text (now, or when read in the background).
    @discardableResult
    func open(_ url: URL, asText: Bool = false, background: Bool = false,
              then: ((EditorWindowController) -> Void)? = nil, failed: (() -> Void)? = nil) -> EditorWindowController? {
        let std = url.standardizedFileURL
        // A folder (dropped on the Dock icon, `owlink dir`): the folder sidebar.
        if Self.isFolder(std) { openFolder(std); return nil }
        // A pipe, device or socket: refused before a byte is read (a FIFO
        // would block forever, /dev/zero never ends).
        if let kind = SpecialFile.kind(atPath: std.path) {
            // First: `cedric -w` waits no longer (astra-28), whatever happens to the alert.
            failed?()
            refuseSpecialFile(std, kind)
            return nil
        }
        restorePendingTab(for: std)
        // Open as Text on a 3D model: its text opens beside the model's tab.
        if let existing = viewerTab(for: std), !(asText && existing is ModelTabController) {
            existing.window?.makeKeyAndOrderFront(nil)
            return nil
        }
        // By its name, or the same file by another one (a link to it, other capitals: astra-191).
        if let existing = tabs.first(where: { $0.doc.fileURL?.standardizedFileURL == std })
            ?? SameFile.index(of: std, among: tabs.map { ($0.doc.fileURL, $0.doc.diskStamp.identity) }).map({ tabs[$0] }) {
            existing.window?.makeKeyAndOrderFront(nil)
            then?(existing)
            return existing
        }
        // Already being read in the background: one tab when it is ready.
        if let pending = backgroundOpens[std] {
            if let then { pending.thens.append(then) }
            if let failed { pending.failures.append(failed) }
            return nil
        }
        // A PDF (by its first bytes, or its name) opens in a viewer tab.
        if !asText {
            switch OpenSignpost.interval("DocumentKind.detect", { DocumentKind.detect(url: std) }) {
            case .pdf: openPDF(std); return nil
            // An image (by its signature, or its name) in an image tab; SVG stays text.
            case .image: openImage(std); return nil
            // Word, Excel, PowerPoint, Pages, Numbers, Keynote, RTFD: Quick Look.
            case .office: openOffice(std); return nil
            // A binary (DER) certificate or PKCS#7 bundle: a read-only certificate tab.
            case .certificate: openCertificate(std); return nil
            // Any other zip: a read-only list of what is in it, with Extract.
            case .archive: openZip(std); return nil
            // Audio and video: a player tab.
            case .media: openMedia(std); return nil
            // STL, 3MF: a 3D tab.
            case .model: openModel(std); return nil
            case .text: break
            }
        }
        if background, let size = OpenSignpost.interval("file size", { (try? std.resourceValues(forKeys: [.fileSizeKey]))?.fileSize }),
           size >= Self.backgroundOpenBytes {
            openInBackground(std, then: then, failed: failed)
            return nil
        }
        do {
            // The text goes into the tab's storage (a copy) and is let go.
            let (d, mod) = try OpenSignpost.interval("EditorDocument.read") { try EditorDocument.read(std, shareBytes: true, forOpen: true) }
            PerfTrace.mark("read_decode")
            let language = OpenSignpost.interval("LanguageChoice") { LanguageChoice.forFile(named: std.lastPathComponent, content: d.text) }
            PerfTrace.mark("detect_language")
            let certificate = OpenSignpost.interval("certificate sniff") { Certificates.isCertificateText(d.text, fileName: std.lastPathComponent) }
            let tab = OpenSignpost.interval("showRead") { showRead(std, d, mod, language: language, certificate: certificate, prepared: nil) }
            then?(tab)
            return tab
        } catch {
            failed?()
            NSAlert(error: error).runModal()
            return nil
        }
    }

    /// A file read (on the main thread or off it): its tab.
    private func showRead(_ std: URL, _ d: DecodedText, _ mod: DiskStamp?, language: LanguageChoice, certificate: Bool,
                          prepared: EditorWindowController.PreparedText?, in group: NSWindow? = nil) -> EditorWindowController {
        let doc = EditorDocument(fileURL: std, untitledName: std.lastPathComponent)
        doc.apply(d)
        doc.noteDisk(mod)
        doc.languageChoice = language
        let blank = tabs.count == 1 && tabs[0].doc.fileURL == nil && !tabs[0].doc.isDirty && tabs[0].text.isEmpty ? tabs[0] : nil
        // A binary file: nothing shown until Open Anyway (BinaryFile.swift).
        let tab = OpenSignpost.interval("makeTab") { makeTab(doc, text: d.looksBinary ? "" : d.text, in: group, prepared: d.looksBinary ? nil : prepared) }
        if d.looksBinary { OpenSignpost.interval("holdBinary") { tab.holdBinary(d.text) } }
        blank?.window?.close()
        OpenSignpost.interval("owl activity") { OwlHub.shared.documentOpened(tab) }
        OpenSignpost.interval("owl quarantine") { tab.readQuarantineForOwl() }
        OpenSignpost.interval("noteRecent") { noteRecent(std) }
        // A certificate file (or PEM text): the Certificate panel beside it, a turn later.
        if certificate, !CertificatePanel.closedByUser {
            DispatchQueue.main.async { [weak tab] in
                guard let tab, tab.previewPane == nil, !tab.extrasPaused, tab.showsCertificatePanel else { return }
                tab.togglePreview()
            }
        }
        return tab
    }

    // MARK: Background open

    /// Text files this big (bytes) open in the background (`open`'s
    /// `background`): a 1 GB log took 2.8 s to decode on the main thread.
    static let backgroundOpenBytes = LoadProgress.showBytes

    /// A file being read off the main thread (or waiting its turn), and
    /// what waits for its tab: `thens` with the tab, `failures` if none
    /// comes (unreadable, gone, quitting), e.g. a `cedric -w` marker.
    @MainActor final class BackgroundOpen {
        var thens: [(EditorWindowController) -> Void] = []
        var failures: [() -> Void] = []
        /// How far the read has got, and Cancel (shared with the reading thread).
        let progress = LoadProgress()
        /// The file's size when it was queued (for the notice).
        var size = 0
        /// The window it was opened from: its tab goes there, whichever is in front when it is ready (astra-427).
        weak var window: NSWindow?
        /// The notice with the progress bar and Cancel, once the read starts.
        var panel: OpenProgressPanel?
    }

    /// Files being read in the background or waiting to be, by standardized URL.
    private(set) var backgroundOpens: [URL: BackgroundOpen] = [:]
    /// The files waiting their turn, first first. One is read at a time
    /// and the next starts only once its tab is made: a multi-file open
    /// of big logs never holds more than one decoded text waiting for
    /// the main thread (each is the size of its file).
    private var backgroundQueue: [URL] = []
    /// The one being read (or its text waiting for the main thread).
    private(set) var backgroundReading: URL?
    /// The most background reads ever under way or done-not-shown at once (checks).
    private(set) var mostBackgroundReadsForChecks = 0
    /// The line index the last background open made (check builds only:
    /// BigOpenCheck sees the tab use it rather than scan the text again).
    var lastBackgroundIndexForChecks: LineIndex?
    /// Checks only (DevEnvironment.checksEnabled): the next background
    /// read waits for this before it reads (BigOpenCheck holds it there to
    /// look at the app while the file can't be whole), and every tab made
    /// is passed to `tabMadeForChecks` as it is registered.
    static var backgroundReadGateForChecks: DispatchSemaphore?
    static var tabMadeForChecks: ((EditorWindowController) -> Void)?
    /// Checks only: given the next background read's progress as the read
    /// is queued (BigOpenCheck holds it mid-file there to look at the panel
    /// and press Cancel, with no clock involved).
    static var progressHookForChecks: ((LoadProgress) -> Void)?
    /// Run (once) when the last background open has finished (launch metrics).
    var whenBackgroundOpensDone: [() -> Void] = []

    /// Everything a background open makes before the tab.
    struct BackgroundRead: Sendable {
        let decoded: DecodedText
        let stamp: DiskStamp?
        let language: LanguageChoice
        let certificate: Bool
        let prepared: EditorWindowController.PreparedText?
    }

    private func openInBackground(_ std: URL, then: ((EditorWindowController) -> Void)?, failed: (() -> Void)?) {
        let job = BackgroundOpen()
        job.window = Self.documentKeyWindow
        job.size = (try? std.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        if let then { job.thens.append(then) }
        if let failed { job.failures.append(failed) }
        backgroundOpens[std] = job
        backgroundQueue.append(std)
        startNextBackgroundRead()
    }

    private func startNextBackgroundRead() {
        guard backgroundReading == nil, !terminating, !backgroundQueue.isEmpty else { return }
        let std = backgroundQueue.removeFirst()
        guard let job = backgroundOpens[std] else { startNextBackgroundRead(); return }
        backgroundReading = std
        // Counted as the reads are: under way, or done and not yet shown.
        backgroundReadsInFlight += 1
        mostBackgroundReadsForChecks = max(mostBackgroundReadsForChecks, backgroundReadsInFlight)
        let gate = DevEnvironment.checksEnabled ? Self.backgroundReadGateForChecks : nil
        Self.backgroundReadGateForChecks = nil
        // The notice (after a short delay, so a quick read shows none) and Cancel.
        let progress = job.progress
        if DevEnvironment.checksEnabled, let hook = Self.progressHookForChecks {
            Self.progressHookForChecks = nil
            hook(progress)
        }
        if DevEnvironment.checksEnabled, let ms = DevEnvironment.values["CEDRIC_OPEN_PACE_MS"].flatMap(Double.init) {
            progress.pauseAfterChunkForChecks = ms / 1000
        }
        let panel = OpenProgressPanel(name: std.lastPathComponent, bytes: job.size, progress: progress) {}
        job.panel = panel
        panel.show()
        DispatchQueue.global(qos: .userInitiated).async {
            gate?.wait()
            let result = Result { try Self.readInBackground(std, progress: progress) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.finishBackgroundOpen(std, job, result) }
            }
        }
    }

    private var backgroundReadsInFlight = 0

    /// Quitting: whoever waits on a file still to be read stops waiting
    /// (a `cedric -w` marker goes, as for a tab).
    func failPendingBackgroundOpens() {
        for job in backgroundOpens.values {
            let failures = job.failures
            job.failures = []
            failures.forEach { $0() }
        }
    }

    /// Off the main thread: read and decode, then (side by side) the line
    /// index, the saved-text fingerprint, the language and the certificate
    /// sniff. The text is immutable until the tab copies it.
    nonisolated static func readInBackground(_ std: URL, progress: LoadProgress? = nil) throws -> BackgroundRead {
        let (d, mod) = try OpenSignpost.interval("EditorDocument.read") { try EditorDocument.read(std, shareBytes: true, forOpen: true, progress: progress) }
        let name = std.lastPathComponent
        let text = d.text
        let ns = text as NSString
        nonisolated(unsafe) var index: LineIndex?
        nonisolated(unsafe) var print: TextFingerprint?
        nonisolated(unsafe) var language = LanguageChoice()
        nonisolated(unsafe) var certificate = false
        DispatchQueue.concurrentPerform(iterations: 3) { k in
            switch k {
            case 0: if !d.looksBinary { index = LineIndex(ns, expectedLineCount: d.newlineCount.map { $0 + 1 }) }
            case 1: if !d.looksBinary, ns.length > EditedState.snapshotLimit { print = TextFingerprint(ns) }
            default:
                language = LanguageChoice.forFile(named: name, content: text)
                certificate = Certificates.isCertificateText(text, fileName: name)
            }
        }
        // Cancelled while it was decoded and indexed: nothing is shown.
        try progress?.check()
        return BackgroundRead(decoded: d, stamp: mod, language: language, certificate: certificate,
                              prepared: index.map { EditorWindowController.PreparedText(lineIndex: $0, fingerprint: print) })
    }

    private func finishBackgroundOpen(_ std: URL, _ job: BackgroundOpen, _ result: Result<BackgroundRead, Error>) {
        backgroundOpens[std] = nil
        job.panel?.close()
        job.panel = nil
        // Cancelled (the read stopped, or finished a moment before Cancel was
        // seen): no tab, no alert, no file touched. Whoever waits on it (a
        // `cedric -w` marker) is let go as for a file that can't be opened.
        var result = result
        if job.progress.isCancelled { result = .failure(CocoaError(.userCancelled)) }
        defer {
            // Its tab is made (or it failed): the next file's turn, after
            // any alert, so no text waits on the main thread meanwhile.
            backgroundReadsInFlight -= 1
            backgroundReading = nil
            startNextBackgroundRead()
            if backgroundOpens.isEmpty {
                let done = whenBackgroundOpensDone
                whenBackgroundOpensDone = []
                done.forEach { $0() }
            }
        }
        // Quitting: nothing more to show (the session never had this tab).
        guard !terminating else { job.failures.forEach { $0() }; return }
        switch result {
        case .failure(let error):
            job.failures.forEach { $0() }
            if !LoadProgress.isCancel(error) { NSAlert(error: error).runModal() }
            // Opened at launch with nothing else: the usual new tab.
            if tabs.isEmpty && viewerTabs.isEmpty && backgroundOpens.isEmpty { newTab(nil) }
        case .success(let r):
            // Opened another way meanwhile (a check, a session tab): that tab.
            if let existing = tabs.first(where: { $0.doc.fileURL?.standardizedFileURL == std }) {
                existing.window?.makeKeyAndOrderFront(nil)
                job.thens.forEach { $0(existing) }
                return
            }
            let tab = showRead(std, r.decoded, r.stamp, language: r.language, certificate: r.certificate, prepared: r.prepared,
                               in: job.window.flatMap { $0.isVisible ? $0 : nil })
            if DevEnvironment.checksEnabled { lastBackgroundIndexForChecks = r.prepared?.lineIndex }
            job.thens.forEach { $0(tab) }
        }
    }

    func tabBecameKey(_ tab: EditorWindowController) {
        // The Find in Files panel follows the selected tab.
        if let p = findInFiles, p.isShown { tab.dockSidePanel(p) }
        folderSidebarFollow(tab)
        OwlHub.shared.tabActivated(tab)
    }

    /// Find in Files (one panel, docked in whichever tab is selected) and
    /// open Compare windows (EditorTools.swift).
    var findInFiles: FindInFilesPanel?
    var compareWindows: [CompareWindowController] = []
    /// Compare With > Choose File… while it reads and diffs (FileCompare).
    let compareJobs = CompareJobs<UUID>()

    // MARK: Session

    /// Coalesced session saves: 1.5 s after the last change.
    static let sessionSaveDelay: TimeInterval = 1.5

    /// Saves soon after a change. The first change after a quiet spell (no
    /// save for 1.5 s) is saved on the next turn, so a new tab's first
    /// text or a file's first edit is on disk in a few milliseconds, not
    /// only once typing pauses; while typing goes on, the leading save
    /// comes again at most every 1.5 s; and one more save comes 1.5 s
    /// after the last change. A crash loses at most about 1.5 s of
    /// typing, never a whole new tab.
    /// The leading save has its own timer, which changes never cancel or
    /// postpone (they did: a second change within its few ms turned it
    /// into the trailing 1.5 s, and steady typing then put off every save
    /// until the typing paused). Only the trailing save is debounced.
    /// No leading save while restored tabs wait to be built (a save builds
    /// them all at once: AppDelegate.finishRestore) nor before the first
    /// frame (then right after it), and not with a large document unsaved,
    /// whose whole text each save copies: those keep the trailing 1.5 s. A large
    /// tab whose text is already in its buffer doesn't count (a save skips it),
    /// so typing in another tab keeps its periodic saves (SessionSaveTiming).
    /// Per change: two timer checks; the large-document test (cached
    /// flags) only when no leading save is armed.
    func scheduleSessionSave() {
        sessionTimer?.invalidate()
        sessionTimer = Timer.scheduledTimer(withTimeInterval: Self.sessionSaveDelay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { _ = self?.saveSession(sync: false) }
        }
        guard leadingSaveTimer?.isValid != true, !leadingSaveAfterFirstFrame, pendingRestore.isEmpty else { return }
        if AfterFirstFrame.passed {
            let wait = max(0.02, lastSessionSave + Self.sessionSaveDelay - ProcessInfo.processInfo.systemUptime)
            leadingSaveTimer = Timer.scheduledTimer(withTimeInterval: wait, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { _ = self?.saveSession(sync: false, leading: true) }
            }
        } else {
            leadingSaveAfterFirstFrame = true
            AfterFirstFrame.run { [weak self] in
                guard let self, self.leadingSaveAfterFirstFrame else { return }
                self.leadingSaveAfterFirstFrame = false
                // Still waiting (nothing saved since): save now.
                if self.sessionTimer?.isValid == true, self.pendingRestore.isEmpty { self.saveSession(sync: false, leading: true) }
            }
        }
    }

    /// The windows in on-screen order, each with its tabs in tab-bar order.
    func tabGroups() -> [[EditorWindowController]] {
        windowGroups().map { $0.compactMap { win in tabs.first { $0.window === win } } }.filter { !$0.isEmpty }
    }

    /// The same, as windows: text and PDF tabs both.
    func windowGroups() -> [[NSWindow]] {
        var seen = Set<ObjectIdentifier>()
        var groups: [[NSWindow]] = []
        let ours = tabs.compactMap(\.window) + viewerTabs.compactMap(\.window)
        let isOurs = { (w: NSWindow) in ours.contains { $0 === w } }
        for w in NSApp.orderedWindows + ours {
            guard !seen.contains(ObjectIdentifier(w)), isOurs(w) else { continue }
            let members = (w.tabbedWindows ?? [w]).filter(isOurs)
            for m in members { seen.insert(ObjectIdentifier(m)) }
            if !members.isEmpty { groups.append(members) }
        }
        return groups
    }

    /// Session writes, in order, off the main thread (a 636 KB unsaved
    /// buffer is a few ms of disk work); quit waits for them.
    let sessionQueue = DispatchQueue(label: "cedric.session-save", qos: .utility)
    /// Numbers each buffer write a snapshot queues (EditorDocument.sessionWritingSequence).
    private var sessionWriteSequence = 0
    /// Numbers each snapshot as it is queued, read on `sessionQueue`: a
    /// timed snapshot with a newer one behind it skips its commit.
    private let snapshotSerial = SnapshotSerial()

    final class SnapshotSerial: @unchecked Sendable {
        private let lock = NSLock()
        private var latest = 0
        func next() -> Int { lock.lock(); defer { lock.unlock() }; latest += 1; return latest }
        func isLatest(_ n: Int) -> Bool { lock.lock(); defer { lock.unlock() }; return n == latest }
    }

    /// Snapshots the tabs on the main thread, then writes the changed
    /// buffers, the session and the prune on `sessionQueue`, in that order.
    /// `sync`: wait for it (quit). Nothing is pruned after a failed write.
    /// `quitting`: also write again every unsaved text whose write is
    /// queued (it is waited for anyway) and closed tabs' text kept only
    /// in memory (`closedTexts`). Returns what failed, nil when every
    /// unsaved text and the session are on disk (sync only; an async
    /// save that fails is tried again `sessionRetryDelay` later).
    @discardableResult
    func saveSession(sync: Bool = true, quitting: Bool = false, leading: Bool = false) -> String? {
        sessionTimer?.invalidate()
        leadingSaveTimer?.invalidate()
        guard env["CEDRIC_NO_SESSION_SAVE"] != "1" else { return nil }
        lastSessionSave = ProcessInfo.processInfo.systemUptime
        // Tabs not built yet would be dropped from the session (and their buffers pruned).
        finishRestore()
        var windows: [SessionWindow] = []
        var keep = Set<UUID>()
        var buffers: [(UUID, String, LineBreaks?, Int)] = []
        // The file each written buffer belongs to now (Save As keeps a tab's id).
        var bufferPaths: [UUID: String] = [:]
        var written: [UUID: (EditorDocument, Int)] = [:]
        // What the commit needs of each buffer it names: a write queued
        // now or by an earlier snapshot (by its number), or one on disk.
        var needs: [UUID: SessionStore.BufferNeed] = [:]
        var docs: [UUID: EditorDocument] = [:]
        for group in windowGroups() {
            var sessionTabs: [SessionTab] = []
            var selected = 0
            for win in group {
                if let p = viewerTab(for: win) {
                    sessionTabs.append(p.sessionTab)
                    if win === NSApp.keyWindow || win.tabGroup?.selectedWindow === win { selected = sessionTabs.count - 1 }
                    continue
                }
                guard let t = tabs.first(where: { $0.window === win }) else { continue }
                let d = t.doc
                let isEmpty = (t.textView.textStorage?.length ?? 0) == 0
                // A hidden tab hears of its file's deletion late (diskCheckPending only), so
                // look now: with the file gone this tab holds the only copy of its text.
                var fileMissing = d.missingOnDisk
                if !fileMissing, let url = d.fileURL, t.diskCheckPending || quitting {
                    fileMissing = !FileManager.default.fileExists(atPath: url.path)
                }
                var needsBuffer = SessionBufferPolicy.needsBuffer(isDirty: d.isDirty, hasFile: d.fileURL != nil, isEmpty: isEmpty, fileMissing: fileMissing,
                                                              binaryBlocksSave: t.binaryBlocksSave)
                // A leading save leaves a large tab whose current text isn't
                // in its buffer yet to the trailing save (copying its whole
                // text is the slow part), but still writes every other tab
                // (astra-30). An earlier buffer of it stays as it is.
                var deferredLarge = false
                if needsBuffer, leading, SessionSaveTiming.defersInLeadingSave(
                    isLarge: t.isLargeDocument, writtenCurrent: d.sessionChangeCount == d.changeCount) {
                    deferredLarge = true
                    needsBuffer = FileManager.default.fileExists(atPath: store.bufferURL(d.id).path)
                }
                if needsBuffer {
                    keep.insert(d.id)
                    docs[d.id] = d
                    if deferredLarge || d.sessionChangeCount == d.changeCount {
                        needs[d.id] = .onDisk
                    } else if quitting || d.sessionWritingCount != d.changeCount {
                        // One copy of the text (the storage keeps changing).
                        // A mixed file's breaks go into the buffer with it (restoreFormat).
                        sessionWriteSequence += 1
                        buffers.append((d.id, t.text, d.lineBreaks, sessionWriteSequence))
                        bufferPaths[d.id] = d.fileURL?.path
                        written[d.id] = (d, d.changeCount)
                        // sessionChangeCount moves only once the write has
                        // worked (finished, below): hot close skips its own
                        // write when it matches, so a failed write must not
                        // look done.
                        d.sessionWritingCount = d.changeCount
                        d.sessionWritingSequence = sessionWriteSequence
                        needs[d.id] = .written(sessionWriteSequence)
                    } else {
                        // Queued by an earlier snapshot, not done yet.
                        needs[d.id] = .written(d.sessionWritingSequence)
                    }
                } else {
                    d.sessionChangeCount = -1
                }
                // An untouched empty untitled tab isn't worth restoring.
                if d.fileURL == nil && isEmpty { continue }
                let sel = t.primaryTextView.selectedRange()
                // A docked Markdown preview (not a detached one: that has its own frame).
                let dockedPreview = d.language == .markdown && t.previewVisible && !t.previewDetached
                sessionTabs.append(SessionTab(id: d.id, path: d.fileURL?.path, untitledName: d.fileURL == nil ? d.untitledName : nil,
                                              hasBuffer: needsBuffer, encoding: d.encoding, lineEnding: d.lineEnding,
                                              language: d.languageIsManual ? d.language : nil,
                                              selectionLocation: sel.location, selectionLength: sel.length,
                                              topLine: t.primaryTopLine, fileModified: d.fileModified,
                                              fileSize: d.diskStamp.size, fileID: d.diskStamp.identity,
                                              fileChangeTime: d.diskStamp.changeTime, fileDigest: d.diskStamp.digest,
                                              bookmarks: t.editing.bookmarks.isEmpty ? nil : t.editing.bookmarks.lines,
                                              indentation: d.indentation,
                                              previewDetached: t.previewDetached ? true : nil,
                                              previewFrame: t.previewWindow?.window?.frameDescriptor,
                                              previewShown: dockedPreview ? true : nil,
                                              previewWidth: dockedPreview ? t.dockedPreviewWidth : nil,
                                              folds: t.sessionFolds, split: t.sessionSplit, writing: t.sessionWriting,
                                              wordGoal: d.fileURL == nil ? t.editing.wordGoal : nil,
                                              explicitText: d.fileURL.map { DocumentKind.hasPDFExtension($0.path) } == true ? true : nil))
                d.noteFormat(in: &sessionTabs[sessionTabs.count - 1])
                if t.grammar.hintsOffHere { sessionTabs[sessionTabs.count - 1].hintsOff = true }
                if t.window === NSApp.keyWindow || t.window?.tabGroup?.selectedWindow === t.window { selected = sessionTabs.count - 1 }
            }
            if !sessionTabs.isEmpty {
                // Any tab still in the set: the window was floating, including
                // one saved while full screen has the level at something else.
                let floats = group.contains { floatingWindows.contains(ObjectIdentifier($0)) }
                // The frame of the tab in front: AppKit moves a background tab's
                // window only when that tab is shown, so the first tab's can be
                // the default one, or from before the window was moved.
                let front = group.first { $0.tabGroup?.selectedWindow === $0 } ?? group.first
                windows.append(SessionWindow(tabs: sessionTabs, selectedTab: selected, frame: front?.frameDescriptor,
                                              floatOnTop: floats ? true : nil))
            }
        }
        // Closed tabs whose text couldn't be written when they closed: on
        // every save until it is (not only at quit).
        var memoryOnly: [(SessionTab, String, Int, Int?)] = []
        keep.formUnion(ClosedTabs.bufferIDsToKeep(closedTabs))
        for c in closedTabs where c.hasBuffer {
            if let text = closedTexts[c.id] {
                sessionWriteSequence += 1
                memoryOnly.append((c, text, sessionWriteSequence, closedTextRevision[c.id]))
                needs[c.id] = .written(sessionWriteSequence)
            } else {
                needs[c.id] = .onDisk
            }
        }
        let session = Session(windows: windows, closedTabs: closedTabs.isEmpty ? nil : closedTabs, folder: folderSessionState,
                              wordGoals: fileWordGoals.isEmpty ? nil : fileWordGoals)
        let store = self.store
        let toWrite = buffers, pathsOf = bufferPaths, keeping = keep, needed = needs, lateClosed = memoryOnly
        // A timed snapshot superseded by the time it runs (a newer one is
        // queued behind it, timed or not) writes its buffers, which the
        // newer one may count on, but not its commit: the newer one
        // commits a later state with the same checks, so the main thread
        // (quit, a close) waits for one commit, not one per snapshot.
        let serial = snapshotSerial, mine = snapshotSerial.next(), mayCoalesce = !sync
        let write: @Sendable () -> (ok: Set<UUID>, failures: [String], missing: [UUID], coalesced: Bool) = {
            var ok = Set<UUID>()
            var failures: [String] = []
            var missing: [UUID] = []
            for (id, text, breaks, seq) in toWrite {
                do {
                    try store.writeBuffer(id, text: EditorDocument.bufferText(text, breaks: breaks), sequence: seq, path: pathsOf[id])
                    ok.insert(id)
                } catch {
                    FileHandle.standardError.write(Data("session: buffer write failed: \(error)\n".utf8))
                    failures.append(error.localizedDescription)
                }
            }
            for (tab, text, seq, _) in lateClosed {
                do {
                    try store.writeClosedBuffer(tab, text: text, sequence: seq)
                    ok.insert(tab.id)
                } catch {
                    FileHandle.standardError.write(Data("session: closed tab's buffer write failed: \(error)\n".utf8))
                    failures.append(error.localizedDescription)
                }
            }
            if mayCoalesce, !serial.isLatest(mine) { return (ok, [], [], true) }
            do {
                // Commits (and clears the journal) only with every buffer it
                // names on disk, this snapshot's writes and earlier ones it
                // relies on included; else the older commit and the journal
                // stay. Pruned only after that.
                try store.save(session, requiring: needed)
                if failures.isEmpty { store.pruneBuffers(keeping: keeping) }
            } catch {
                if case SessionStoreError.buffersMissing(let ids) = error { missing = ids }
                FileHandle.standardError.write(Data("session: save failed: \(error)\n".utf8))
                failures.append(error.localizedDescription)
            }
            return (ok, failures, missing, false)
        }
        // Each written tab's count, once its write is done: advanced if it
        // worked (never back: an older async write can finish after a
        // newer sync one), else left as it was so the next save (or a
        // close) tries again.
        // A buffer the commit needed on disk that isn't there: an open
        // tab's text is written again next save; a closed tab's (not in
        // memory) can't be, so it is held: its entry keeps claiming it,
        // and the commits go ahead without it.
        let finished: @MainActor (Set<UUID>, [UUID]) -> Void = { [weak self] ok, missing in
            for (id, (d, count)) in written {
                if d.sessionWritingCount == count { d.sessionWritingCount = -1 }
                if ok.contains(id), count > d.sessionChangeCount { d.sessionChangeCount = count }
            }
            guard let self else { return }
            // Only the copy this save wrote: one kept since (reopened,
            // edited, closed again with the write failing) stays.
            for (tab, _, _, revision) in lateClosed where ok.contains(tab.id) && self.closedTextRevision[tab.id] == revision {
                self.dropClosedText(tab.id)
            }
            for id in missing where needed[id] == .onDisk {
                if let d = docs[id] { d.sessionChangeCount = -1; continue }
                guard self.closedTexts[id] == nil, let i = self.closedTabs.firstIndex(where: { $0.id == id && $0.hasBuffer }) else { continue }
                // Held whatever the reason (lstat only: the commit found no
                // readable regular file there, so nothing is opened, a
                // FIFO would block): never pruned, named in every commit,
                // so it doesn't block the healthy tabs' commits. Not
                // there right now is held too, its entry keeping
                // hasBuffer: a sync or restore may be moving it aside,
                // and let go, the first prune after it is back deletes it
                // (SessionStore.holdNeededBuffer).
                self.noteUnusableClosedBuffer(self.closedTabs[i])
            }
        }
        if sync {
            let r = sessionQueue.sync(execute: write)
            finished(r.ok, r.missing)
            if !quitting { noteSessionSave(failure: r.failures.first) }
            if let first = r.failures.first {
                if !quitting { retrySessionSaveLater() }
                return first
            }
            removeSavedPipedFiles()
            guard quitting else { return nil }
            // Everything that needs its text kept has it on disk now.
            let unwritten = tabs.filter { t in
                let d = t.doc
                return (d.isDirty || d.fileURL == nil && (t.textView.textStorage?.length ?? 0) > 0) && d.sessionChangeCount != d.changeCount
            }
            if !unwritten.isEmpty { return String(localized: "\(unwritten.count) tab(s) with unsaved text weren’t written") }
            if closedTabs.contains(where: { $0.hasBuffer && closedTexts[$0.id] != nil }) {
                return String(localized: "a closed tab’s unsaved text wasn’t written")
            }
            return nil
        } else {
            sessionQueue.async {
                let r = write()
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        finished(r.ok, r.missing)
                        // Coalesced: the newer snapshot's commit reports.
                        guard !r.coalesced else { return }
                        self.noteSessionSave(failure: r.failures.first)
                        if r.failures.isEmpty { self.removeSavedPipedFiles() } else { self.retrySessionSaveLater() }
                    }
                }
            }
            return nil
        }
    }

    /// After a failed timed save: try again a little later if nothing
    /// else saves meanwhile (a full disk may have room again).
    /// CEDRIC_SESSION_RETRY_DELAY overrides it (check builds: backupfail).
    static let sessionRetryDelay: TimeInterval = DevEnvironment.values["CEDRIC_SESSION_RETRY_DELAY"].flatMap(Double.init) ?? 10

    /// Saves that failed in a row (none since the last complete one).
    private static var failedSessionSaves = 0
    /// The notice shown while unsaved work isn't backed up, if any.
    private static var backupNotice: String?

    /// One failure can pass (the retry may work); a second in a row means
    /// unsaved work isn't being backed up: every text tab says so, with
    /// Save As, until a save writes everything (buffers and session).
    /// The notice is in a bar of its own (`backupBar`), so a recovery or
    /// file notice on the same tab never hides it, and it never hides
    /// one. It stays: Dismiss hides it on that tab only until the next
    /// failed save.
    func noteSessionSave(failure: String?, immediate: Bool = false) {
        guard let failure else {
            Self.failedSessionSaves = 0
            guard Self.backupNotice != nil else { return }
            Self.backupNotice = nil
            for t in tabs { t.backupBar?.isHidden = true }
            FileHandle.standardError.write(Data("session: saving again, backup notice cleared\n".utf8))
            return
        }
        Self.failedSessionSaves += 1
        guard immediate || Self.failedSessionSaves >= 2 else { return }
        let text = String(localized: "Unsaved work isn’t being backed up: Owlink can’t save its session (\(failure)). It keeps trying. Save your tabs with File › Save As… to keep them.")
        if Self.backupNotice == nil { FileHandle.standardError.write(Data("session: backup notice: \(failure)\n".utf8)) }
        Self.backupNotice = text
        for t in tabs {
            if t.backupBar?.isHidden == false, t.backupBar?.label.stringValue == text { continue }
            let bar = t.noticeBar(\.backupBar, symbol: "exclamationmark.triangle")
            bar.show(text, buttons: [
                (String(localized: "Save As…"), { [weak t] in _ = t?.saveAs() }),
                (String(localized: "Dismiss"), { [weak bar] in bar?.isHidden = true }),
            ])
            bar.setAccessibilityLabel(text)
        }
    }

    /// Whether the not-backed-up notice is up (checks).
    var backupNoticeShown: Bool { Self.backupNotice != nil }
    /// Session saves failed in a row (checks).
    var sessionSaveFailures: Int { Self.failedSessionSaves }

    private func retrySessionSaveLater() {
        guard !terminating, sessionTimer?.isValid != true, leadingSaveTimer?.isValid != true else { return }
        sessionTimer = Timer.scheduledTimer(withTimeInterval: Self.sessionRetryDelay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { _ = self?.saveSession(sync: false) }
        }
    }

    /// A restored tab not built yet: each window's selected tab is built
    /// during launch; the others are built after the first frame, one per
    /// run-loop turn (`restoreNextPending`), so a long session neither
    /// delays the window nor blocks the first keystrokes for long. Adding a
    /// window to a tab group costs AppKit ~10 ms per tab (~45 ms for the
    /// first, which creates the tab bar), whatever the tab holds.
    private struct PendingTab {
        let tab: SessionTab
        let group: RestoreGroup
        /// Its place in the saved window's tab bar.
        let index: Int
    }

    /// One saved window's tabs built so far, by their saved index.
    private final class RestoreGroup {
        var built: [(index: Int, window: NSWindow)] = []
        /// The saved window's frame, for a window rebuilt after its built
        /// tabs all closed.
        var frame: String?
        /// Window › Float on Top, kept for a tab rebuilt into its own window.
        var floatOnTop = false
    }

    private var pendingRestore: [PendingTab] = []
    /// Seconds after the first frame before the other tabs are built (about
    /// a human reaction time, so a keystroke right after the window shows
    /// doesn't wait behind them). CEDRIC_RESTORE_DELAY overrides it (session-check).
    static let pendingRestoreDelay: TimeInterval =
        DevEnvironment.values["CEDRIC_RESTORE_DELAY"].flatMap(Double.init) ?? 0.25

    /// Opens the windows earlier second copies left, when the main
    /// session couldn't be read (its buffers open as recovered tabs).
    private func openClaimedWindows(_ claimed: [SessionInstanceLock.Claimed]) {
        for w in claimed.flatMap(\.windows) {
            var host: NSWindow?
            for st in w.tabs {
                let place = host.map { h in (host: h, index: h.tabGroup?.windows.count ?? 1) }
                guard let tab = restoreTab(st, into: place), let window = tab.window else { continue }
                if host == nil { host = window; orderInAlone(window) }
            }
        }
        let closed = claimed.flatMap(\.closedTabs)
        if !closed.isEmpty { closedTabs += closed.filter { t in !closedTabs.contains(where: { $0.id == t.id }) } }
    }

    /// Takes the main session folder's instance lock, or, when another
    /// copy of Owlink holds it, moves this copy's session to a folder of
    /// its own (astra-286). The owner takes back what earlier second
    /// copies left.
    private func claimSessionFolder() {
        let main = store.directory
        if instanceLock.tryLock(directory: main) {
            claimedSessions = SessionInstanceLock.claimLeftSessions(into: store)
            return
        }
        let own = SessionInstanceLock.newSecondaryDirectory(for: main)
        instanceLock.tryLock(directory: own)
        store.useDirectoryBeforeLaunch(own)
        DevHooks.configureSessionStore(store)
        FileHandle.standardError.write(Data("session: another Owlink has \(main.path) open; this copy keeps its session in \(own.path)\n".utf8))
    }

    private func restoreSession() {
        var session: Session
        var recovered: [UUID]
        let claimed = claimedSessions
        claimedSessions = []
        let load = store.loadForLaunch()
        if let hold = store.hold {
            noteRecoveryProblem(String(localized: "Owlink isn’t saving its session this run, and keeps everything in \(store.directory.path) as it is: \(hold). Save your unsaved tabs with File › Save As…."))
        }
        switch load {
        case .none:
            guard !claimed.isEmpty else { return }
            session = Session(windows: []); recovered = []
        case .session(let s, let r): session = s; recovered = r
        case .recover(let aside, let buffers):
            recoverBuffers(buffers, setAside: aside, unreadableSession: true)
            openClaimedWindows(claimed)
            return
        }
        // Earlier second copies' windows and closed tabs join this session.
        session.windows += claimed.flatMap(\.windows)
        for t in claimed.flatMap(\.closedTabs) where !(session.closedTabs ?? []).contains(where: { $0.id == t.id }) {
            session.closedTabs = (session.closedTabs ?? []) + [t]
        }
        for id in claimed.flatMap(\.unlisted) where !recovered.contains(id) { recovered.append(id) }
        // Buffers an earlier launch couldn't read: again. A closed tab's
        // (Reopen Closed Tab couldn't read it) stays on the closed list,
        // unless its reopen is owed: then it opens (SessionStore.retryHeldBuffers).
        let retry = store.retryHeldBuffers(session)
        session = retry.session
        recovered += retry.recovered
        for (id, why) in retry.unreadable { noteUnreadableBuffer(id, why) }
        defer { if !recovered.isEmpty { recoverBuffers(recovered, setAside: nil, unreadableSession: false) } }
        // Closed tabs past ClosedTabs.keepDays go, with their unsaved text;
        // never a held one whose reopen is owed (its text is all that is
        // left of an edit made after the reopen, under the old date).
        let owed = Set(session.heldReopened ?? [])
        let kept = ClosedTabs.expire(session.closedTabs ?? [], keeping: owed)
        closedTabs = kept.list
        fileWordGoals = session.wordGoals ?? []
        for gone in kept.dropped where gone.hasBuffer { store.removeBuffer(gone.id) }
        // Closed tabs and word goals still load when the user turned reopen off
        // (⇧⌘T and the stats popover need them). Then the folder and files
        // do not come back: they are parked on the closed list. Tabs with
        // unsaved text always reopen (SessionReopenPolicy.plan), so that
        // text never falls under the closed list's 30-day / 100-tab limits.
        let reopen = Settings.shared.reopenFilesFromLastSession
        let plan = SessionReopenPolicy.plan(session.windows, reopen: reopen)
        if !plan.park.isEmpty {
            var closed = closedTabs
            for tab in plan.park {
                let r = ClosedTabs.push(tab, onto: closed, keeping: owed)
                closed = r.list
                for gone in r.dropped where gone.hasBuffer { store.removeBuffer(gone.id) }
            }
            closedTabs = closed
        }
        if reopen { restoreFolder(session.folder) }
        // Saved front to back: the first is in front with the keyboard, each other one goes behind the last.
        var behind: NSWindow?
        for w in plan.windows {
            let openTabs = SessionRestoreList.openTabs(w.tabs) { FileManager.default.fileExists(atPath: $0) }
            let selectedID = w.tabs.indices.contains(w.selectedTab) ? w.tabs[w.selectedTab].id : nil
            let selectedTab = selectedID.flatMap { id in openTabs.firstIndex { $0.id == id } }
            // The selected tab first (it is what shows); if its file has
            // gone, the next one that still restores.
            let order: [Int]
            if let selectedTab {
                order = [selectedTab] + openTabs.indices.filter { $0 != selectedTab }
            } else {
                order = Array(openTabs.indices)
            }
            let group = RestoreGroup()
            group.frame = w.frame
            group.floatOnTop = w.floatOnTop == true
            var host: NSWindow?
            var rest: [Int] = []
            for i in order {
                if host != nil { rest.append(i); continue }
                guard let tab = restoreTab(openTabs[i], into: nil), let window = tab.window else { continue }
                host = window
                group.built.append((i, window))
                if let f = w.frame { window.setFrame(from: f) }
            }
            guard let host else { continue }
            if group.floatOnTop { setWindowFloats(true, host) }
            pendingRestore += rest.sorted().map { PendingTab(tab: openTabs[$0], group: group, index: $0) }
            orderInAlone(host, behind: behind)
            behind = host
        }
    }

    /// A restored window, or a new one (File › New Window), ordered in on its own: AppKit's automatic
    /// tabbing (`.preferred`) otherwise adds it to the window restored
    /// before it, and a session saved with two windows comes back as one.
    private func orderInAlone(_ window: NSWindow, key: Bool = true, behind: NSWindow? = nil) {
        let mode = window.tabbingMode
        window.tabbingMode = .disallowed
        if let behind {
            window.order(.below, relativeTo: behind.windowNumber)
        } else if key {
            window.makeKeyAndOrderFront(nil)
        } else {
            window.orderFront(nil)
        }
        window.tabbingMode = mode
    }

    /// The session file couldn't be read (SessionStore.loadForLaunch: kept
    /// aside as `setAside`), or there is none but unsaved text is in the
    /// store, or (`unreadableSession` false) the session was read but
    /// didn't name buffers written just before the app died (the journal)
    /// or held since an earlier launch: each buffer opens as an unsaved
    /// "Recovered" tab, oldest first, in one window, caret at the end,
    /// with a notice saying what happened. Their files, places and the
    /// closed list were in the session; the text is all the store still
    /// has, and it is not lost: the tabs are unsaved, so the next save
    /// keeps their buffers. One that can't be read is held (kept, never
    /// pruned) and reported.
    private func recoverBuffers(_ ids: [UUID], setAside: URL?, unreadableSession: Bool) {
        var host: NSWindow?
        var built: [EditorWindowController] = []
        var names: [String] = []
        for id in ids {
            let name = UntitledNames.next(open: names, base: String(localized: "Recovered"))
            let st = SessionTab(id: id, untitledName: name, hasBuffer: true, selectionLocation: Int.max)
            let place = host.map { h in (host: h, index: h.tabGroup?.windows.count ?? 1) }
            guard let tab = restoreTab(st, into: place) as? EditorWindowController else { continue }
            names.append(name)
            built.append(tab)
            // On screen before the next joins its tab group.
            if host == nil, let w = tab.window { host = w; orderInAlone(w) }
        }
        let kept = setAside.map { String(localized: "Its session file was kept as “\($0.lastPathComponent)” in \($0.deletingLastPathComponent().path).") } ?? ""
        let text = unreadableSession
            ? String(localized: "Owlink couldn’t read its last session. This is unsaved text it found from it.") + (kept.isEmpty ? "" : " " + kept)
            : String(localized: "Owlink found this unsaved text in its session folder. Its last session didn’t list it: Owlink stopped while saving it, or couldn’t read it before.")
        for tab in built { tab.showNotice(text, buttons: []) }
        host?.makeKeyAndOrderFront(nil)
        if let setAside { FileHandle.standardError.write(Data("session: unreadable, kept as \(setAside.path); \(built.count) unsaved text(s) recovered\n".utf8)) }
        if !unreadableSession, !built.isEmpty { FileHandle.standardError.write(Data("session: \(built.count) unsaved text(s) the session didn’t list recovered\n".utf8)) }
    }

    /// A closed tab's buffer a commit needed that isn't there right now,
    /// isn't a regular file, or can't be read: held (kept, never pruned,
    /// its entry stays on the closed list with its buffer) and said once.
    func noteUnusableClosedBuffer(_ tab: SessionTab) {
        guard let because = store.holdNeededBuffer(tab.id) else { return }
        let name = tab.untitledName ?? tab.path.map { URL(fileURLWithPath: $0).lastPathComponent } ?? String(localized: "Untitled")
        switch because {
        case .missing:
            noteRecoveryProblem(String(localized: "Owlink can’t find the unsaved text kept for the closed tab “\(name)”: \(store.bufferURL(tab.id).path) isn’t there right now. If it comes back it is kept, and the tab stays in File › Reopen Closed Tab."))
        case .unusable:
            noteRecoveryProblem(String(localized: "Owlink can’t use the unsaved text kept for the closed tab “\(name)”: \(store.bufferURL(tab.id).path) isn’t a file it can read. It is left where it is, and the tab stays in File › Reopen Closed Tab."))
        }
    }

    /// A buffer that is there but couldn't be read: kept (held) and said.
    private func noteUnreadableBuffer(_ id: UUID, _ why: String) {
        store.holdBuffer(id)
        noteRecoveryProblem(String(localized: "Owlink couldn’t read unsaved text from its last session (\(why)). It is kept as \(store.bufferURL(id).path) and tried again next launch."))
    }

    /// Something launch couldn't recover: on stderr (without the file's name
    /// or path), and on the front tab once launch is done (after the notices restored tabs show).
    func noteRecoveryProblem(_ text: String, buttons: [(String, () -> Void)] = []) {
        FileHandle.standardError.write(Data("session: recovery problem (the notice in the window says which file)\n".utf8))
        recoveryProblems.append(text)
        recoveryProblemButtons += buttons
        guard recoveryProblems.count == 1 else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let all = self.recoveryProblems.joined(separator: " ")
            self.recoveryProblems = []
            let buttons = self.recoveryProblemButtons
            self.recoveryProblemButtons = []
            guard let tab = self.currentTab ?? self.tabs.last else { return }
            let shown = tab.noticeBar.flatMap { $0.isHidden ? nil : $0.label.stringValue }
            tab.showNotice(shown.map { $0 + " " + all } ?? all, buttons: buttons)
        }
    }

    /// Builds one saved tab; nil if its file has gone and it had no buffer.
    /// `place` nil: in a new window (not ordered in). Else into that
    /// window's tab group at that position.
    @discardableResult
    func restoreTab(_ st: SessionTab, into place: (host: NSWindow, index: Int)?) -> NSWindowController? {
        // A PDF tab (or, from before PDF tabs, a .pdf file opened as text with nothing unsaved).
        if st.pdf != nil || st.explicitText != true && !st.hasBuffer && st.path.map(DocumentKind.hasPDFExtension) == true {
            return restorePDFTab(st, into: place)
        }
        if st.image != nil || st.office != nil || st.certificate != nil || st.archive != nil || st.media != nil || st.model != nil { return restoreViewerTab(st, into: place) }
        var text: String?
        var held = false
        if st.hasBuffer {
            // Not there right now is held too (a sync or restore may be
            // moving it aside): skipped, the next prune after it is back
            // would delete it (SessionStore.readBufferHoldingMissing).
            switch store.readBufferHoldingMissing(st.id) {
            case .text(let t): text = t
            case .missing:
                held = true
                noteUnreadableBuffer(st.id, String(localized: "it isn’t there right now"))
            case .unreadable(let why):
                // Kept, never pruned; the tab (if its file is there) gets
                // another id, so its own writes can't replace that buffer.
                held = true
                noteUnreadableBuffer(st.id, why)
            }
        }
        let doc = EditorDocument(id: held ? UUID() : st.id, fileURL: st.path.map { URL(fileURLWithPath: $0) },
                                 untitledName: st.untitledName ?? st.path.map { URL(fileURLWithPath: $0).lastPathComponent } ?? String(localized: "Untitled"))
        doc.indentation = st.indentation
        var binary = false
        // The text goes into the tab's storage and is let go (shareBytes: no second copy of a big file).
        let fromBuffer = text != nil
        if text == nil, let url = doc.fileURL, let r = try? EditorDocument.reread(url, encoding: st.encoding, chosen: st.encodingChosen == true, shareBytes: true) {
            // Detected again unless picked: the file may have been rewritten
            // in another encoding since the session was saved. A clean tab
            // has no earlier text to protect, so no bar.
            let (d, mod) = (r.decoded, r.stamp)
            // From before this kind of file had a viewer: left as text, it
            // would also keep opening the file from showing the viewer.
            if let moved = st.movedToViewer(looksBinary: d.looksBinary, kind: { DocumentKind.detect(url: url) }) {
                return moved.pdf != nil ? restorePDFTab(moved, into: place) : restoreViewerTab(moved, into: place)
            }
            doc.apply(d)
            doc.noteDisk(mod)
            text = d.text
            binary = d.looksBinary
        } else if text != nil {
            doc.encoding = st.encoding
            doc.lineEnding = st.lineEnding
            // A stamp from before 0.7.5 (no change time): ⌘S asks if the
            // file was touched since the session was saved or the tab closed.
            doc.noteDisk(doc.fileURL.map { DiskStamp.restored(st.diskStamp, for: $0, knownAt: st.fileKnownAt ?? st.closed) } ?? st.diskStamp)
        }
        if fromBuffer { text = doc.restoreFormat(st, buffer: text) } else { _ = doc.restoreFormat(st, buffer: nil) }
        guard let body = text else { return nil } // the file is gone and there was no buffer
        if let l = st.language {
            doc.languageChoice.choose(l)
        } else if let url = doc.fileURL {
            doc.languageChoice = .forFile(named: url.lastPathComponent, content: body)
        } else if doc.namedLikeFile {
            doc.languageChoice = .forFile(named: doc.untitledName, content: body)
        } else {
            doc.languageChoice = .untitled(content: body)
        }
        let tab = makeTab(doc, text: binary ? "" : body, in: place?.host, newWindow: place == nil, show: false, tabIndex: place?.index)
        if st.hintsOff == true { tab.grammar.hintsOffHere = true }
        if binary { tab.holdBinary(body) }
        if st.hasBuffer, !held { doc.markDirtyFromSession(); doc.sessionChangeCount = doc.changeCount }
        tab.updateTitle()
        // Unsaved text for a file deleted or moved while the app was not
        // running: the "deleted or moved" bar, as when it goes while open.
        if fromBuffer, let url = doc.fileURL, case .missing = DiskStamp.status(known: doc.diskStamp, at: url) { tab.showFileMissing() }
        let len = (body as NSString).length
        tab.textView.setSelectedRange(NSRange(location: min(st.selectionLocation, len), length: min(st.selectionLength, max(0, len - st.selectionLocation))))
        if let goal = st.wordGoal { tab.editing.wordGoal = goal }
        if let w = st.writing, !w.isOff { tab.setWriting(w) }
        if let marks = st.bookmarks {
            tab.editing.bookmarks = Bookmarks(marks)
            tab.editing.bookmarks.clamp(lineCount: tab.lineIndex.lineCount)
        }
        let top = st.topLine
        DispatchQueue.main.async { tab.scrollToLine(top, in: tab.primaryPane) }
        // Folds come back after the first frame (Folding.swift).
        if let folds = st.folds(fromBuffer: fromBuffer, file: doc.diskStamp) { tab.restoreFolds(folds) }
        // So does a split (SplitEditor.swift).
        if let sp = st.split { tab.restoreSplit(sp) }
        // A detached preview comes back in its window, after the first
        // frame: no preview work on the launch path. A docked Markdown
        // preview comes back the same way, at the width it was left
        // (nil width: the usual half). Nil previewShown is an older
        // session, which stays closed.
        if st.previewDetached == true {
            let frame = st.previewFrame
            AfterFirstFrame.run { [weak tab] in tab?.detachPreview(frame: frame, activate: false) }
        } else if st.previewShown == true, tab.doc.language == .markdown {
            let width = st.previewWidth
            AfterFirstFrame.run { [weak tab] in tab?.restoreDockedPreview(width: width) }
        }
        return tab
    }

    /// Starts building the pending tabs once the first frame is on screen.
    private func schedulePendingRestore() {
        guard !pendingRestore.isEmpty else { return }
        AfterFirstFrame.run {
            Timer.scheduledTimer(withTimeInterval: Self.pendingRestoreDelay, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.restoreNextPending() }
            }
        }
    }

    /// One pending tab per run-loop turn (key events get through in between).
    private func restoreNextPending() {
        guard !pendingRestore.isEmpty else { return }
        restorePending(pendingRestore.removeFirst())
        if pendingRestore.isEmpty { scheduleSessionSave(); return }
        perform(#selector(restoreNextPendingLater), with: nil, afterDelay: 0)
    }

    @objc private func restoreNextPendingLater() { restoreNextPending() }

    private func restorePending(_ p: PendingTab) {
        // The saved window's tabs still open (the user may have closed some).
        let live = p.group.built.filter { b in tabs.contains { $0.window === b.window } || viewerTab(for: b.window) != nil }
        guard let anchor = live.first?.window, let tg = anchor.tabGroup else {
            // All of them closed before this one was built: it gets its own window.
            if let tab = restoreTab(p.tab, into: nil), let w = tab.window {
                // Where the saved window was, not a new default place.
                if let f = p.group.frame { w.setFrame(from: f) }
                if p.group.floatOnTop { setWindowFloats(true, w) }
                p.group.built.append((p.index, w))
                orderInAlone(w, key: false)
            }
            return
        }
        // After the nearest tab saved before it, else first.
        let before = live.filter { $0.index < p.index }.max { $0.index < $1.index }
        let position = before.flatMap { b in tg.windows.firstIndex { $0 === b.window } }.map { $0 + 1 } ?? 0
        // Keep the user where they are: building a tab must not move the selection.
        let selected = tg.selectedWindow
        if let tab = restoreTab(p.tab, into: (anchor, position)), let w = tab.window { p.group.built.append((p.index, w)) }
        if let selected, tg.selectedWindow !== selected { tg.selectedWindow = selected }
    }

    /// Builds every pending tab now (save, quit, open, the dev hooks).
    func finishRestore() {
        while !pendingRestore.isEmpty { restorePending(pendingRestore.removeFirst()) }
    }

    /// A pending tab for this file, built now so it isn't opened twice.
    private func restorePendingTab(for url: URL) {
        let std = url.standardizedFileURL
        guard let i = pendingRestore.firstIndex(where: { $0.tab.path.map { URL(fileURLWithPath: $0).standardizedFileURL } == std }) else { return }
        restorePending(pendingRestore.remove(at: i))
    }

    // MARK: Menu actions routed to the current tab

    @objc func saveDocument(_ sender: Any?) { currentTab?.save() }
    @objc func saveDocumentAs(_ sender: Any?) { currentTab?.saveAs() }
    @objc func showFind(_ sender: Any?) { currentTab?.showFindBar(replace: false) }
    @objc func showReplace(_ sender: Any?) { currentTab?.showFindBar(replace: true) }
    @objc func findNextMatch(_ sender: Any?) { currentTab?.find(backwards: false) }
    @objc func findPreviousMatch(_ sender: Any?) { currentTab?.find(backwards: true) }
    @objc func useSelectionForFind(_ sender: Any?) {
        guard let t = currentTab else { return }
        let sel = t.textView.selectedRange()
        guard sel.length > 0 else { return }
        t.findBar.findField.stringValue = (t.text as NSString).substring(with: sel)
    }
    @objc func goToLine(_ sender: Any?) { currentTab?.goToLinePrompt(sender) }
    @objc func togglePreview(_ sender: Any?) { currentTab?.togglePreview() }
    @objc func toggleOutlineMenu(_ sender: Any?) { currentTab?.toggleOutline() }
    @objc func toggleBacklinksMenu(_ sender: Any?) { currentTab?.toggleBacklinks() }
    @objc func toggleTagsMenu(_ sender: Any?) { currentTab?.toggleTags() }
    @objc func goToHeadingMenu(_ sender: Any?) { currentTab?.goToHeading() }
    @objc func exportHTMLMenu(_ sender: Any?) { currentTab?.exportHTML() }
    @objc func exportPDFMenu(_ sender: Any?) { currentTab?.exportPDF() }
    @objc func copyAsHTMLMenu(_ sender: Any?) { currentTab?.copyAsHTML() }
    @objc func copyAsRichTextMenu(_ sender: Any?) { currentTab?.copyAsRichText() }
    @objc func toggleDetachPreview(_ sender: Any?) { currentTab?.toggleDetachPreviewAction(sender) }
    @objc func togglePreviewJavaScript(_ sender: Any?) { currentTab.map { $0.previewAllowsJavaScript.toggle() } }
    @objc func togglePreviewNetwork(_ sender: Any?) { currentTab.map { $0.previewAllowsNetwork.toggle() } }
    @objc func refreshPreviewMenu(_ sender: Any?) { currentTab?.previewBarAction(.refresh) }
    @objc func togglePreviewSyncMenu(_ sender: Any?) { currentTab?.previewBarAction(.syncScroll) }
    @objc func previewZoomInMenu(_ sender: Any?) { currentTab?.previewBarAction(.zoomIn) }
    @objc func previewZoomOutMenu(_ sender: Any?) { currentTab?.previewBarAction(.zoomOut) }
    @objc func previewResetSortMenu(_ sender: Any?) { currentTab?.previewBarAction(.sortReset) }
    @objc func previewBackMenu(_ sender: Any?) { currentTab?.previewBarAction(.back) }
    @objc func previewForwardMenu(_ sender: Any?) { currentTab?.previewBarAction(.forward) }
    @objc func previewHomeMenu(_ sender: Any?) { currentTab?.previewBarAction(.home) }
    @objc func toggleWrap(_ sender: Any?) { Settings.shared.wrapLines.toggle() }
    @objc func toggleInvisibles(_ sender: Any?) { Settings.shared.showInvisibles.toggle() }
    @objc func toggleLineNumbers(_ sender: Any?) { Settings.shared.showLineNumbers.toggle() }
    @objc func toggleSpellingWhileTyping(_ sender: Any?) { Settings.shared.checkSpellingWhileTyping.toggle() }
    @objc func checkDocumentNow(_ sender: Any?) { currentTab?.spelling.selectNext() }
    @objc func fixTyposMenu(_ sender: Any?) { currentTab?.startSpellStep() }
    @objc func fixGrammarMenu(_ sender: Any?) { currentTab?.startGrammarStep() }
    @objc func toggleGrammar(_ sender: Any?) { Settings.shared.checkGrammar.toggle() }
    @objc func toggleOwl(_ sender: Any?) { Settings.shared.showOwl.toggle() }
    @objc func askCedricMenu(_ sender: Any?) { currentTab?.openAskCedric() }
    // Keyboard routes to the owl and his hint bubble (astra-717, astra-718, astra-863, astra-864).
    @objc func showOwlOptionsMenu(_ sender: Any?) { currentTab?.owl?.togglePopoverFromMenu() }
    @objc func toggleOwlQuietMenu(_ sender: Any?) { currentTab?.owl?.toggleQuietFromMenu() }
    @objc func showOwlHintMenu(_ sender: Any?) { currentTab?.owl?.showLastHintFromMenu() }
    @objc func fixOwlHintMenu(_ sender: Any?) { currentTab?.owl?.fixHintFromMenu() }
    @objc func dismissOwlHintMenu(_ sender: Any?) { currentTab?.owl?.dismissHintFromMenu() }
    @objc func explainSelectionMenu(_ sender: Any?) { currentTab?.inlineAssist(.explain) }
    @objc func rewriteSelectionMenu(_ sender: Any?) { currentTab?.inlineAssist(.rewrite) }
    @objc func checkGrammarWithAIMenu(_ sender: Any?) { currentTab?.checkGrammarWithAI() }
    @objc func scriptSafetyMenu(_ sender: Any?) { currentTab?.checkScriptSafety() }
    @objc func pickOwlHintSource(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let src = OwlHintSource(rawValue: raw) { Settings.shared.owlHintSource = src }
    }
    @objc func checkDocumentMenu(_ sender: Any?) {
        guard let tab = currentTab else { NSSound.beep(); return }
        tab.showCheckDocument()
    }
    @objc func privateInfoMenu(_ sender: Any?) {
        guard let tab = currentTab else { NSSound.beep(); return }
        tab.showPrivateInfo()
    }
    @objc func resetDismissedHints(_ sender: Any?) {
        OwlHub.shared.coordinator.resetNeverShown()
        NotificationCenter.default.post(name: .cedricOwlSettingsChanged, object: nil)
    }
    @objc func zoomIn(_ sender: Any?) { Settings.shared.fontSize += 1 }
    @objc func zoomOut(_ sender: Any?) { Settings.shared.fontSize -= 1 }
    @objc func zoomReset(_ sender: Any?) { Settings.shared.fontSize = Settings.defaultFontSize }
    /// The status bar's 75–200 % (the percent in the item's tag).
    @objc func zoomToPercent(_ sender: Any?) {
        guard let p = (sender as? NSMenuItem)?.tag, p > 0 else { return }
        Settings.shared.fontSize = Settings.defaultFontSize * CGFloat(p) / 100
    }
    @objc func pickLanguageMenu(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let l = Language(rawValue: raw) { currentTab?.setLanguage(l) }
    }
    @objc func pickLineEndingMenu(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let le = LineEnding(rawValue: raw) { currentTab?.convertLineEndingsWithUndo(to: le) }
    }
    /// Format › Reopen with Encoding… (⌥⇧⌘R): the picker, under the status bar's encoding.
    @objc func reopenWithEncodingMenu(_ sender: Any?) {
        currentTab?.showReopenEncodingPicker()
    }

    @objc func pickEncodingMenu(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let e = TextEncoding(rawValue: raw) { currentTab?.convertEncoding(to: e) }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let tab = currentTab
        let s = Settings.shared
        switch item.action {
        case #selector(toggleWrap(_:)): item.state = s.wrapLines ? .on : .off
        // View toggles say Show X / Hide X, no checkmark (UX review #7); attribute toggles keep theirs.
        case #selector(toggleInvisibles(_:)):
            setShowHide(item, shown: s.showInvisibles, show: String(localized: "Show Invisibles"), hide: String(localized: "Hide Invisibles"))
        case #selector(toggleLineNumbers(_:)):
            setShowHide(item, shown: s.showLineNumbers, show: String(localized: "Show Line Numbers"), hide: String(localized: "Hide Line Numbers"))
        case #selector(toggleSpellingWhileTyping(_:)): item.state = s.checkSpellingWhileTyping ? .on : .off
        case #selector(checkDocumentNow(_:)): return tab != nil
        // Disabled, with a tooltip saying why, until the build is set up for updates (Updater.swift).
        case #selector(checkForUpdates(_:)): return Updater.shared.validate(item)
        case #selector(showStatisticsMenu(_:)): return tab?.statusBar.counts.onClick != nil && tab?.statusBar.counts.isHidden == false
        // Explain & tidy (OwlTools.swift): on a selection that is one.
        case #selector(explainRegexMenu(_:)): return tab?.canExplainRegex == true
        case #selector(decodeSelectionMenu(_:)): return tab?.canDecodeSelection == true
        case #selector(findTodosMenu(_:)): return tab != nil && tab?.isLargeDocument == false
        // Not in data files (JSON, YAML, INI, XML, CSV/TSV): nothing there is checked.
        case #selector(fixTyposMenu(_:)): return tab?.spellingChecksThisDocument == true
        // Plain Text and Markdown only, with grammar on, not in large mode.
        case #selector(fixGrammarMenu(_:)): return tab?.grammar.mayCheck == true
        case #selector(toggleGrammar(_:)): item.state = s.checkGrammar ? .on : .off
        case #selector(showOwlOptionsMenu(_:)), #selector(toggleOwlQuietMenu(_:)):
            if item.action == #selector(toggleOwlQuietMenu(_:)) {
                item.title = OwlHub.shared.coordinator.isQuiet ? String(localized: "Resume Hints") : String(localized: "Quiet for 1 Hour")
            }
            return tab?.owl != nil
        case #selector(showOwlHintMenu(_:)): return tab?.owl?.canShowLastHint == true
        case #selector(fixOwlHintMenu(_:)): return tab?.owl?.canFixHint == true
        case #selector(dismissOwlHintMenu(_:)): return tab?.owl?.canDismissHint == true
        case #selector(toggleOwl(_:)): setShowHide(item, shown: s.showOwl, show: String(localized: "Show Cedric"), hide: String(localized: "Hide Cedric"))
        // On for every tab; shown for the file types that have a set.
        case #selector(toggleContextBarMenu(_:)):
            setShowHide(item, shown: s.showContextBar, show: String(localized: "Show Context Bar"), hide: String(localized: "Hide Context Bar"))
        case #selector(askCedricMenu(_:)): return s.owlChat && tab?.canAskCedric == true
        case #selector(explainSelectionMenu(_:)): return tab?.canInlineAssist(.explain) == true
        case #selector(rewriteSelectionMenu(_:)): return tab?.canInlineAssist(.rewrite) == true
        case #selector(checkGrammarWithAIMenu(_:)): return s.owlChat && tab?.canCheckGrammarWithAI == true
        case #selector(scriptSafetyMenu(_:)): return tab?.canCheckScriptSafety == true
        case #selector(pickOwlHintSource(_:)):
            // "Rules + AI" stays off until an AI provider registers.
            let ai = OwlHub.shared.registry.hasAIProvider
            let effective = ai ? s.owlHintSource : .rules
            item.state = (item.representedObject as? String) == effective.rawValue ? .on : .off
            return s.showOwl && (item.representedObject as? String == OwlHintSource.rules.rawValue || ai)
        case #selector(checkDocumentMenu(_:)), #selector(privateInfoMenu(_:)): return tab != nil
        case #selector(resetDismissedHints(_:)):
            return !OwlHub.shared.coordinator.never.isEmpty
        case #selector(toggleOutlineMenu(_:)):
            setShowHide(item, shown: tab?.outlineVisible == true, show: String(localized: "Show Outline"), hide: String(localized: "Hide Outline"))
            return tab?.doc.language.hasOutline == true
        case #selector(toggleBacklinksMenu(_:)):
            setShowHide(item, shown: tab?.backlinksVisible == true, show: String(localized: "Show Backlinks"), hide: String(localized: "Hide Backlinks"))
            return tab?.backlinksApply == true
        case #selector(toggleTagsMenu(_:)):
            setShowHide(item, shown: tab?.tagsVisible == true, show: String(localized: "Show Tags"), hide: String(localized: "Hide Tags"))
            return tab != nil
        case #selector(goToHeadingMenu(_:)):
            return tab?.doc.language.hasOutline == true
        case #selector(exportHTMLMenu(_:)), #selector(exportPDFMenu(_:)),
             #selector(copyAsHTMLMenu(_:)), #selector(copyAsRichTextMenu(_:)):
            return tab?.doc.language == .markdown
        case #selector(togglePreview(_:)):
            setShowHide(item, shown: tab?.previewVisible == true, show: String(localized: "Show Preview"), hide: String(localized: "Hide Preview"))
            return tab?.previewApplies == true
        case #selector(toggleDetachPreview(_:)):
            item.title = tab?.previewDetached == true ? String(localized: "Attach Preview") : String(localized: "Detach Preview")
            return tab?.previewApplies == true
        case #selector(togglePreviewJavaScript(_:)):
            item.state = tab?.previewAllowsJavaScript == true ? .on : .off
            return tab?.previewVisible == true && tab?.preview != nil
        case #selector(togglePreviewNetwork(_:)):
            item.state = tab?.previewAllowsNetwork == true ? .on : .off
            return tab?.previewVisible == true && tab?.preview != nil
        // The preview bar's buttons: shown in the bar and enabled there.
        case #selector(refreshPreviewMenu(_:)): return tab?.previewBarEnables(.refresh) == true
        case #selector(togglePreviewSyncMenu(_:)):
            item.state = tab?.previewVisible == true && tab?.previewSyncsScroll == true ? .on : .off
            return tab?.previewBarEnables(.syncScroll) == true
        case #selector(previewZoomInMenu(_:)): return tab?.previewBarEnables(.zoomIn) == true
        case #selector(previewZoomOutMenu(_:)): return tab?.previewBarEnables(.zoomOut) == true
        case #selector(previewResetSortMenu(_:)): return tab?.previewBarEnables(.sortReset) == true
        case #selector(previewBackMenu(_:)): return tab?.previewBarEnables(.back) == true
        case #selector(previewForwardMenu(_:)): return tab?.previewBarEnables(.forward) == true
        case #selector(previewHomeMenu(_:)): return tab?.previewBarEnables(.home) == true
        case #selector(pickLanguageMenu(_:)): item.state = (item.representedObject as? String) == tab?.doc.language.rawValue ? .on : .off
        case #selector(pickLineEndingMenu(_:)):
            // A tab holding a binary file can't be converted (BinaryHeldPolicy).
            item.state = (item.representedObject as? String) == tab?.doc.lineEnding.rawValue ? .on : .off
            return BinaryHeldPolicy.allowsLineEndingConversion(binaryBlocksSave: tab?.binaryBlocksSave == true)
        case #selector(reopenWithEncodingMenu(_:)): return tab?.doc.fileURL != nil
        case #selector(pickEncodingMenu(_:)): item.state = (item.representedObject as? String) == tab?.doc.encoding.rawValue ? .on : .off
        case #selector(reopenClosedTab(_:)): return !closedTabs.isEmpty
        case #selector(toggleFloatOnTop(_:)):
            // An attribute toggle: a checkmark, not Show/Hide. The palette
            // and a sheet can be key; the document window behind them is the one.
            let target = floatTargetWindow()
            item.state = target.map { windowFloats($0) } == true ? .on : .off
            return target != nil
        case #selector(goToLine(_:)):
            // A PDF tab shows "Go to Page…", a file shown as hex "Go to Offset…".
            item.title = tab?.hexPane != nil ? String(localized: "Go to Offset…") : String(localized: "Go to Line…")
            return tab != nil
        case #selector(saveDocument(_:)), #selector(saveDocumentAs(_:)):
            return tab != nil && tab?.binaryBlocksSave != true
        case #selector(showFind(_:)), #selector(showReplace(_:)),
             #selector(findNextMatch(_:)), #selector(findPreviousMatch(_:)), #selector(useSelectionForFind(_:)):
            return tab != nil
        case #selector(printDocument(_:)):
            // A file shown as hex has no text to print: the pages came out empty.
            return tab != nil && tab?.hexPane == nil
        default: return validateWritingItem(item) ?? validateSplitItem(item) ?? validateReplaceInFilesItem(item) ?? validateFolderItem(item) ?? validateMultiCaretItem(item) ?? validateFoldingItem(item) ?? validateGitItem(item) ?? validateMarkdownItem(item) ?? validateEditingItem(item) ?? validateIndentationItem(item) ?? validateFileItem(item) ?? validateFilterItem(item) ?? validateToolItem(item)
        }
        return true
    }
}

func trace(_ s: String) {
    if DevEnvironment.values["CEDRIC_TRACE"] == "1" { FileHandle.standardError.write(Data("trace: \(s)\n".utf8)) }
}
