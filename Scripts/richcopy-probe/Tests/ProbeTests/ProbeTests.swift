import XCTest
import ProbeKit
/// iOS: `xcodebuild test -scheme Probe -destination 'platform=iOS Simulator,...'` (see README.md). Reads the
/// fixtures from PROBE_FIXTURES (default: the repo's Tests/Fixtures/richcopy), writes PROBE_OUT.
final class ProbeTests: XCTestCase {
    func testProbe() throws {
        let env = ProcessInfo.processInfo.environment
        let dir = env["PROBE_FIXTURES"] ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Tests/Fixtures/richcopy").path
        let r = runAll(fixtures: dir)
        try r.json.write(toFile: env["PROBE_OUT"] ?? NSTemporaryDirectory() + "/richcopy-probe-ios.json", atomically: true, encoding: .utf8)
        print(r.summary)
        XCTAssertTrue(r.ok, r.summary)
    }
}
