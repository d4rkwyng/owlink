import Foundation
import Testing
@testable import CedricCore

/// astra-370: `cedric` follows a symlink chain to the Owlink.app it lives in.
/// With no arguments the script only runs `open`, so a fake `open` prints the
/// target. No token is read and the real app is not launched.
@Suite(.offPool) struct Astra370LauncherLinkTests {
    let fm = FileManager.default

    /// One relative link, invoked with the working directory at `/`.
    @Test func astra370RelativeLinkFindsTheApp_FIX() throws {
        let base = try makeBase()
        defer { try? fm.removeItem(at: base) }
        _ = try installScript(base.appendingPathComponent("lib/Owlink.app/Contents/Resources"))
        let bin = base.appendingPathComponent("bin")
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: bin.appendingPathComponent("cedric").path,
                                  withDestinationPath: "../lib/Owlink.app/Contents/Resources/cedric")
        try expectApp(launching: bin.appendingPathComponent("cedric"), base: base,
                      expected: base.appendingPathComponent("lib/Owlink.app"))
    }

    /// Link, then a link in another folder, then the script. One folder name has a space.
    @Test func astra370ChainOfRelativeLinksFindsTheApp_FIX() throws {
        let base = try makeBase()
        defer { try? fm.removeItem(at: base) }
        _ = try installScript(base.appendingPathComponent("lib/Owlink.app/Contents/Resources"))
        let mid = base.appendingPathComponent("other folder")
        let bin = base.appendingPathComponent("bin")
        try fm.createDirectory(at: mid, withIntermediateDirectories: true)
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: mid.appendingPathComponent("cedric").path,
                                  withDestinationPath: "../lib/Owlink.app/Contents/Resources/cedric")
        try fm.createSymbolicLink(atPath: bin.appendingPathComponent("cedric").path,
                                  withDestinationPath: "../other folder/cedric")
        try expectApp(launching: bin.appendingPathComponent("cedric"), base: base,
                      expected: base.appendingPathComponent("lib/Owlink.app"))
    }

    /// The folder that holds the relative link is reached through a directory
    /// symlink one level under the base, while the real bin is at deep/nest.
    /// A logical cd of that ".." lands on the decoy app at base/lib.
    @Test func astra370LinkInsideASymlinkedFolderFindsTheApp_FIX() throws {
        let base = try makeBase()
        defer { try? fm.removeItem(at: base) }
        let nest = base.appendingPathComponent("deep/nest")
        _ = try installScript(nest.appendingPathComponent("lib/Owlink.app/Contents/Resources"))
        let bin = nest.appendingPathComponent("bin")
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: bin.appendingPathComponent("cedric").path,
                                  withDestinationPath: "../lib/Owlink.app/Contents/Resources/cedric")
        try fm.createSymbolicLink(atPath: base.appendingPathComponent("via").path,
                                  withDestinationPath: "deep/nest/bin")
        // The collapsed logical path. It has to exist, or bash's cd falls
        // through to the physical directory and the fixture would not catch
        // a logical cd.
        let decoy = base.appendingPathComponent("lib/Owlink.app/Contents/Resources")
        try fm.createDirectory(at: decoy, withIntermediateDirectories: true)
        let logical = base.appendingPathComponent("via").path + "/../lib/Owlink.app/Contents/Resources"
        let logicalPwd = try pwdAfterCD("", path: logical)
        try #require(!logicalPwd.contains("/deep/nest/"), "a logical cd reached the real app: \(logicalPwd)")
        let physicalPwd = try pwdAfterCD("-P", path: logical)
        try #require(physicalPwd.contains("/deep/nest/lib/Owlink.app/"), "a physical cd missed the real app: \(physicalPwd)")

        try expectApp(launching: base.appendingPathComponent("via/cedric"), base: base,
                      expected: nest.appendingPathComponent("lib/Owlink.app"))
    }

    /// An absolute symlink already names the script.
    @Test func astra370AbsoluteLinkFindsTheApp_GUARD() throws {
        let base = try makeBase()
        defer { try? fm.removeItem(at: base) }
        let script = try installScript(base.appendingPathComponent("lib/Owlink.app/Contents/Resources"))
        let bin = base.appendingPathComponent("bin")
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: bin.appendingPathComponent("cedric").path,
                                  withDestinationPath: script.path)
        try expectApp(launching: bin.appendingPathComponent("cedric"), base: base,
                      expected: base.appendingPathComponent("lib/Owlink.app"))
    }

    /// The script's own path, not a symlink.
    @Test func astra370DirectPathFindsTheApp_GUARD() throws {
        let base = try makeBase()
        defer { try? fm.removeItem(at: base) }
        let script = try installScript(base.appendingPathComponent("lib/Owlink.app/Contents/Resources"))
        try expectApp(launching: script, base: base,
                      expected: base.appendingPathComponent("lib/Owlink.app"))
    }

    /// `$0` is the relative string `bin/cedric`, and CDPATH names a decoy tree.
    /// Bash searches CDPATH for `bin/../lib/...` before the working directory,
    /// so that decoy app wins unless the script unsets CDPATH.
    @Test func astra370RelativeInvocationWithCDPATH_FIX() throws {
        let base = try makeBase()
        defer { try? fm.removeItem(at: base) }
        _ = try installScript(base.appendingPathComponent("lib/Owlink.app/Contents/Resources"))
        let bin = base.appendingPathComponent("bin")
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: bin.appendingPathComponent("cedric").path,
                                  withDestinationPath: "../lib/Owlink.app/Contents/Resources/cedric")
        let decoy = base.appendingPathComponent("decoy")
        try fm.createDirectory(at: decoy.appendingPathComponent("bin"), withIntermediateDirectories: true)
        try fm.createDirectory(at: decoy.appendingPathComponent("lib/Owlink.app/Contents/Resources"), withIntermediateDirectories: true)
        try expectApp(launching: bin.appendingPathComponent("cedric"), base: base,
                      expected: base.appendingPathComponent("lib/Owlink.app"),
                      cwd: base, argument: "bin/cedric", cdpath: decoy.path)
    }

    /// Dev.app/Contents/Resources is a directory symlink to the folder that
    /// holds the script. An absolute link points at that script. The unresolved
    /// app path must end in "/Dev.app" (resolving symlinks would not change
    /// Dev.app itself).
    @Test func astra370SymlinkedResourcesKeepsTheBundle_GUARD() throws {
        let base = try makeBase()
        defer { try? fm.removeItem(at: base) }
        let payload = base.appendingPathComponent("payload")
        _ = try installScript(payload)
        let contents = base.appendingPathComponent("Dev.app/Contents")
        try fm.createDirectory(at: contents, withIntermediateDirectories: true)
        let resources = contents.appendingPathComponent("Resources")
        try fm.createSymbolicLink(atPath: resources.path, withDestinationPath: payload.path)
        let bin = base.appendingPathComponent("bin")
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: bin.appendingPathComponent("cedric").path,
                                  withDestinationPath: resources.appendingPathComponent("cedric").path)
        let lines = try expectApp(launching: bin.appendingPathComponent("cedric"), base: base,
                                  expected: base.appendingPathComponent("Dev.app"))
        #expect(lines.dropFirst().first?.hasSuffix("/Dev.app") == true,
                "unresolved app path lost Dev.app: \(lines)")
    }

    func makeBase() throws -> URL {
        let base = fm.temporaryDirectory.appendingPathComponent("cedric-astra370-\(UUID().uuidString)")
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        try fm.createDirectory(at: base.appendingPathComponent("home/Library/Application Support"), withIntermediateDirectories: true)
        return base
    }

    func installScript(_ resources: URL) throws -> URL {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        try fm.createDirectory(at: resources, withIntermediateDirectories: true)
        let dest = resources.appendingPathComponent("cedric")
        try fm.copyItem(at: root.appendingPathComponent("Scripts/cedric"), to: dest)
        return dest
    }

    /// Where `cd` of `path` lands. `flags` is "" or "-P".
    func pwdAfterCD(_ flags: String, path: String) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = ["-c", "cd \(flags) -- \"$1\" && pwd -P", "_", path]
        p.currentDirectoryURL = URL(fileURLWithPath: "/")
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        _ = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        try #require(p.terminationStatus == 0, "cd \(flags) \(path) exited \(p.terminationStatus)")
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Runs the copied launcher with no arguments. PATH is only the fake bin
    /// (`open`, plus `dirname` and `readlink` linked at the system tools), so a
    /// broken `open` cannot fall through to `/usr/bin/open`. The second output
    /// line, resolved, must be `expected` resolved the same way. `argument`,
    /// when set, is the relative `$0`; otherwise `$0` is `launching`'s path.
    @discardableResult
    func expectApp(launching launcher: URL, base: URL, expected: URL,
                   cwd: URL? = nil, argument: String? = nil, cdpath: String? = nil) throws -> [String] {
        let fakeBin = base.appendingPathComponent("fake-open")
        let fakeOpen = fakeBin.appendingPathComponent("open")
        try fm.createDirectory(at: fakeBin, withIntermediateDirectories: true)
        try "#!/bin/sh\nfor a in \"$@\"; do printf '%s\\n' \"$a\"; done\n"
            .write(to: fakeOpen, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: fakeOpen.path)
        try fm.createSymbolicLink(atPath: fakeBin.appendingPathComponent("dirname").path,
                                  withDestinationPath: "/usr/bin/dirname")
        try fm.createSymbolicLink(atPath: fakeBin.appendingPathComponent("readlink").path,
                                  withDestinationPath: "/usr/bin/readlink")

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [argument ?? launcher.path]
        p.currentDirectoryURL = cwd ?? URL(fileURLWithPath: "/")
        p.environment = [
            "HOME": base.appendingPathComponent("home").path,
            "PATH": fakeBin.path,
            "CDPATH": cdpath ?? base.path,
        ]
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        _ = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self)
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        #expect(p.terminationStatus == 0, "the launcher exited \(p.terminationStatus), stdout: \(text)")
        #expect(lines.count == 2, "stdout: \(text)")
        #expect(lines.first == "-a", "stdout: \(text)")
        let appLine = try #require(lines.dropFirst().first, "stdout: \(text)")
        let reported = URL(fileURLWithPath: appLine).resolvingSymlinksInPath()
        let wanted = expected.resolvingSymlinksInPath()
        #expect(reported == wanted, "app \(reported.path) != \(wanted.path); stdout: \(text)")
        return lines
    }
}
