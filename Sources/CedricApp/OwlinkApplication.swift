import AppKit
import CedricCore

/// The application object (main.swift makes it, so `NSApp` is this). Its
/// one job: a quit, however it is asked for (the Quit menu item and ⌘Q,
/// Quit in the Dock, a Quit Apple event: all of them come through
/// `terminate`), first ends the Move to Applications sheet when one is up
/// (MoveToApplications.dismissForQuit). AppKit doesn't finish a quit
/// while a sheet is showing, so without this Owlink couldn't be quit until
/// the prompt was answered.
final class OwlinkApplication: NSApplication {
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
}
