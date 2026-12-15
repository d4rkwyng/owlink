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
                                  expected: base.appendingPathComponent("Dev.app")).lines
        #expect(lines.dropFirst().first?.hasSuffix("/Dev.app") == true,
                "unresolved app path lost Dev.app: \(lines)")
    }

    /// A logical Resources decoy whose cedric links at the real script must not win.
    @Test func astra370LogicalDirDecoyWithCedricLinkFindsTheRealApp_FIX() throws {
        let base = try makeBase()
        defer { try? fm.removeItem(at: base) }
        let nest = base.appendingPathComponent("deep/nest")
        let script = try installScript(nest.appendingPathComponent("lib/Owlink.app/Contents/Resources"))
        let bin = nest.appendingPathComponent("bin")
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: bin.appendingPathComponent("cedric").path,
                                  withDestinationPath: "../lib/Owlink.app/Contents/Resources/cedric")
        try fm.createSymbolicLink(atPath: base.appendingPathComponent("via").path,
                                  withDestinationPath: "deep/nest/bin")
        let decoy = base.appendingPathComponent("lib/Owlink.app/Contents/Resources")
        try fm.createDirectory(at: decoy, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: decoy.appendingPathComponent("cedric").path,
                                  withDestinationPath: script.path)
        let logical = base.appendingPathComponent("via").path + "/../lib/Owlink.app/Contents/Resources"
        let logicalPwd = try pwdAfterCD("", path: logical)
        try #require(!logicalPwd.contains("/deep/nest/"), "a logical cd reached the real app: \(logicalPwd)")
        let physicalPwd = try pwdAfterCD("-P", path: logical)
        try #require(physicalPwd.contains("/deep/nest/lib/Owlink.app/"), "a physical cd missed the real app: \(physicalPwd)")
        try #require(try sameFile(decoy.appendingPathComponent("cedric").path, logical + "/cedric"),
                     "the decoy cedric is not the real script, so a file check would not pass")
        try #require(try sameFile(decoy.path, logical) == false,
                     "the logical directory is the real one, so this does not catch a directory check")
        try expectApp(launching: base.appendingPathComponent("via/cedric"), base: base,
                      expected: nest.appendingPathComponent("lib/Owlink.app"))
    }

    /// A directory symlink's logical path is not a bundle; the physical Resources beats CEDRIC_APP.
    @Test func astra370LogicalDirNotABundleUsesPhysicalBeforeCedricApp_FIX() throws {
        let base = try makeBase()
        defer { try? fm.removeItem(at: base) }
        let script = try installScript(base.appendingPathComponent("Real.app/Contents/Resources"))
        try fm.createSymbolicLink(atPath: base.appendingPathComponent("link").path,
                                  withDestinationPath: script.deletingLastPathComponent().path)
        let fallback = base.appendingPathComponent("Fallback.app")
        try fm.createDirectory(at: fallback, withIntermediateDirectories: true)
        let logical = try pwdAfterCD("", path: base.appendingPathComponent("link").path, pwd: "-L")
        try #require(!logical.hasSuffix(".app/Contents/Resources"), "logical dir was a bundle path: \(logical)")
        let physical = try pwdAfterCD("-P", path: base.appendingPathComponent("link").path)
        try #require(physical.hasSuffix("Real.app/Contents/Resources"), "physical dir missed Real.app: \(physical)")
        try expectApp(launching: base.appendingPathComponent("link/cedric"), base: base,
                      expected: base.appendingPathComponent("Real.app"),
                      env: ["CEDRIC_APP": fallback.path])
    }

    /// bin/cedric points at Dev.app's launcher, which points outside the bundle; remember Dev.app.
    @Test func astra370LauncherSymlinkedOutOfItsBundleRemembersTheApp_FIX() throws {
        let base = try makeBase()
        defer { try? fm.removeItem(at: base) }
        let script = try installScript(base.appendingPathComponent("shared"))
        let resources = base.appendingPathComponent("Dev.app/Contents/Resources")
        try fm.createDirectory(at: resources, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: resources.appendingPathComponent("cedric").path,
                                  withDestinationPath: script.path)
        let bin = base.appendingPathComponent("bin")
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: bin.appendingPathComponent("cedric").path,
                                  withDestinationPath: resources.appendingPathComponent("cedric").path)
        try expectApp(launching: bin.appendingPathComponent("cedric"), base: base,
                      expected: base.appendingPathComponent("Dev.app"))
    }

    /// A decoy bundle whose script links into the real bundle still opens the real app.
    @Test func astra370DecoyBundleLinkingTheRealScriptKeepsTheRealApp_GUARD() throws {
        let base = try makeBase()
        defer { try? fm.removeItem(at: base) }
        let script = try installScript(base.appendingPathComponent("Real.app/Contents/Resources"))
        let decoy = base.appendingPathComponent("Decoy.app/Contents/Resources")
        try fm.createDirectory(at: decoy, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: decoy.appendingPathComponent("cedric").path,
                                  withDestinationPath: script.path)
        try expectApp(launching: decoy.appendingPathComponent("cedric"), base: base,
                      expected: base.appendingPathComponent("Real.app"))
    }

    /// A link target whose name ends in a newline must exit and still select its app.
    @Test func astra370LinkTargetEndingInANewlineFindsTheApp_FIX() throws {
        let base = try makeBase()
        defer { try? fm.removeItem(at: base) }
        let resources = base.appendingPathComponent("Dev.app/Contents/Resources")
        let installed = try installScript(resources)
        let weird = resources.path + "/cedric\n"
        try fm.moveItem(atPath: installed.path, toPath: weird)
        try fm.createSymbolicLink(atPath: installed.path, withDestinationPath: "cedric\n")
        let target = try fm.destinationOfSymbolicLink(atPath: installed.path)
        try #require(target == "cedric\n", "symlink target lost its trailing newline: \(target.debugDescription)")
        try expectApp(launching: resources.appendingPathComponent("cedric"), base: base,
                      expected: base.appendingPathComponent("Dev.app"))
    }

    /// With readlink missing, an absolute link falls through and open gets CEDRIC_APP.
    /// The missing command must not be named on stderr; main suppressed that.
    @Test func astra370MissingReadlinkFallsBackToCedricApp_FIX() throws {
        let base = try makeBase()
        defer { try? fm.removeItem(at: base) }
        let script = try installScript(base.appendingPathComponent("lib/Owlink.app/Contents/Resources"))
        let bin = base.appendingPathComponent("bin")
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: bin.appendingPathComponent("cedric").path,
                                  withDestinationPath: script.path)
        let fallback = base.appendingPathComponent("Fallback.app")
        try fm.createDirectory(at: fallback, withIntermediateDirectories: true)
        let launch = try expectApp(launching: bin.appendingPathComponent("cedric"), base: base,
                                   expected: fallback, env: ["CEDRIC_APP": fallback.path], omitReadlink: true)
        #expect(!launch.stderr.contains("readlink"),
                "stderr mentioned readlink: \(launch.stderr)")
    }

    /// The logical directory of via/../Real.app is a decoy and -ef rejects it.
    /// It must not be selected when the physical directory is the payload, not a
    /// bundle. cwd and PWD are deep/bin. The app is deep/Real.app.
    @Test func astra370RejectedLogicalDirIsNeverReconsidered_FIX() throws {
        let base = try makeBase()
        defer { try? fm.removeItem(at: base) }
        let payload = base.appendingPathComponent("payload")
        _ = try installScript(payload)
        let contents = base.appendingPathComponent("deep/Real.app/Contents")
        try fm.createDirectory(at: contents, withIntermediateDirectories: true)
        let realResources = contents.appendingPathComponent("Resources")
        try fm.createSymbolicLink(atPath: realResources.path, withDestinationPath: payload.path)
        let deepBin = base.appendingPathComponent("deep/bin")
        try fm.createDirectory(at: deepBin, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: deepBin.appendingPathComponent("cedric").path,
                                  withDestinationPath: "../Real.app/Contents/Resources/cedric")
        try fm.createSymbolicLink(atPath: base.appendingPathComponent("via").path,
                                  withDestinationPath: "deep/bin")
        let decoy = base.appendingPathComponent("Real.app/Contents/Resources")
        try fm.createDirectory(at: decoy, withIntermediateDirectories: true)
        let joined = base.appendingPathComponent("via").path + "/../Real.app/Contents/Resources"
        let logicalPwd = try pwdAfterCD("", path: joined, pwd: "-L")
        try #require(logicalPwd.hasSuffix("/Real.app/Contents/Resources") && !logicalPwd.contains("/deep/"),
                     "logical cd did not land on the decoy: \(logicalPwd)")
        let physicalPwd = try pwdAfterCD("-P", path: joined)
        try #require(physicalPwd.hasSuffix("/payload"),
                     "physical cd did not land on the payload: \(physicalPwd)")
        try #require(try sameFile(logicalPwd, joined) == false,
                     "logical directory was not rejected by -ef")
        try #require(try sameFile(realResources.path, joined),
                     "the kernel path is not deep/Real.app Resources")
        try expectApp(launching: base.appendingPathComponent("via/cedric"), base: base,
                      expected: base.appendingPathComponent("deep/Real.app"),
                      cwd: deepBin)
    }

    /// The link names tool plus a newline, which is the script in Good.app.
    /// tool without the newline is a different file and leads to Bad.app.
    @Test func astra370LinkTargetEndingInANewlineIsNotAnotherFile_FIX() throws {
        let base = try makeBase()
        defer { try? fm.removeItem(at: base) }
        let good = base.appendingPathComponent("Good.app/Contents/Resources")
        let installed = try installScript(good)
        let toolNL = good.path + "/tool\n"
        try fm.moveItem(atPath: installed.path, toPath: toolNL)
        let bad = try installScript(base.appendingPathComponent("Bad.app/Contents/Resources"))
        try fm.createSymbolicLink(atPath: good.path + "/tool", withDestinationPath: bad.path)
        let bin = base.appendingPathComponent("bin")
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: bin.appendingPathComponent("cedric").path,
                                  withDestinationPath: toolNL)
        let target = try fm.destinationOfSymbolicLink(atPath: bin.appendingPathComponent("cedric").path)
        try #require(target.hasSuffix("/tool\n"),
                     "link target lost its trailing newline: \(target.debugDescription)")
        try expectApp(launching: bin.appendingPathComponent("cedric"), base: base,
                      expected: base.appendingPathComponent("Good.app"))
    }

    /// $0 lives in a directory whose name ends in a newline, so the first
    /// directory lookup strips that newline and fails. /T/bin does not exist.
    /// The absolute link is still followed.
    @Test func astra370DirectoryNameEndingInANewlineStillFollows_FIX() throws {
        let base = try makeBase()
        defer { try? fm.removeItem(at: base) }
        let script = try installScript(base.appendingPathComponent("Good.app/Contents/Resources"))
        let plainBin = base.appendingPathComponent("bin").path
        try #require(fm.fileExists(atPath: plainBin) == false)
        let binNL = base.path + "/bin\n"
        try fm.createDirectory(atPath: binNL, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: binNL + "/cedric", withDestinationPath: script.path)
        try #require(fm.fileExists(atPath: plainBin) == false,
                     "plain bin exists, so a stripped directory name would still cd")
        try expectApp(launching: URL(fileURLWithPath: binNL + "/cedric"), base: base,
                      expected: base.appendingPathComponent("Good.app"))
    }

    /// bin -> A.app -> B.app -> C.app -> the script outside any bundle.
    /// The last bundle on that chain is C.app.
    @Test func astra370ChainOfFourLinksRemembersTheLastBundle_GUARD() throws {
        let base = try makeBase()
        defer { try? fm.removeItem(at: base) }
        let shared = try installScript(base.appendingPathComponent("shared"))
        let aRes = base.appendingPathComponent("A.app/Contents/Resources")
        let bRes = base.appendingPathComponent("B.app/Contents/Resources")
        let cRes = base.appendingPathComponent("C.app/Contents/Resources")
        try fm.createDirectory(at: aRes, withIntermediateDirectories: true)
        try fm.createDirectory(at: bRes, withIntermediateDirectories: true)
        try fm.createDirectory(at: cRes, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: cRes.appendingPathComponent("cedric").path,
                                  withDestinationPath: shared.path)
        try fm.createSymbolicLink(atPath: bRes.appendingPathComponent("cedric").path,
                                  withDestinationPath: cRes.appendingPathComponent("cedric").path)
        try fm.createSymbolicLink(atPath: aRes.appendingPathComponent("cedric").path,
                                  withDestinationPath: bRes.appendingPathComponent("cedric").path)
        let bin = base.appendingPathComponent("bin")
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: bin.appendingPathComponent("cedric").path,
                                  withDestinationPath: aRes.appendingPathComponent("cedric").path)
        try expectApp(launching: bin.appendingPathComponent("cedric"), base: base,
                      expected: base.appendingPathComponent("C.app"))
    }

    /// B.app's own launcher points at the script outside the bundle.
    /// Invoking that launcher directly still opens B.app.
    @Test func astra370OutwardLauncherInvokedDirectlyRemembersItsBundle_GUARD() throws {
        let base = try makeBase()
        defer { try? fm.removeItem(at: base) }
        let shared = try installScript(base.appendingPathComponent("shared"))
        let resources = base.appendingPathComponent("B.app/Contents/Resources")
        try fm.createDirectory(at: resources, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: resources.appendingPathComponent("cedric").path,
                                  withDestinationPath: shared.path)
        try expectApp(launching: resources.appendingPathComponent("cedric"), base: base,
                      expected: base.appendingPathComponent("B.app"))
    }

    /// A symlink cycle inside Good.app: x -> y -> x. The walk has to stop at
    /// its hop bound (40 readlink calls) and still report Good.app, the bundle
    /// it saw. readlink is a counting wrapper that fails after 200 calls, so a
    /// walk with no bound ends here instead of looping forever, and the count
    /// shows it.
    @Test func astra370SymlinkCycleStopsAtTheHopBound_GUARD() throws {
        let base = try makeBase()
        defer { try? fm.removeItem(at: base) }
        let resources = base.appendingPathComponent("Good.app/Contents/Resources")
        try fm.createDirectory(at: resources, withIntermediateDirectories: true)
        let x = resources.appendingPathComponent("x").path
        let y = resources.appendingPathComponent("y").path
        try fm.createSymbolicLink(atPath: x, withDestinationPath: y)
        try fm.createSymbolicLink(atPath: y, withDestinationPath: x)
        let bin = base.appendingPathComponent("bin")
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: bin.appendingPathComponent("cedric").path, withDestinationPath: x)
        // The kernel cannot open a cycle, so the script text runs as `bash -c`
        // with the cyclic path as $0.
        let source = try String(contentsOf: installScript(base.appendingPathComponent("src")), encoding: .utf8)
        try expectApp(launching: bin.appendingPathComponent("cedric"), base: base,
                      expected: base.appendingPathComponent("Good.app"), inlineScript: source,
                      readlinkCap: 200)
        let counted = try String(contentsOf: base.appendingPathComponent("readlink.count"), encoding: .utf8)
        #expect(counted.trimmingCharacters(in: .whitespacesAndNewlines) == "40",
                "readlink ran \(counted.debugDescription) times, not 40")
    }

    /// via -> "bin\n" (a real directory whose name ends in a newline). Inside
    /// it, cedric -> tool, and tool is the script. The plain name bin is a
    /// symlink into Bad.app, an unrelated app. The launcher is not in any
    /// bundle, so it must use CEDRIC_APP, not the app that the newline-stripped
    /// name "bin" happens to lead to.
    @Test func astra370NewlineNamedDirBehindASymlinkDoesNotRememberAnotherApp_FIX() throws {
        let base = try makeBase()
        defer { try? fm.removeItem(at: base) }
        let binNL = base.path + "/bin\n"
        try fm.createDirectory(atPath: binNL, withIntermediateDirectories: true)
        let installed = try installScript(URL(fileURLWithPath: binNL))
        try fm.moveItem(atPath: installed.path, toPath: binNL + "/tool")
        try fm.createSymbolicLink(atPath: binNL + "/cedric", withDestinationPath: "tool")
        try fm.createDirectory(at: base.appendingPathComponent("Bad.app/Contents/Resources"),
                               withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: base.appendingPathComponent("bin").path,
                                  withDestinationPath: "Bad.app/Contents/Resources")
        try fm.createSymbolicLink(atPath: base.appendingPathComponent("via").path,
                                  withDestinationPath: "bin\n")
        let via = try fm.destinationOfSymbolicLink(atPath: base.appendingPathComponent("via").path)
        try #require(via == "bin\n", "link target lost its trailing newline: \(via.debugDescription)")
        let fallback = base.appendingPathComponent("Fallback.app")
        try fm.createDirectory(at: fallback, withIntermediateDirectories: true)
        try expectApp(launching: base.appendingPathComponent("via/cedric"), base: base,
                      expected: fallback, env: ["CEDRIC_APP": fallback.path])
    }

    // MARK: astra-893 / 894 / 898 / 901: launcher path handling

    /// astra-893. /T/bin/cedric -> "via/../Real.app/Contents/Resources/cedric".
    /// /T/bin/via is a link to the real directory /T/via, so the kernel joins
    /// that ".." to /T, not /T/bin. A decoy bundle sits at /T/bin/Real.app, which
    /// a logical cd of the joined text reaches. /T/Real.app/Contents/Resources is
    /// a link to /T/payload, which holds the script. The app is /T/Real.app.
    @Test func astra893RelativeTargetThroughADirectoryLinkThenDotDotKeepsTheBundle_FIX() throws {
        let base = try makeBase()
        defer { try? fm.removeItem(at: base) }
        let payload = try installScript(base.appendingPathComponent("payload"))
        let bin = base.appendingPathComponent("bin")
        try fm.createDirectory(at: base.appendingPathComponent("via"), withIntermediateDirectories: true)
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: bin.appendingPathComponent("via").path,
                                  withDestinationPath: base.appendingPathComponent("via").path)
        try fm.createDirectory(at: bin.appendingPathComponent("Real.app/Contents/Resources"),
                               withIntermediateDirectories: true)
        try fm.createDirectory(at: base.appendingPathComponent("Real.app/Contents"),
                               withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: base.appendingPathComponent("Real.app/Contents/Resources").path,
                                  withDestinationPath: base.appendingPathComponent("payload").path)
        try fm.createSymbolicLink(atPath: bin.appendingPathComponent("cedric").path,
                                  withDestinationPath: "via/../Real.app/Contents/Resources/cedric")
        try #require(fm.fileExists(atPath: payload.path))
        try #require(fm.fileExists(atPath: bin.appendingPathComponent("cedric").path),
                     "the link does not reach the script")
        try expectApp(launching: bin.appendingPathComponent("cedric"), base: base,
                      expected: base.appendingPathComponent("Real.app"), cwd: base)
    }

    /// astra-894. $0 is /T/bin<newline>/cedric, a link to the relative
    /// Good.app/Contents/Resources/cedric. Plain /T/bin does not exist.
    @Test func astra894NewlineNamedDirWithRelativeTargetFindsTheApp_FIX() throws {
        let base = try makeBase()
        defer { try? fm.removeItem(at: base) }
        let binNL = base.path + "/bin\n"
        try fm.createDirectory(atPath: binNL, withIntermediateDirectories: true)
        _ = try installScript(URL(fileURLWithPath: binNL + "/Good.app/Contents/Resources"))
        try fm.createSymbolicLink(atPath: binNL + "/cedric",
                                  withDestinationPath: "Good.app/Contents/Resources/cedric")
        try #require(fm.fileExists(atPath: base.path + "/bin") == false)
        try expectApp(launching: URL(fileURLWithPath: binNL + "/cedric"), base: base,
                      expected: URL(fileURLWithPath: binNL + "/Good.app"),
                      cwd: URL(fileURLWithPath: binNL, isDirectory: true))
    }

    /// astra-894 with a decoy: plain /T/bin exists and holds a Good.app of its
    /// own. The launcher must not pick that one.
    @Test func astra894NewlineNamedDirNeverPicksTheStrippedNameDecoy_FIX() throws {
        let base = try makeBase()
        defer { try? fm.removeItem(at: base) }
        let binNL = base.path + "/bin\n"
        try fm.createDirectory(atPath: binNL, withIntermediateDirectories: true)
        _ = try installScript(URL(fileURLWithPath: binNL + "/Good.app/Contents/Resources"))
        try fm.createSymbolicLink(atPath: binNL + "/cedric",
                                  withDestinationPath: "Good.app/Contents/Resources/cedric")
        try fm.createDirectory(at: base.appendingPathComponent("bin/Good.app/Contents/Resources"),
                               withIntermediateDirectories: true)
        try expectApp(launching: URL(fileURLWithPath: binNL + "/cedric"), base: base,
                      expected: URL(fileURLWithPath: binNL + "/Good.app"),
                      cwd: URL(fileURLWithPath: binNL, isDirectory: true))
    }

    /// astra-898. $0 = /base/via/cedric; via -> "deep/bin<newline>". In it,
    /// cedric -> "../Real.app/Contents/Resources/cedric". deep/Real.app/Contents/
    /// Resources is a link to /base/payload, which holds the script. A plain,
    /// empty deep/bin exists. The app is deep/Real.app.
    @Test func astra898NewlineNamedLinkDirWithDotDotTargetFindsTheApp_FIX() throws {
        let base = try makeBase()
        defer { try? fm.removeItem(at: base) }
        _ = try installScript(base.appendingPathComponent("payload"))
        let deep = base.appendingPathComponent("deep")
        try fm.createDirectory(atPath: deep.path + "/bin\n", withIntermediateDirectories: true)
        try fm.createDirectory(atPath: deep.path + "/bin", withIntermediateDirectories: true)
        try fm.createDirectory(at: deep.appendingPathComponent("Real.app/Contents"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: deep.path + "/Real.app/Contents/Resources",
                                  withDestinationPath: base.appendingPathComponent("payload").path)
        try fm.createSymbolicLink(atPath: deep.path + "/bin\n/cedric",
                                  withDestinationPath: "../Real.app/Contents/Resources/cedric")
        try fm.createSymbolicLink(atPath: base.appendingPathComponent("via").path,
                                  withDestinationPath: "deep/bin\n")
        let via = try fm.destinationOfSymbolicLink(atPath: base.appendingPathComponent("via").path)
        try #require(via == "deep/bin\n", "link target lost its trailing newline: \(via.debugDescription)")
        try expectApp(launching: base.appendingPathComponent("via/cedric"), base: base,
                      expected: deep.appendingPathComponent("Real.app"))
    }

    /// astra-901. $0 = /T/bin<newline>/cedric -> "tool", a standalone script
    /// outside any bundle. Plain /T/bin is a link to Bad.app/Contents/Resources.
    /// A stripped directory name would open Bad.app; CEDRIC_APP is right.
    @Test func astra901NewlineNamedDirOfDollarZeroNeverOpensTheStrippedNameApp_FIX() throws {
        let base = try makeBase()
        defer { try? fm.removeItem(at: base) }
        let binNL = base.path + "/bin\n"
        try fm.createDirectory(atPath: binNL, withIntermediateDirectories: true)
        let installed = try installScript(URL(fileURLWithPath: binNL))
        try fm.moveItem(atPath: installed.path, toPath: binNL + "/tool")
        try fm.createSymbolicLink(atPath: binNL + "/cedric", withDestinationPath: "tool")
        try fm.createDirectory(at: base.appendingPathComponent("Bad.app/Contents/Resources"),
                               withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: base.appendingPathComponent("bin").path,
                                  withDestinationPath: "Bad.app/Contents/Resources")
        let fallback = base.appendingPathComponent("Fallback.app")
        try fm.createDirectory(at: fallback, withIntermediateDirectories: true)
        try expectApp(launching: URL(fileURLWithPath: binNL + "/cedric"), base: base,
                      expected: fallback, env: ["CEDRIC_APP": fallback.path])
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

    /// Where `cd` of `path` lands. `flags` is "" or "-P". `pwd` is "-P" (physical)
    /// or "-L" (the path cd kept, including a final directory symlink).
    func pwdAfterCD(_ flags: String, path: String, pwd: String = "-P") throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = ["-c", "cd \(flags) -- \"$1\" && pwd \(pwd)", "_", path]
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

    /// Whether bash `[ -ef ]` says the two paths are the same file.
    func sameFile(_ a: String, _ b: String) throws -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = ["-c", "if [ \"$1\" -ef \"$2\" ]; then printf yes; else printf no; fi", "_", a, b]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        try #require(p.terminationStatus == 0, "same-file check exited \(p.terminationStatus)")
        return String(decoding: data, as: UTF8.self) == "yes"
    }

    /// Runs the copied launcher with no arguments. PATH is only the fake bin
    /// (`open`, plus `dirname` and `readlink` linked at the system tools), so a
    /// broken `open` cannot fall through to `/usr/bin/open`. The second output
    /// line, resolved, must be `expected` resolved the same way. `argument`,
    /// when set, is the relative `$0`; otherwise `$0` is `launching`'s path.
    /// `env` is merged on top (CEDRIC_APP). `omitReadlink` leaves `readlink`
    /// off PATH. `inlineScript` runs that text with `bash -c`, so `$0` can be a
    /// path the kernel could not open. `readlinkCap` swaps readlink for a
    /// counter (base/readlink.count) that fails after that many calls. The environment is built here, so PWD is set to the working
    /// directory. Returns stdout lines and stderr. A dispatch timer terminates
    /// the process after 20 seconds so a symlink loop fails this test instead
    /// of hanging the suite.
    @discardableResult
    func expectApp(launching launcher: URL, base: URL, expected: URL,
                   cwd: URL? = nil, argument: String? = nil, cdpath: String? = nil,
                   env: [String: String] = [:], omitReadlink: Bool = false,
                   inlineScript: String? = nil, readlinkCap: Int? = nil) throws -> (lines: [String], stderr: String) {
        let fakeBin = base.appendingPathComponent("fake-open")
        let fakeOpen = fakeBin.appendingPathComponent("open")
        try fm.createDirectory(at: fakeBin, withIntermediateDirectories: true)
        try "#!/bin/sh\nfor a in \"$@\"; do printf '%s\\n' \"$a\"; done\n"
            .write(to: fakeOpen, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: fakeOpen.path)
        try fm.createSymbolicLink(atPath: fakeBin.appendingPathComponent("dirname").path,
                                  withDestinationPath: "/usr/bin/dirname")
        if let cap = readlinkCap {
            let wrapper = fakeBin.appendingPathComponent("readlink")
            try """
                #!/bin/sh
                n=0; [ -f "$CEDRIC_TEST_COUNT" ] && read n < "$CEDRIC_TEST_COUNT"
                n=$((n + 1)); echo "$n" > "$CEDRIC_TEST_COUNT"
                [ "$n" -le \(cap) ] || exit 1
                exec /usr/bin/readlink "$@"

                """.write(to: wrapper, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: wrapper.path)
        } else if !omitReadlink {
            try fm.createSymbolicLink(atPath: fakeBin.appendingPathComponent("readlink").path,
                                      withDestinationPath: "/usr/bin/readlink")
        }

        let directory = cwd ?? URL(fileURLWithPath: "/")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = inlineScript.map { ["-c", $0, argument ?? launcher.path] } ?? [argument ?? launcher.path]
        p.currentDirectoryURL = directory
        var environment = [
            "HOME": base.appendingPathComponent("home").path,
            "PATH": fakeBin.path,
            "PWD": directory.path,
            "CDPATH": cdpath ?? base.path,
        ]
        if readlinkCap != nil { environment["CEDRIC_TEST_COUNT"] = base.appendingPathComponent("readlink.count").path }
        for (key, value) in env {
            environment[key] = value
        }
        p.environment = environment
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        let deadline = LauncherDeadline(p)
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "astra370.launcher.deadline"))
        timer.schedule(deadline: .now() + 20)
        timer.setEventHandler { deadline.fire() }
        timer.resume()
        defer { timer.cancel() }
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self)
        let stderrText = String(decoding: errData, as: UTF8.self)
        try #require(!deadline.didFire,
                     "the launcher was still running after 20 seconds; it was terminated so the suite would not hang")
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        #expect(p.terminationStatus == 0, "the launcher exited \(p.terminationStatus), stdout: \(text)")
        // The app path may itself hold newlines (a directory named "bin\n"):
        // everything after the "-a" line is that one path.
        let expectedLines = 1 + expected.path.filter { $0 == "\n" }.count + 1
        #expect(lines.count == expectedLines, "stdout: \(text)")
        #expect(lines.first == "-a", "stdout: \(text)")
        let appLine = lines.dropFirst().joined(separator: "\n")
        try #require(!appLine.isEmpty, "stdout: \(text)")
        let reported = URL(fileURLWithPath: appLine).resolvingSymlinksInPath()
        let wanted = expected.resolvingSymlinksInPath()
        #expect(reported == wanted, "app \(reported.path) != \(wanted.path); stdout: \(text)")
        return (lines, stderrText)
    }
}

/// Stops a launcher that is still running when the test's deadline fires.
private final class LauncherDeadline: @unchecked Sendable {
    private let process: Process
    private let lock = NSLock()
    private var fired = false

    init(_ process: Process) { self.process = process }

    func fire() {
        guard process.isRunning else { return }
        lock.lock()
        fired = true
        lock.unlock()
        process.terminate()
    }

    var didFire: Bool {
        lock.lock()
        defer { lock.unlock() }
        return fired
    }
}
