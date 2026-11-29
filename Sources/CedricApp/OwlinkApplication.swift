import AppKit
import CedricCore

/// The application object (main.swift makes it, so `NSApp` is this). Its
/// one job: a quit ends the Move to Applications sheet when one is up
/// (MoveToApplications.dismissForQuit) and then goes through. AppKit
/// doesn't quit while a sheet is showing, so without this Owlink couldn't
/// be quit until the prompt was answered. A quit comes in two ways:
///
/// - `terminate`: the Quit menu item and ⌘Q.
/// - The Quit Apple event (Quit in the Dock, another app or a script
///   asking, logout and shutdown). AppKit's own handler for it refuses,
///   with a beep, while a sheet is up, before it gets to `terminate` or
///   the delegate. So Owlink handles that event itself (`handleQuitEvent`).
final class OwlinkApplication: NSApplication {
    /// "The user cancelled" (userCanceledErr): the reply to a Quit event
    /// that didn't end in a quit, which stops the logout that asked.
    private static let userCanceled: Int32 = -128

    /// AppKit sets its Apple event handlers in here; ours for Quit goes in
    /// after, in its place.
    override func finishLaunching() {
        super.finishLaunching()
        NSAppleEventManager.shared().setEventHandler(
            self, andSelector: #selector(handleQuitEvent(_:withReplyEvent:)),
            forEventClass: AEEventClass(kCoreEventClass), andEventID: AEEventID(kAEQuitApplication))
    }

    override func terminate(_ sender: Any?) {
        switch QuitWhilePrompt.decide(sheetWasUp: MoveToApplications.dismissForQuit()) {
        case .terminateNow:
            super.terminate(sender)
        case .endSheetThenTerminateNextTurn:
            // A turn of the main queue later: AppKit has taken the sheet
            // down by then, and the quit goes through as usual
            // (applicationShouldTerminate, the session save).
            nonisolated(unsafe) let sender = sender
            DispatchQueue.main.async { self.quit(sender) }
        }
    }

    private func quit(_ sender: Any?) {
        super.terminate(sender)
    }

    /// The Quit Apple event. The prompt's sheet up: ends it and quits a
    /// turn later, as `terminate` does. Otherwise what AppKit's handler
    /// did: refuses with a beep while some other sheet or alert is up,
    /// else quits; a quit that doesn't happen (refused, or cancelled: the
    /// session couldn't be saved and the user kept Owlink open) is
    /// answered with "the user cancelled".
    @objc private func handleQuitEvent(_ event: NSAppleEventDescriptor, withReplyEvent reply: NSAppleEventDescriptor) {
        switch QuitWhilePrompt.decide(sheetWasUp: MoveToApplications.dismissForQuit()) {
        case .endSheetThenTerminateNextTurn:
            DispatchQueue.main.async { self.quit(nil) }
        case .terminateNow:
            if modalWindow != nil || windows.contains(where: { $0.attachedSheet != nil }) {
                NSSound.beep()
            } else {
                super.terminate(nil)
            }
            // Still here: Owlink isn't quitting.
            reply.setParam(NSAppleEventDescriptor(int32: Self.userCanceled), forKeyword: AEKeyword(keyErrorNumber))
        }
    }
}
