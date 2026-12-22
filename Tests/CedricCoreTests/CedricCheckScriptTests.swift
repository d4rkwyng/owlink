import Foundation
import Testing

#if os(macOS)
@testable import CedricCore

/// `cedric --check` runs the binary of the app the script lives in, passes
/// its arguments and exit status through, and never calls `open`.
@Suite(.offPool) struct CedricCheckScriptTests {
    let fm = FileManager.default

    struct Run { var status: Int32; var out: String; var err: String }

    func run(_ script: URL, _ args: [String], env: [String: String] = [:], cwd: URL? = nil) throws -> Run {
        let p = Process()
        p.executableURL = script
        p.arguments = args
        var e = ProcessInfo.processInfo.environment
        for (k, v) in env { e[k] = v }
        p.environment = e
        if let cwd { p.currentDirectoryURL = cwd }
        let o = Pipe(), er = Pipe()
        p.standardOutput = o; p.standardError = er
        try p.run()
        let od = o.fileHandleForReading.readDataToEndOfFile(), ed = er.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return Run(status: p.terminationStatus, out: String(decoding: od, as: UTF8.self), err: String(decoding: ed, as: UTF8.self))
    }

    /// A fake app: the script in Resources, and a MacOS/Cedric that prints its arguments.
    func fakeApp(_ base: URL) throws -> (script: URL, opened: URL) {
        let app = base.appendingPathComponent("lib/Owlink.app/Contents")
        try fm.createDirectory(at: app.appendingPathComponent("Resources"), withIntermediateDirectories: true)
        try fm.createDirectory(at: app.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let script = app.appendingPathComponent("Resources/cedric")
        try fm.copyItem(at: root.appendingPathComponent("Scripts/cedric"), to: script)
        let bin = app.appendingPathComponent("MacOS/Cedric")
        try "#!/bin/bash\nfor a in \"$@\"; do echo \"arg:$a\"; done\nexit 1\n".write(to: bin, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.path)
        return (script, base)
    }

    @Test func checkRunsTheBundlesBinaryThroughASymlink() throws {
        let base = fm.temporaryDirectory.appendingPathComponent("cedric-check-script-\(UUID().uuidString)")
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        let (script, _) = try fakeApp(base)
        let bin = base.appendingPathComponent("bin")
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        let link = bin.appendingPathComponent("cedric")
        try fm.createSymbolicLink(atPath: link.path, withDestinationPath: "../lib/Owlink.app/Contents/Resources/cedric")
        let r = try run(link, ["--check", "a file.md", "--json"])
        #expect(r.out == "arg:--check\narg:a file.md\narg:--json\n", "\(r.out) \(r.err)")
        #expect(r.status == 1)
    }

    @Test func checkOnTheScriptItself() throws {
        let base = fm.temporaryDirectory.appendingPathComponent("cedric-check-script-\(UUID().uuidString)")
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        let (script, _) = try fakeApp(base)
        let r = try run(script, ["--check", "x.txt"])
        #expect(r.out == "arg:--check\narg:x.txt\n")
    }

    @Test func missingBinaryExitsTwo() throws {
        let base = fm.temporaryDirectory.appendingPathComponent("cedric-check-script-\(UUID().uuidString)")
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let script = base.appendingPathComponent("cedric")
        try fm.copyItem(at: root.appendingPathComponent("Scripts/cedric"), to: script)
        let r = try run(script, ["--check", "x.txt"], env: ["CEDRIC_APP": base.appendingPathComponent("Nowhere.app").path])
        #expect(r.status == 2)
        #expect(r.err.contains("cannot find Owlink's binary"))
    }

    @Test func helpMentionsCheck() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let r = try run(root.appendingPathComponent("Scripts/cedric"), ["--help"])
        #expect(r.status == 0)
        #expect(r.out.contains("cedric --check file ..."))
        #expect(r.out.contains("CEDRIC_DRY_RUN"))
    }
}

#endif
