import Foundation
import Testing
@testable import CedricCore

/// Where the "Move Owlink to your Applications folder?" prompt and its
/// follow-up alerts go (MovePromptPlacement.swift): a sheet on a window,
/// or wait for a window, or nothing while the app quits. Never an
/// app-modal alert: one of those keeps Owlink from quitting on a Quit
/// event or ⌘Q for as long as it is up.
@Suite struct MovePromptPlacementTests {
    @Test func aWindowGetsTheSheet() {
        #expect(MovePromptPlacement.decide(hasPresentableWindow: true, terminating: false) == .attachSheet)
    }

    @Test func noWindowWaitsForOne() {
        let placement = MovePromptPlacement.decide(hasPresentableWindow: false, terminating: false)
        #expect(placement == .waitForWindow)
        #expect(placement != .attachSheet)
        // Waiting isn't an answer: nothing is dropped, so the prompt still comes.
        #expect(placement != .drop)
    }

    @Test func aQuittingAppShowsNothing() {
        #expect(MovePromptPlacement.decide(hasPresentableWindow: true, terminating: true) == .drop)
        #expect(MovePromptPlacement.decide(hasPresentableWindow: false, terminating: true) == .drop)
    }

    /// Every placement there is: none of them is app-modal.
    @Test func thereIsNoModalPlacement() {
        #expect(Set(MovePromptPlacement.allCases) == [.attachSheet, .waitForWindow, .drop])
        for window in [true, false] {
            for terminating in [true, false] {
                let placement = MovePromptPlacement.decide(hasPresentableWindow: window, terminating: terminating)
                #expect(MovePromptPlacement.allCases.contains(placement))
                #expect(!String(describing: placement).lowercased().contains("modal"), "\(placement)")
            }
        }
    }

    /// Only a window on screen that can hold a sheet: not a panel, not a
    /// sheet itself, not a window that can't be the main one.
    @Test func onlyAnOrdinaryVisibleWindowTakesTheSheet() {
        #expect(MovePromptPlacement.isPresentable(visible: true, isPanel: false, isSheet: false, hasSheet: false, canBecomeMain: true))
        #expect(!MovePromptPlacement.isPresentable(visible: false, isPanel: false, isSheet: false, hasSheet: false, canBecomeMain: true))
        #expect(!MovePromptPlacement.isPresentable(visible: true, isPanel: true, isSheet: false, hasSheet: false, canBecomeMain: true))
        #expect(!MovePromptPlacement.isPresentable(visible: true, isPanel: false, isSheet: true, hasSheet: false, canBecomeMain: true))
        #expect(!MovePromptPlacement.isPresentable(visible: true, isPanel: false, isSheet: false, hasSheet: false, canBecomeMain: false))
    }

    /// A window with a sheet on it already (Save, "changed on disk") isn't
    /// one: the prompt would queue up behind that sheet.
    @Test func aWindowThatAlreadyHasASheetDoesNotTakeAnother() {
        #expect(!MovePromptPlacement.isPresentable(visible: true, isPanel: false, isSheet: false, hasSheet: true, canBecomeMain: true))
    }

    /// The only window has a sheet on it: the caller finds no window, so
    /// the prompt waits (for that window to become key again).
    @Test func onlyASheetOccupiedWindowWaits() {
        let occupied = MovePromptPlacement.isPresentable(visible: true, isPanel: false, isSheet: false, hasSheet: true, canBecomeMain: true)
        #expect(MovePromptPlacement.decide(hasPresentableWindow: occupied, terminating: false) == .waitForWindow)
        let free = MovePromptPlacement.isPresentable(visible: true, isPanel: false, isSheet: false, hasSheet: false, canBecomeMain: true)
        #expect(MovePromptPlacement.decide(hasPresentableWindow: free, terminating: false) == .attachSheet)
    }

    /// A quit while one of the prompt's sheets is up ends the sheet and
    /// quits a turn later; with none up it quits at once. Either way it
    /// quits: there is no case that keeps the app open for the prompt.
    @Test func aQuitEndsTheSheetAndStillQuits() {
        #expect(QuitWhilePrompt.decide(sheetWasUp: true) == .endSheetThenTerminateNextTurn)
        #expect(QuitWhilePrompt.decide(sheetWasUp: false) == .terminateNow)
        #expect(Set(QuitWhilePrompt.allCases) == [.terminateNow, .endSheetThenTerminateNextTurn])
        for quit in QuitWhilePrompt.allCases {
            #expect(String(describing: quit).lowercased().contains("terminate"), "\(quit)")
        }
    }

