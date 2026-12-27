import Foundation
import Testing
@testable import CedricCore

/// The `.obsidian` walk-up never makes the vault the home folder, a folder
/// above it, `/`, a top-level folder or a volume root (0.5.2, S2).
@Suite(.offPool) struct WikiVaultBoundsTests {
    @Test func aStrayObsidianInHomeIsNotAVault() throws {
        let t = try makeTree(["home/.obsidian/app.json", "home/Secrets/key.md", "home/Notes/sub/doc.md"])
        defer { try? FileManager.default.removeItem(at: t) }
        let home = t.appendingPathComponent("home")
        let doc = t.appendingPathComponent("home/Notes/sub")
        #expect(WikiVault.obsidianRoot(above: doc, home: home) == nil)
        let vault = WikiVault(documentFolder: doc, home: home)
        #expect(vault.root.path == doc.standardizedFileURL.path, "falls back to the document's own folder")
        #expect(vault.resolve("key") == nil, "a note elsewhere in home is out of reach")
        #expect(vault.resolve("/Secrets/key") == nil)
    }

    @Test func aNoteSavedStraightInHomeDoesNotIndexAllOfHome() throws {
        let t = try makeTree(["home/note.md", "home/Beside.md", "home/Documents/Private/secret.md"])
        defer { try? FileManager.default.removeItem(at: t) }
        let home = t.appendingPathComponent("home")
        let vault = WikiVault(documentFolder: home, home: home)
        #expect(vault.indexDepth == 1)
        #expect(vault.resolve("Beside")?.lastPathComponent == "Beside.md", "the folder's own notes still resolve")
        #expect(vault.resolve("secret") == nil, "a bare name doesn't search the rest of home")
        // An ordinary folder keeps the full depth.
        #expect(WikiVault(documentFolder: t.appendingPathComponent("home/Documents"), home: home).indexDepth == WikiVault.maxDepth)
        // Opening the home folder on purpose keeps the full index.
        #expect(WikiVault(documentFolder: home, openedRoot: home, home: home).indexDepth == WikiVault.maxDepth)
    }

    @Test func anObsidianAboveHomeIsNotAVault() throws {
        let t = try makeTree(["users/.obsidian/x", "users/me/Notes/doc.md"])
        defer { try? FileManager.default.removeItem(at: t) }
        let home = t.appendingPathComponent("users/me")
        #expect(WikiVault.obsidianRoot(above: t.appendingPathComponent("users/me/Notes"), home: home) == nil)
    }

    @Test func aRealVaultInsideHomeIsStillFound() throws {
        let t = try makeTree(["home/.obsidian/x", "home/Vault/.obsidian/app.json", "home/Vault/a/b/doc.md", "home/Vault/Other.md"])
        defer { try? FileManager.default.removeItem(at: t) }
        let home = t.appendingPathComponent("home")
        let vault = WikiVault(documentFolder: t.appendingPathComponent("home/Vault/a/b"), home: home)
        #expect(vault.root.path == t.appendingPathComponent("home/Vault").standardizedFileURL.path)
        #expect(vault.resolve("Other")?.lastPathComponent == "Other.md")
    }

