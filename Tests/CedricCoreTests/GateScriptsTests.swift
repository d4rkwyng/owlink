import Foundation
import Testing

#if os(macOS)

/// Scripts/gate-tests.sh: the shell tests of the release and test gates
/// (verify-ios-trigger, ios-gate screenshots, perf-check, launch-check,
/// release.sh's ZIP guard). Each builds temporary inputs, with stub
/// executables for the app; nothing is built or launched for real.
@Suite(.offPool) struct GateScriptsTests {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    @Test func everyGateFailsClosedOnBadInputAndPassesOnGood() throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [Self.root.appendingPathComponent("Scripts/gate-tests.sh").path]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self)
        #expect(p.terminationStatus == 0, "\(text)")
        #expect(text.contains("gate-tests: all passed"))
    }
}

#endif
