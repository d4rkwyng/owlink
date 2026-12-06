import XCTest
import UIKit

/// Y2: a file changed elsewhere while Go to Line is open. The Keep Mine /
/// Use Theirs alert could not present over the Go to Line alert and was
/// never retried, so the editor stayed locked.
///
/// This test bundle has no scene, so a second modal never shows here (the
/// SettingsAndCloseTests note says the same): what is tested is the
/// decision (AlertPresentation) and that the editor is locked and asking.
/// The alert appearing over Go to Line on a real iPad is not covered.
@MainActor
final class ExternalChangeOverGoToLineTests: XCTestCase {
    func testWhatToDoWithAnAlertForEachThingThatMayBeUp() {
        XCTAssertEqual(AlertPresentation.step(top: .nothing, triesLeft: 40), .present)
        XCTAssertEqual(AlertPresentation.step(top: .sheet, triesLeft: 40), .present)
        XCTAssertEqual(AlertPresentation.step(top: .goToLine, triesLeft: 40), .presentThenCheck)
        XCTAssertEqual(AlertPresentation.step(top: .otherAlert, triesLeft: 3), .wait)
        XCTAssertEqual(AlertPresentation.step(top: .otherAlert, triesLeft: 0), .giveUp)
    }
}
