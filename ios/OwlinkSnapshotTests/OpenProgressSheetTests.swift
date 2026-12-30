import XCTest
import UIKit

/// The notice of a big file that is read before the browser is ready to show anything (a file opened at launch).
@MainActor
final class OpenProgressSheetTests: XCTestCase {
    /// Puts a sheet up only when told to, as the document browser does while it is still coming up.
    private final class LateHost: UIViewController {
        var up: (() -> Void)?
        override func present(_ sheet: UIViewController, animated: Bool, completion: (() -> Void)? = nil) { up = completion ?? {} }
    }

    private func shown(over host: LateHost) -> OpenProgressSheet {
        let sheet = OpenProgressSheet(name: "big.txt", bytes: 48_000_000)
        sheet.show(over: host, after: 0)
        let end = Date().addingTimeInterval(5)
        while host.up == nil, Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        XCTAssertNotNil(host.up, "the notice was asked for")
        return sheet
    }

    /// FIX: the editor was presented before the notice was up, and refused; the notice then stayed for good.
    func testTheEditorWaitsForANoticeThatIsStillComingUp() {
        let host = LateHost()
        let sheet = shown(over: host)
        var went = 0
        sheet.close { went += 1 }
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(went, 0, "the editor was presented over a notice that wasn't up yet")
        host.up?()
        XCTAssertEqual(went, 1)
    }

    /// GUARD: a notice that never comes up doesn't keep the file from opening.
    func testANoticeThatNeverComesUpIsNotWaitedForForever() {
        let host = LateHost()
        let sheet = shown(over: host)
        sheet.patience = 0.2
        var went = 0
        sheet.close { went += 1 }
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        XCTAssertEqual(went, 1)
        host.up?()
        XCTAssertEqual(went, 1, "the file opened twice")
    }
}
