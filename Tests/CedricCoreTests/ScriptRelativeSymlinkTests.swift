import Foundation
import Testing
@testable import CedricCore

/// astra-370 (BJ-07): `cedric` finds its app with
/// `dirname "$(readlink "$0")"`. A relative symlink target is relative to
/// the link's folder, but readlink prints it as written and the script
/// resolves it against the current directory, so the launcher fails when
/// invoked through a relative symlink from another working directory.
@Suite(.offPool) struct ScriptRelativeSymlinkTests {
    let fm = FileManager.default

    @Test func guardTheLauncherWorksWhenCalledByItsRealPath() throws { try launch(viaSymlink: false) }

    @Test func theLauncherWorksThroughARelativeSymlinkFromAnotherDirectory() throws { try launch(viaSymlink: true) }

    func launch(viaSymlink: Bool) throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let base = fm.temporaryDirectory.appendingPathComponent("cedric-relink-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: base) }
        let resources = base.appendingPathComponent("lib/Owlink.app/Contents/Resources")
        let bin = base.appendingPathComponent("bin")
        let home = base.appendingPathComponent("home")
        try fm.createDirectory(at: resources, withIntermediateDirectories: true)
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        try fm.createDirectory(at: home.appendingPathComponent("Library/Application Support"), withIntermediateDirectories: true)
        try fm.copyItem(at: root.appendingPathComponent("Scripts/cedric"), to: resources.appendingPathComponent("cedric"))
        // bin/cedric -> ../lib/Owlink.app/Contents/Resources/cedric (a relative target, as `ln -s` writes it)
        try fm.createSymbolicLink(atPath: bin.appendingPathComponent("cedric").path,
                                  withDestinationPath: "../lib/Owlink.app/Contents/Resources/cedric")

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [viaSymlink ? bin.appendingPathComponent("cedric").path : resources.appendingPathComponent("cedric").path, "notes.txt"]
        p.currentDirectoryURL = URL(fileURLWithPath: "/")   // not the link's folder
        p.environment = ["HOME": home.path, "CEDRIC_DRY_RUN": "1", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        _ = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self)
        #expect(p.terminationStatus == 0, "the launcher exited \(p.terminationStatus) (viaSymlink: \(viaSymlink))")
        #expect(text.contains("cedric://"), "stdout: \(text)")
    }
}
