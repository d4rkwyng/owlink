import Foundation

/// Where the "Move Owlink to your Applications folder?" prompt, and each
/// alert that follows it, goes (MoveToApplications.swift in the app): a
/// sheet on a window, or nothing yet. There is no app-modal case on
/// purpose: an app-modal alert holds up a Quit event and ⌘Q for as long as
/// it is showing, and a sheet doesn't.
public enum MovePromptPlacement: Equatable, Sendable, CaseIterable {
    /// A window is there: the alert is a sheet on it.
    case attachSheet
    /// No window to hold a sheet yet: show nothing, record nothing, and
    /// decide again when a window comes.
    case waitForWindow
    /// The app is quitting: the alert is not shown at all.
    case drop

    /// - hasPresentableWindow: a window that passes `isPresentable` exists.
    /// - terminating: the quit is under way (the session is saved).
    public static func decide(hasPresentableWindow: Bool, terminating: Bool) -> MovePromptPlacement {
        if terminating { return .drop }
        return hasPresentableWindow ? .attachSheet : .waitForWindow
    }

    /// A window a sheet can go on: on screen, an ordinary window (not a
    /// panel such as Find in Files or the color panel), not itself a
    /// sheet, one that can be the main window, and with no sheet on it
    /// already (`hasSheet`: a second sheet would queue up behind a Save
    /// or "changed on disk" sheet and come out of nowhere when that ends).
    public static func isPresentable(visible: Bool, isPanel: Bool, isSheet: Bool, hasSheet: Bool,
                                     canBecomeMain: Bool) -> Bool {
        visible && !isPanel && !isSheet && !hasSheet && canBecomeMain
    }
}

/// What a quit does about the prompt (OwlinkApplication.terminate in the
/// app): AppKit doesn't finish a quit while a sheet is showing, so the
/// sheet is ended first, unanswered, and the quit goes on once it is down.
public enum QuitWhilePrompt: Equatable, Sendable, CaseIterable {
    /// No prompt sheet was up: quit as usual.
    case terminateNow
    /// A prompt sheet was up and has just been ended: quit on the next
    /// turn of the main queue, when AppKit has taken it down.
    case endSheetThenTerminateNextTurn

    /// - sheetWasUp: one of the prompt's sheets was showing and was ended
    ///   for this quit.
    public static func decide(sheetWasUp: Bool) -> QuitWhilePrompt {
        sheetWasUp ? .endSheetThenTerminateNextTurn : .terminateNow
    }
}