    /// The prompt is still due in a release build run from outside
    /// Applications, wherever that is (AppLocation.shouldOffer), and not in
    /// Applications, after "Don't ask again", or in a check or debug build.
    @Test func aReleaseBuildOutsideApplicationsStillOffers() {
        let app = URL(fileURLWithPath: "/Users/tester/GitHub/owlink/dist/Owlink.app", isDirectory: true)
        let outside: [AppLocation] = [
            .elsewhere(quarantined: false), .elsewhere(quarantined: true), .diskImage,
            .translocated(original: nil),
            .translocated(original: URL(fileURLWithPath: "/Users/tester/Downloads/Owlink.app", isDirectory: true)),
        ]
        for location in outside {
            #expect(AppLocation.shouldOffer(location, bundle: app, checksEnabled: false, suppressed: false), "\(location)")
            #expect(!AppLocation.shouldOffer(location, bundle: app, checksEnabled: false, suppressed: true), "\(location)")
            #expect(!AppLocation.shouldOffer(location, bundle: app, checksEnabled: true, suppressed: false), "\(location)")
        }
        #expect(!AppLocation.shouldOffer(.applications, bundle: URL(fileURLWithPath: "/Applications/Owlink.app", isDirectory: true),
                                         checksEnabled: false, suppressed: false))
    }
}

/// The prompt's source (Sources/CedricApp/MoveToApplications.swift, which
/// has no test target): its alerts are sheets, placed by
/// MovePromptPlacement, and nothing in it starts an app-modal session.
/// Static: nothing is built or launched.
@Suite struct MoveToApplicationsSourceTests {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// The file's code (a file in Sources/CedricApp): its `//` comment lines taken out.
    static func source(_ file: String = "MoveToApplications.swift") throws -> String {
        code(try String(contentsOf: root.appendingPathComponent("Sources/CedricApp/\(file)"), encoding: .utf8))
    }

    /// `text` without the lines that are only a `//` or `///` comment (a
    /// comment may say what the file doesn't do). A comment after code on
    /// a line stays: the line is still searched whole.
    static func code(_ text: String) -> String {
        text.components(separatedBy: "\n")
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
    }

    @Test func commentLinesAreNotSearched() {
        let text = "/// Never a.runModal() here.\n    // nor NSApp.runModal(for:)\nlet a = 1\n\tb.runModal() // really\nlet url = \"https://example.com\""
        #expect(Self.code(text) == "let a = 1\n\tb.runModal() // really\nlet url = \"https://example.com\"")
        #expect(!Self.code("  /// runModal\n// beginModalSession").contains("Modal"))
        #expect(Self.code("x.runModal()").contains("runModal"))
    }

    @Test func nothingInItIsAppModal() throws {
        let text = try Self.source()
        for banned in ["runModal", "beginModalSession"] {
            #expect(!text.contains(banned), "MoveToApplications.swift has \(banned): an app-modal alert blocks Quit")
        }
    }

    @Test func itsAlertsAreSheetsPlacedByMovePromptPlacement() throws {
        let text = try Self.source()
        #expect(text.contains("beginSheetModal(for:"))
        #expect(text.contains("MovePromptPlacement.decide("))
        // The three alerts (the offer, Replace?, the report) each go through the one presenter.
        #expect(text.components(separatedBy: "NSAlert()").count - 1 == 3)
        #expect(text.components(separatedBy: "beginSheetModal(for:").count - 1 == 1)
        // The suppression key is the one users already have.
        #expect(text.contains("\"OwlinkMoveToApplicationsSuppressed\""))
    }

    /// A sheet alone doesn't let Owlink quit: the quit has to end it. The
    /// app object is the one that does (OwlinkApplication.terminate), so
    /// main.swift must make that one and not the plain class.
    @Test func aQuitEndsTheSheet() throws {
        let prompt = try Self.source()
        #expect(prompt.contains("static func dismissForQuit() -> Bool"))
        #expect(prompt.contains("endSheet("))
        // Only Move and Not Now are answers: a sheet a quit ended is neither.
        #expect(prompt.contains("answer == .alertFirstButtonReturn"))
        #expect(prompt.contains("answer == .alertSecondButtonReturn"))
        #expect(!prompt.contains("answer != ."))

        let main = try Self.source("main.swift")
        #expect(main.contains("OwlinkApplication.shared"))
        #expect(!main.contains("NSApplication.shared"))

        let app = try Self.source("OwlinkApplication.swift")
        #expect(app.contains("final class OwlinkApplication: NSApplication"))
        #expect(app.contains("override func terminate("))
        #expect(app.contains("MoveToApplications.dismissForQuit()"))
        #expect(app.contains("QuitWhilePrompt.decide("))
        #expect(app.contains("super.terminate("))
        // The Quit Apple event: AppKit's handler refuses while a sheet is
        // up without ever calling terminate, so Owlink has its own, set
        // after AppKit's, and tells the sender when the quit didn't happen.
        #expect(app.contains("override func finishLaunching()"))
        #expect(app.contains("super.finishLaunching()"))
        #expect(app.contains("setEventHandler("))
        #expect(app.contains("kCoreEventClass"))
        #expect(app.contains("kAEQuitApplication"))
        #expect(app.contains("func handleQuitEvent("))
        #expect(app.contains("keyErrorNumber"))
        #expect(app.contains("-128"))
        #expect(app.components(separatedBy: "MoveToApplications.dismissForQuit()").count - 1 == 2)

        let delegate = try Self.source("AppDelegate.swift")
        #expect(delegate.contains("MoveToApplications.dismissForQuit()"))
    }
}