    /// Foundation refuses to list a URL that is itself a link: no note in such a vault was found.
    @Test func aVaultThatIsALinkFindsItsNotes() throws {
        let t = try makeTree(["home/x", "disk/Vault/.obsidian/app.json", "disk/Vault/a/doc.md", "disk/Vault/b/Other.md", "home/Secret.md"])
        defer { try? FileManager.default.removeItem(at: t) }
        let home = t.appendingPathComponent("home")
        let link = home.appendingPathComponent("Vault")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: t.appendingPathComponent("disk/Vault"))
        for vault in [WikiVault(documentFolder: link.appendingPathComponent("a"), home: home), WikiVault(documentFolder: link, openedRoot: link, home: home)] {
            #expect(vault.root.path == link.standardizedFileURL.path)
            #expect(vault.resolve("Other")?.path == link.standardizedFileURL.path + "/b/Other.md", "named as the vault was opened")
        }
        // A link to the home folder stays as bounded as the home folder.
        let toHome = t.appendingPathComponent("disk/mine")
        try FileManager.default.createSymbolicLink(at: toHome, withDestinationURL: home)
        try FileManager.default.createDirectory(at: home.appendingPathComponent("Private"), withIntermediateDirectories: true)
        try Data().write(to: home.appendingPathComponent("Private/key.md"))
        let bounded = WikiVault(documentFolder: toHome, home: home)
        #expect(bounded.indexDepth == 1 && bounded.resolve("key") == nil)
    }

    @Test func anOpenedFolderStillWins() throws {
        let t = try makeTree(["home/.obsidian/x", "home/Notes/doc.md"])
        defer { try? FileManager.default.removeItem(at: t) }
        let home = t.appendingPathComponent("home")
        let vault = WikiVault(documentFolder: t.appendingPathComponent("home/Notes"), openedRoot: home, home: home)
        #expect(vault.root.path == home.standardizedFileURL.path, "the user chose to open the home folder")
    }

    /// iOS passes `vaultRoot(for:granted:)` as the opened root: the vault
    /// it finds inside a granted folder obeys the same walk bounds, so a
    /// stray `.obsidian` in the home folder (on iOS the app's container)
    /// isn't picked over the grant; a real vault inside it still is; and a
    /// grant with no vault in it is the root, as an opened folder is.
    @Test func aGrantsVaultFollowsTheSameBounds() throws {
        let t = try makeTree(["grant/home/.obsidian/x", "grant/home/Notes/doc.md",
                              "grant/home/Vault/.obsidian/app.json", "grant/home/Vault/a/doc.md"])
        defer { try? FileManager.default.removeItem(at: t) }
        let grant = t.appendingPathComponent("grant"), home = t.appendingPathComponent("grant/home")
        let notes = t.appendingPathComponent("grant/home/Notes"), inVault = t.appendingPathComponent("grant/home/Vault/a")
        #expect(WikiVault.vaultRoot(for: notes, granted: grant, home: home)?.path == grant.path, "not the stray home vault: the grant")
        #expect(WikiVault.vaultRoot(for: inVault, granted: grant, home: home)?.standardizedFileURL.path
                == t.appendingPathComponent("grant/home/Vault").standardizedFileURL.path, "a real vault inside")
        #expect(WikiVault.vaultRoot(for: notes, granted: home, home: home)?.path == home.path, "a grant of home itself is still the root")
        #expect(WikiVault.vaultRoot(for: notes, granted: nil, home: home) == nil)
    }

    @Test func boundaryFolders() {
        let home = URL(fileURLWithPath: "/Users/someone")
        let no = ["/", "/Users", "/Users/someone", "/Volumes", "/Volumes/Backup", "/tmp"]
        for p in no { #expect(!WikiVault.mayBeVaultRoot(URL(fileURLWithPath: p), home: home), "\(p)") }
        let yes = ["/Users/someone/Notes", "/Volumes/Backup/Vault", "/Users/other/Vault"]
        for p in yes { #expect(WikiVault.mayBeVaultRoot(URL(fileURLWithPath: p), home: home), "\(p)") }
    }

    /// A symbolic link to a volume (the data volume, an external disk, any
    /// mount point) is held to the same bounds as the volume itself:
    /// `isVolume` and the path rules apply to the resolved path too. Only
    /// targets present on every macOS host are used here ("/" and the data
    /// volume): what else happens to be mounted (a Time Machine or network
    /// mount comes and goes) must not decide the result. A mount made by the
    /// test itself is `aSymlinkToAMountedDiskImageIsNotAVault`; a mount that
    /// refuses to be read is `aSymlinkToAnUnreadableMountGetsItsAnswer`.
    @Test func aSymlinkToAVolumeIsNotAVault() throws {
        let t = try makeTree([])
        defer { try? FileManager.default.removeItem(at: t) }
        let fm = FileManager.default
        let home = URL(fileURLWithPath: NSHomeDirectory())
        let targets = ["/", "/System/Volumes/Data"].filter { fm.fileExists(atPath: $0) }
        #expect(!targets.isEmpty)
        for (n, target) in targets.enumerated() {
            let link = t.appendingPathComponent("link\(n)")
            try fm.createSymbolicLink(atPath: link.path, withDestinationPath: target)
            #expect(!WikiVault.mayBeVaultRoot(URL(fileURLWithPath: target), home: home), "target \(target)")
            #expect(!WikiVault.mayBeVaultRoot(link, home: home), "link to \(target)")
            #expect(WikiVault(documentFolder: link, home: home).indexDepth == 1, "link to \(target): a note there doesn't index the volume")
        }
    }

    /// A link to a real mount point (a disk image attached by the test,
    /// nobrowse, detached on exit) is refused like the mount itself. If the
    /// image can't be attached here (no `hdiutil`, a locked-down runner) the
    /// same answers are checked with the injected volume read instead, so the
    /// test never passes by doing nothing.
    @Test func aSymlinkToAMountedDiskImageIsNotAVault() throws {
        let t = try makeTree([])
        let mount = t.appendingPathComponent("mnt")
        var attached = false
        defer {
            if attached { _ = Self.hdiutil(["detach", "-force", mount.path]) }
            try? FileManager.default.removeItem(at: t)
        }
        let fm = FileManager.default
        try fm.createDirectory(at: mount, withIntermediateDirectories: true)
        let image = t.appendingPathComponent("v.dmg").path
        attached = Self.hdiutil(["create", "-quiet", "-size", "20m", "-fs", "APFS", "-volname", "OwlTestVol", image])
            && Self.hdiutil(["attach", "-quiet", "-nobrowse", "-mountpoint", mount.path, image])
        let link = t.appendingPathComponent("link")
        try fm.createSymbolicLink(atPath: link.path, withDestinationPath: mount.path)
        let home = URL(fileURLWithPath: NSHomeDirectory())
        if attached {
            #expect(WikiVault.readIsVolume(mount) == .volume, "the fixture is a mount point")
            #expect(!WikiVault.mayBeVaultRoot(mount, home: home), "the mount")
            #expect(!WikiVault.mayBeVaultRoot(link, home: home), "a link to the mount")
            #expect(WikiVault(documentFolder: link, home: home).indexDepth == 1)
        } else {
            // Fallback: the same two folders, the mount read as a volume.
            let asVolume: (URL) -> WikiVault.VolumeRead = { $0.resolvingSymlinksInPath().path == mount.resolvingSymlinksInPath().path ? .volume : .notVolume }
            #expect(!WikiVault.mayBeVaultRoot(mount, home: home, volume: asVolume), "the mount (injected)")
            #expect(!WikiVault.mayBeVaultRoot(link, home: home, volume: asVolume), "a link to the mount (injected)")
        }
    }

    /// An SMB or Time Machine mount can refuse every read (permission
    /// denied), and then `resolvingSymlinksInPath` leaves a link as it is
    /// while `isVolume` of a link describes the link: the link looked like an
    /// ordinary folder although its target was refused. Injected, as a real
    /// smbfs mount can't be made here: following the link fails (EACCES) and
    /// the target's `isVolume` is unreadable; link and target both refuse.
    @Test func aSymlinkToAnUnreadableMountGetsItsAnswer() throws {
        let t = try makeTree(["share/doc.md"])
        defer { try? FileManager.default.removeItem(at: t) }
        let home = t.appendingPathComponent("home")
        let share = t.appendingPathComponent("share")
        let link = t.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: share.path)
        let sharePath = share.standardizedFileURL.path
        // The link itself reads as a plain folder (it is not the mount); the
        // share's reads are refused, and so is following the link to it.
        let volume: (URL) -> WikiVault.VolumeRead = { $0.standardizedFileURL.path == sharePath ? .unreadable : .notVolume }
        let resolution: (URL) -> WikiVault.Resolution = { $0.standardizedFileURL.path == link.standardizedFileURL.path ? .unreadable : .resolved }
        #expect(!WikiVault.mayBeVaultRoot(share, home: home, volume: volume, resolution: resolution), "the share")
        #expect(!WikiVault.mayBeVaultRoot(link, home: home, volume: volume, resolution: resolution), "a link to the share")
        // The readable case (a link to an ordinary folder) is unchanged.
        let plain: (URL) -> WikiVault.VolumeRead = { _ in .notVolume }
        #expect(WikiVault.mayBeVaultRoot(link, home: home, volume: plain, resolution: { _ in .resolved }))
        // A link to nothing is not an unreadable mount.
        #expect(WikiVault.mayBeVaultRoot(link, home: home, volume: plain, resolution: { _ in .missing }))
    }

    /// Runs `hdiutil`, true when it exits 0; false when it is missing or fails
    /// (always false on iOS, which has no Process: the test then uses the
    /// injected volume reads).
    static func hdiutil(_ args: [String]) -> Bool {
        #if os(macOS)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
        #else
        return false
        #endif
    }

    // MARK: A failed metadata read (0.6.1: Sol's nit on f550641)

    /// How `isVolume` reads are classified, on real folders made here:
    /// an ordinary folder, the root volume, a missing path, and a folder
    /// whose parent can't be searched (EACCES, as an unreadable mount
    /// answers). No mounted volume other than `/` is touched.
    @Test func volumeReadsAreClassified() throws {
        let t = try makeTree(["locked/inside/.obsidian/app.json", "locked/inside/doc.md"])
        let locked = t.appendingPathComponent("locked")
        defer {
            chmod(locked.path, 0o755)
            try? FileManager.default.removeItem(at: t)
        }
        #expect(WikiVault.readIsVolume(t) == .notVolume)
        #expect(WikiVault.readIsVolume(URL(fileURLWithPath: "/")) == .volume)
        #expect(WikiVault.readIsVolume(t.appendingPathComponent("no/such/folder")) == .missing)
        #expect(WikiVault.readIsVolume(t.appendingPathComponent("locked/inside/doc.md/below")) == .missing, "ENOTDIR")
        let inside = t.appendingPathComponent("locked/inside")
        #expect(WikiVault.mayBeVaultRoot(inside, home: t.appendingPathComponent("home")), "readable: an ordinary folder")
        try #require(chmod(locked.path, 0o000) == 0)
        // Root can search any folder: nothing to check then.
        guard geteuid() != 0 else { return }
        #expect(WikiVault.readIsVolume(inside) == .unreadable, "permission denied")
        #expect(!WikiVault.mayBeVaultRoot(inside, home: t.appendingPathComponent("home")),
                "a folder whose isVolume can't be read is refused (0.6.0: allowed)")
    }

    /// Sol's gap: a mount that can be read, so the walk finds its
    /// `.obsidian`, but whose `isVolume` read fails, and whose path passes
    /// the path rules (not /Volumes/<disk>). It is refused, so a note on it
    /// gets its own folder, not the whole mount as its vault; the same tree
    /// read normally still finds the vault.
    @Test func aMountWhoseVolumeReadFailsIsNotAVault() throws {
        let t = try makeTree(["mnt/share/.obsidian/app.json", "mnt/share/Notes/doc.md", "mnt/share/Private/secret.md"])
        defer { try? FileManager.default.removeItem(at: t) }
        let home = t.appendingPathComponent("home")
        let share = t.appendingPathComponent("mnt/share").standardizedFileURL
        let notes = t.appendingPathComponent("mnt/share/Notes")
        func failing(at failed: URL, _ answer: WikiVault.VolumeRead) -> (URL) -> WikiVault.VolumeRead {
            { url in
                let p = url.standardizedFileURL.resolvingSymlinksInPath().path
                return p == failed.resolvingSymlinksInPath().path ? answer : WikiVault.readIsVolume(url)
            }
        }
        #expect(WikiVault.obsidianRoot(above: notes, home: home, volume: WikiVault.readIsVolume)?.path == share.path,
                "read normally: an ordinary vault, found")
        #expect(WikiVault.obsidianRoot(above: notes, home: home, volume: failing(at: share, .unreadable)) == nil,
                "its isVolume read failed: not a vault root, and the walk stops there")
        #expect(WikiVault.obsidianRoot(above: notes, home: home, volume: failing(at: share, .volume)) == nil,
                "as for a mount that says it is one")
        #expect(!WikiVault.mayBeVaultRoot(share, home: home, volume: failing(at: share, .unreadable)))
        // A failure on the folder below the vault stops the walk there too.
        #expect(WikiVault.obsidianRoot(above: notes, home: home, volume: failing(at: notes.standardizedFileURL, .unreadable)) == nil)
        // A missing answer is not a refusal: the path rules decide.
        #expect(WikiVault.mayBeVaultRoot(share, home: home, volume: { _ in .missing }))
    }

    /// The error as Foundation may give it: POSIX at the top level, POSIX
    /// underneath a Cocoa error, or Cocoa's own no-such-file code (Sol,
    /// 0.6.1 review: a top-level ENOENT was unreadable, so a missing
    /// folder stopped discovery instead of falling through to the path
    /// rules).
    @Test func failedVolumeReadsAreClassifiedByTheirError() {
        func posix(_ c: Int32) -> NSError { NSError(domain: NSPOSIXErrorDomain, code: Int(c)) }
        func cocoa(_ code: Int, under: NSError? = nil) -> NSError {
            NSError(domain: NSCocoaErrorDomain, code: code, userInfo: under.map { [NSUnderlyingErrorKey: $0] } ?? [:])
        }
        #expect(WikiVault.volumeRead(failing: posix(ENOENT)) == .missing)
        #expect(WikiVault.volumeRead(failing: posix(ENOTDIR)) == .missing)
        #expect(WikiVault.volumeRead(failing: posix(EACCES)) == .unreadable)
        #expect(WikiVault.volumeRead(failing: cocoa(CocoaError.fileReadUnknown.rawValue, under: posix(ENOENT))) == .missing)
        #expect(WikiVault.volumeRead(failing: cocoa(CocoaError.fileReadNoSuchFile.rawValue, under: posix(EPERM))) == .unreadable)
        #expect(WikiVault.volumeRead(failing: cocoa(CocoaError.fileReadNoSuchFile.rawValue)) == .missing)
        #expect(WikiVault.volumeRead(failing: cocoa(CocoaError.fileReadUnknown.rawValue)) == .unreadable)
    }
}
