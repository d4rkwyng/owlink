import AppKit
import CedricCore

/// "Move Owlink to your Applications folder?" at launch, when Owlink runs
/// through App Translocation, from a mounted disk image, or as any copy
/// outside Applications, downloaded or not (AppLocation.shouldOffer).
/// Sparkle can't update the app from any of those. Move copies the app
/// into Applications (AppMover: the copy must be this running app, by
/// signature and code hash, and only the copy loses its quarantine), then
/// quits and reopens from there. Not Now asks again next launch; "Don't
/// ask again" with Not Now stops asking (the
/// OwlinkMoveToApplicationsSuppressed user default).
///
/// Not in a check or debug build (it runs from .build or dist/ by design),
/// and only once launch is done (after the first frame): the app is
/// running, so Gatekeeper has already passed it and the user has opened it.
///
/// The prompt and every alert after it is a sheet on a window, never an
/// app-modal alert: Owlink still quits on a Quit event or ⌘Q while one is
/// showing, and then nothing is recorded, so the next launch asks again.
/// With no window to put it on, nothing is shown until there is one
/// (MovePromptPlacement, `present`).
@MainActor
enum MoveToApplications {
    static let suppressKey = "OwlinkMoveToApplicationsSuppressed"

    static func offerIfNeeded() {
        // A check or debug build never asks (it runs from .build or dist/).
        guard !DevEnvironment.checksEnabled else { return }
        let location = AppLocation.current()
        guard AppLocation.shouldOffer(location, bundle: Bundle.main.bundleURL, checksEnabled: DevEnvironment.checksEnabled,
                                      suppressed: UserDefaults.standard.bool(forKey: suppressKey))
        else { return }
        offer(location)
    }

    private static func offer(_ location: AppLocation) {
        let source = Bundle.main.bundleURL
        let fs = LiveAppInstallFileSystem()
        let plan: AppMovePlan
        do {
            plan = try AppMovePlan.make(location: location, source: source,
                                        folders: AppLocation.applicationsFolders(), fs: fs)
        } catch {
            NSLog("Owlink: Move to Applications not offered: %@", String(describing: error))
            return
        }

        let alert = NSAlert()
        alert.messageText = String(localized: "Move Owlink to your Applications folder?")
        alert.informativeText = explanation(location, plan)
        alert.addButton(withTitle: String(localized: "Move to Applications"))
        alert.addButton(withTitle: String(localized: "Not Now"))
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = String(localized: "Don’t ask again")
        NSApp.activate(ignoringOtherApps: true)
        present(alert) { answer in
            // Only Not Now with the box ticked stops the asking: not Move,
            // and not a sheet that went away without an answer.
            if alert.suppressionButton?.state == .on && answer == .alertSecondButtonReturn {
                UserDefaults.standard.set(true, forKey: suppressKey)
            }
            guard answer == .alertFirstButtonReturn else { return }
            confirmReplace(plan) { replace in install(plan, fs: fs, replace: replace) }
        }
    }

    /// Another Owlink is already at the destination: asks before replacing
    /// it. `go(true)` after Replace, `go(false)` when there is nothing to
    /// replace; Cancel, or that Owlink being open, ends the move.
    private static func confirmReplace(_ plan: AppMovePlan, go: @escaping @MainActor (Bool) -> Void) {
        guard plan.destinationExists && !plan.destinationIsOriginal else { go(false); return }
        let ask = NSAlert()
        ask.messageText = String(localized: "Replace the Owlink in \(plan.folder.lastPathComponent)?")
        ask.informativeText = String(localized: "There is already an Owlink at \(plan.destination.path). It will go to the Trash.")
        ask.addButton(withTitle: String(localized: "Replace"))
        ask.addButton(withTitle: String(localized: "Cancel"))
        present(ask) { answer in
            guard answer == .alertFirstButtonReturn else { return }
            if NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
                .contains(where: { $0.processIdentifier != getpid() && $0.bundleURL.map { AppMovePlan.same($0, plan.destination) } == true }) {
                report(String(localized: "The Owlink in \(plan.folder.lastPathComponent) is open. Quit it, then try again next launch."))
                return
            }
            go(true)
        }
    }

