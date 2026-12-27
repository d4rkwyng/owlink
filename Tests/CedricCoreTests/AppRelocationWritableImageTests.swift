#if os(macOS)
import Testing
import Foundation
@testable import CedricCore

@Suite struct AppRelocationWritableImageTests {
    private let apps = URL(fileURLWithPath: "/Applications", isDirectory: true)
    private let image = URL(fileURLWithPath: "/Volumes/Owlink/Owlink.app", isDirectory: true)
    private let download = URL(fileURLWithPath: "/Users/tester/Downloads/Owlink.app", isDirectory: true)

    private struct VolumeFS: AppInstallFileSystem {
        let base: FakeInstallFS
        var diskImages: Set<String> = []

        init(_ source: URL) {
            base = FakeInstallFS(items: ["/Applications", source.path], writable: ["/Applications"])
        }

        func isDiskImageVolume(_ url: URL) -> Bool { diskImages.contains { url.path.hasPrefix($0) } }
        func isReadOnlyVolume(_ url: URL) -> Bool { base.isReadOnlyVolume(url) }
        func exists(_ url: URL) -> Bool { base.exists(url) }
        func identity(_ url: URL) -> FileIdentity? { base.identity(url) }
        func isWritableFolder(_ url: URL) -> Bool { base.isWritableFolder(url) }
        func createFolder(_ url: URL) throws { try base.createFolder(url) }
        func copy(_ from: URL, to: URL) throws { try base.copy(from, to: to) }
        func renameExclusive(_ from: URL, to: URL) throws { try base.renameExclusive(from, to: to) }
        func swap(_ a: URL, _ b: URL) throws { try base.swap(a, b) }
        func remove(_ url: URL) throws { try base.remove(url) }
        func removeEmptyFolder(_ url: URL) throws { try base.removeEmptyFolder(url) }
        func trash(_ url: URL) throws -> URL? { try base.trash(url) }
        func removeQuarantine(under url: URL) throws { try base.removeQuarantine(under: url) }
        func signatureMatchesRunningApp(_ url: URL) -> Bool { base.signatureMatchesRunningApp(url) }
        func appIdentity(at url: URL) -> AppIdentity { base.appIdentity(at: url) }
        var runningAppIdentity: AppIdentity? { base.runningAppIdentity }
    }

    // Exercise the real classifier with every volume flag its signature accepts.
    private func classifyImage(_ classify: (URL, Bool?, URL?, [URL], Bool, Bool) -> AppLocation,
                               fs: VolumeFS) -> AppLocation {
        classify(image, false, nil, [apps], fs.isReadOnlyVolume(image), false)
    }

    private func classifyImage(_ classify: (URL, Bool?, URL?, [URL], Bool, Bool, Bool) -> AppLocation,
                               fs: VolumeFS) -> AppLocation {
        classify(image, false, nil, [apps], fs.isReadOnlyVolume(image), false, fs.isDiskImageVolume(image))
    }

    @Test("FIX - A writable disk image keeps its original even when classified as elsewhere")
    func writableImagePlan() throws {
        var fs = VolumeFS(image)
        fs.diskImages = ["/Volumes/Owlink/"]
        let location = AppLocation.classify(bundle: image, translocated: false, original: nil,
                                            applicationsFolders: [apps], onReadOnlyVolume: fs.isReadOnlyVolume(image),
                                            quarantined: false)
        let plan = try AppMovePlan.make(location: location, source: image, folders: [apps], fs: fs)
        #expect(!plan.trashOriginal)
        #expect(plan.originalIdentity == nil)
    }

    @Test("FIX - A writable disk image is recognized and offers Move to Applications")
    func writableImageLocation() {
        var fs = VolumeFS(image)
        fs.diskImages = ["/Volumes/Owlink/"]
        let location = classifyImage(AppLocation.classify, fs: fs)
        #expect(location == .diskImage)
        #expect(location.offersMove)
    }

    @Test("GUARD - A writable download goes to the Trash")
    func writableDownload() throws {
        let fs = VolumeFS(download)
        let plan = try AppMovePlan.make(location: .elsewhere(quarantined: true), source: download,
                                        folders: [apps], fs: fs)
        #expect(plan.trashOriginal)
    }

    @Test("GUARD - A read-only volume still counts as a disk image and keeps its original")
    func readOnlyImage() throws {
        let fs = VolumeFS(image)
        fs.base.readOnly = ["/Volumes/Owlink/"]
        let location = classifyImage(AppLocation.classify, fs: fs)
        #expect(location == .diskImage)
        let plan = try AppMovePlan.make(location: location, source: image, folders: [apps], fs: fs)
        #expect(!plan.trashOriginal)
    }

    @Test("GUARD - A translocated download sends the writable original to the Trash")
    func translocatedDownload() throws {
        let source = URL(fileURLWithPath: AppLocationTests.translocatedPath, isDirectory: true)
        let fs = VolumeFS(source)
        fs.base.items.insert(download.path)
        fs.base.readOnly = [source.path]
        let plan = try AppMovePlan.make(location: .translocated(original: download), source: source,
                                        folders: [apps], fs: fs)
        _ = try AppMover(fs: fs).install(plan, replaceExisting: false)
        #expect(fs.base.trashed == [download.path])
    }
}
#endif
