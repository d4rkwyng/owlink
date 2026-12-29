import Foundation
import Testing

/// astra-365: `cedric -w` returns 0 only when the tab closed (or Owlink quit in order): the app takes the marker file
/// away then. An app that is gone with the marker still there crashed or was forced to quit, and `git commit` must not
/// go on with a message nobody finished. `open`, `pgrep` and `getconf` are stand-ins and HOME is a fresh folder:
/// nothing is launched and no real file is touched.
@Suite(.offPool) struct LauncherWaitTests {
    /// What the stand-ins do with the marker: `open` and `pgrep` are bash lines.
    private func wait(open: String = ":", pgrep: String) throws -> (status: Int32, error: String, left: [String]) {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("launcher-wait-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: base) }
        let bin = base.appendingPathComponent("bin"), tmp = base.appendingPathComponent("tmp")
        for d in [bin, tmp, base.appendingPathComponent("Library/Application Support")] {
            try fm.createDirectory(at: d, withIntermediateDirectories: true)
        }
        for (name, body) in ["open": open, "pgrep": pgrep, "getconf": "echo \"$TMP_FOR_TEST\""] {
            let f = bin.appendingPathComponent(name)
            try "#!/bin/bash\n\(body)\n".write(to: f, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: f.path)
        }
        let file = base.appendingPathComponent("COMMIT_EDITMSG")
        try "draft\n".write(to: file, atomically: true, encoding: .utf8)
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [root.appendingPathComponent("Scripts/cedric").path, "-w", file.path]
        p.environment = ["HOME": base.path, "PATH": bin.path + ":/usr/bin:/bin:/usr/sbin:/sbin", "TMP_FOR_TEST": tmp.path]
        let err = Pipe()
        p.standardError = err
        p.standardOutput = FileHandle.nullDevice
        try p.run()
        let said = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        return (p.terminationStatus, said, try fm.contentsOfDirectory(atPath: tmp.path).filter { $0.hasPrefix("cedric-wait.") })
    }

    @Test func anAppThatIsGoneWithTheTabOpenIsAFailure() throws {
        let r = try wait(pgrep: "exit 1")
        #expect(r.status == 1, "git would commit the unfinished message")
        #expect(r.error.contains("Owlink closed unexpectedly"), "\(r.error)")
        #expect(r.left.isEmpty, "the marker is cleaned up")
    }

    @Test func aClosedTabAndANormalQuitSucceed() throws {
        let take = "rm -f \"$TMP_FOR_TEST\"/cedric-wait.*"
        // The tab closes while Owlink runs on.
        let closed = try wait(pgrep: take + "; exit 0")
        #expect(closed.status == 0 && closed.error.isEmpty, "\(closed)")
        // Owlink takes the marker away as it quits, between the script's two looks.
        let quit = try wait(pgrep: take + "; exit 1")
        #expect(quit.status == 0 && quit.error.isEmpty, "\(quit)")
    }
}