    private static func install(_ plan: AppMovePlan, fs: LiveAppInstallFileSystem, replace: Bool) {
        let outcome: AppMover.Outcome
        do {
            outcome = try AppMover(fs: fs).install(plan, replaceExisting: replace)
        } catch {
            report(String(localized: "Owlink couldn’t be moved to \(plan.folder.path): \(describe(error)). It keeps running from where it is."))
            return
        }
        if let left = outcome.originalLeftBehind {
            NSLog("Owlink: moved; the original at %@ couldn't go to the Trash", left.path)
        }
        if let left = outcome.replacedLeftBehind {
            NSLog("Owlink: moved; the replaced Owlink, now at %@, couldn't go to the Trash", left.path)
        }
        relaunch(outcome.installed)
    }

    private static func explanation(_ location: AppLocation, _ plan: AppMovePlan) -> String {
        let why: String
        switch location {
        case .translocated:
            why = String(localized: "macOS is running Owlink from a temporary read-only copy (App Translocation), so Owlink can’t update itself.")
        case .diskImage:
            why = String(localized: "Owlink is running from the disk image, so it can’t update itself and goes away when the disk image is ejected.")
        default:
            why = String(localized: "Owlink is running from \(plan.source.deletingLastPathComponent().path), so it can’t update itself.")
        }
        return why + " " + String(localized: "Owlink can copy itself to \(plan.folder.path) and reopen from there.")
    }

    private static func describe(_ error: Error) -> String {
        switch error as? AppMoveError {
        case .copyFailed: return String(localized: "the copy failed")
        case .signatureInvalid: return String(localized: "the copy’s code signature didn’t check out")
        case .quarantineRemovalFailed: return String(localized: "the copy couldn’t be prepared")
        case .replaceFailed: return String(localized: "the Owlink already there couldn’t be replaced")
        case .noWritableApplicationsFolder: return String(localized: "no Applications folder Owlink can write to")
        case .destinationExists: return String(localized: "an Owlink is already there")
        case .destinationChanged: return String(localized: "the Owlink there was replaced while Owlink was asking, so it was left alone")
        case nil: return error.localizedDescription
        }
    }

    private static func report(_ text: String, moved: Bool = false) {
        let a = NSAlert()
        a.alertStyle = moved ? .informational : .warning
        a.messageText = moved ? String(localized: "Owlink was moved") : String(localized: "Owlink wasn’t moved")
        a.informativeText = text
        present(a) { _ in }
    }

    // MARK: Sheets only

    /// The one alert still waiting for a window, and the observers that
    /// wait for it (both empty when nothing waits).
    private static var waiting: (@MainActor () -> Void)?
    private static var windowObservers: [NSObjectProtocol] = []

    /// The sheet that is up right now and the window it is on (nil when
    /// none is): what a quit has to end.
    private static var sheet: (parent: NSWindow, alert: NSAlert)?

    /// Owlink is asked to quit (OwlinkApplication.terminate): ends the
    /// sheet that is up, unanswered, and forgets an alert still waiting
    /// for a window. True when a sheet was up; the caller then quits a
    /// turn later, once it is down. The answer it ends with is neither
    /// Move nor Not Now, so nothing is recorded and no move starts: the
    /// next launch asks again.
    static func dismissForQuit() -> Bool {
        stopWaiting()
        guard let up = sheet else { return false }
        sheet = nil
        up.parent.endSheet(up.alert.window, returnCode: .abort)
        return true
    }

    private static var isTerminating: Bool {
        (NSApp.delegate as? AppDelegate)?.terminating ?? false
    }

