import Foundation

/// What the editor does with an alert it must show (Keep Mine / Use Theirs)
/// given what is on screen: the decision, apart from UIKit.
enum AlertPresentation {
    enum Top: Equatable { case nothing, sheet, goToLine, otherAlert }
    enum Step: Equatable {
        /// Present on the top controller.
        case present
        /// Present on the Go to Line alert, then check UIKit took it (else dismiss Go to Line and retry).
        case presentThenCheck
        /// Another alert is up: look again shortly.
        case wait
        case giveUp
    }

    static func step(top: Top, triesLeft: Int) -> Step {
        switch top {
        case .nothing, .sheet: return .present
        case .goToLine: return .presentThenCheck
        case .otherAlert: return triesLeft > 0 ? .wait : .giveUp
        }
    }
}