    /// The window a sheet goes on: the main or key window when it will do,
    /// else the frontmost one that will (MovePromptPlacement.isPresentable).
    /// Never a window with a sheet on it already.
    private static func presentableWindow() -> NSWindow? {
        ([NSApp.mainWindow, NSApp.keyWindow].compactMap { $0 } + NSApp.orderedWindows).first {
            MovePromptPlacement.isPresentable(visible: $0.isVisible, isPanel: $0 is NSPanel, isSheet: $0.isSheet,
                                              hasSheet: $0.attachedSheet != nil, canBecomeMain: $0.canBecomeMain)
        }
    }

    /// Shows `alert` as a sheet on a window and hands its answer to `done`;
    /// the only way an alert in this file is shown. No window: waits for
    /// one, with nothing shown and `done` not called. Quitting: drops it.
    /// `done` runs a turn of the main queue after the answer, once AppKit
    /// has taken the sheet away, so whatever it shows or starts next (the
    /// next sheet, the quit) never finds this one still up. A quit begun
    /// by then: `done` isn't called, so nothing is recorded and no move
    /// starts.
    private static func present(_ alert: NSAlert, then done: @escaping @MainActor (NSApplication.ModalResponse) -> Void) {
        let window = presentableWindow()
        switch MovePromptPlacement.decide(hasPresentableWindow: window != nil, terminating: isTerminating) {
        case .drop:
            stopWaiting()
        case .waitForWindow:
            wait { present(alert, then: done) }
        case .attachSheet:
            guard let window else { return }
            stopWaiting()
            sheet = (window, alert)
            alert.beginSheetModal(for: window) { answer in
                if sheet?.alert === alert { sheet = nil }
                DispatchQueue.main.async {
                    guard !isTerminating else { return }
                    done(answer)
                }
            }
        }
    }

    /// Runs `work` once, when a window becomes key or main and there is a
    /// window for a sheet (or the app is quitting: `present` then drops
    /// the alert). No timer: only those two notifications, and the
    /// observers are removed (`stopWaiting`) before `work` runs. A window
    /// that isn't right for a sheet (a panel, a window with a sheet on it)
    /// leaves them in place. They also cover a window whose own sheet is
    /// in the way: it becomes key again when that sheet ends, so no
    /// observer for the sheet ending is needed.
    private static func wait(_ work: @escaping @MainActor () -> Void) {
        waiting = work
        guard windowObservers.isEmpty else { return }
        windowObservers = [NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { windowArrived() }
            }
        }
    }

    private static func windowArrived() {
        guard waiting != nil else { stopWaiting(); return }
        // A turn later: the window is done coming up, or the sheet that
        // was on it is gone, not in the middle of either.
        DispatchQueue.main.async { retry() }
    }

    /// Still nothing to put a sheet on: keeps waiting. `present` looks for
    /// the window again, and waits again if it has gone.
    private static func retry() {
        guard let work = waiting else { return }
        guard isTerminating || presentableWindow() != nil else { return }
        stopWaiting()
        work()
    }

    private static func stopWaiting() {
        windowObservers.forEach(NotificationCenter.default.removeObserver)
        windowObservers = []
        waiting = nil
    }

    /// Quits and reopens the installed copy once this process is gone.
    private static func relaunch(_ app: URL) {
        let cmd = AppMover.relaunchCommand(pid: getpid(), app: app)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: cmd[0])
        p.arguments = Array(cmd.dropFirst())
        do { try p.run() } catch {
            report(String(localized: "Owlink is now in \(app.deletingLastPathComponent().path). Quit and open it from there."),
                   moved: true)
            return
        }
        NSApp.terminate(nil)
        // Still here: the quit was cancelled (a save failed, Save As…).
        // The helper reopens the new copy if Owlink quits within a minute.
        // A turn later: a Save As panel the cancelled quit queued comes
        // first, and this sheet after it, not under it.
        DispatchQueue.main.async {
            report(String(localized: "Owlink is now in \(app.deletingLastPathComponent().path), but this window didn’t close. Quit Owlink and open it from there."),
                   moved: true)
        }
    }
}
