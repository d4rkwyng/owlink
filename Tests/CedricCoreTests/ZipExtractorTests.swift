import Foundation
import Testing
@testable import CedricCore

/// Extracting untrusted zips: nothing outside the folder, nothing
/// overwritten, no full disk, nothing left behind.
@Suite struct ZipExtractorTests {
    typealias Part = MiniZip.Part
    let fm = FileManager.default

    /// A folder `out` inside a folder of our own, so an escape would show.
    func sandbox(_ body: (_ base: URL, _ out: URL) throws -> Void) throws {
        let base = fm.temporaryDirectory.appendingPathComponent("zip-extract-\(UUID().uuidString)")
        let out = base.appendingPathComponent("out")
        try fm.createDirectory(at: out, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        try body(base, out)
    }

    func contents(_ parts: [Part]) throws -> ZipContents { try ZipContents(ZipArchive(data: MiniZip.build(parts), limits: ZipContents.limits)) }

    /// Every path under `url`, hidden ones too.
    func tree(_ url: URL) -> [String] { (try? fm.subpathsOfDirectory(atPath: url.path).sorted()) ?? [] }
    func text(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }

    @Test func listsATree() throws {
        let c = try contents([MiniZip.part("b/two.txt", "22"), MiniZip.part("a.txt", "1"), .init(name: "b/", data: Data()),
                              MiniZip.part("b/c/three.txt", "333"), MiniZip.part("__MACOSX/._a.txt", "junk"), MiniZip.part("b/.DS_Store", "junk")])
        #expect(c.roots.map(\.name) == ["a.txt", "b"])
        #expect(c.roots[1].children.map(\.name) == ["c", "two.txt"])
        #expect(c.roots[1].size == 5 && c.roots[1].fileCount == 2)
        #expect(c.fileCount == 3 && c.size == 6)
    }

    @Test func extractsAllIntoANewFolder() throws {
        try sandbox { base, out in
            let c = try contents([MiniZip.part("a.txt", "one"), .init(name: "d/b.bin", data: ZipArchiveTests.big, deflate: true), .init(name: "empty/", data: Data())])
            let r = try ZipExtractor(c, zip: nil).extractAll(named: "stuff", into: out)
            #expect(r.created.map(\.lastPathComponent) == ["stuff"] && r.files == 2 && r.skipped.isEmpty)
            #expect(tree(base) == ["out", "out/stuff", "out/stuff/a.txt", "out/stuff/d", "out/stuff/d/b.bin", "out/stuff/empty"])
            #expect(try Data(contentsOf: out.appendingPathComponent("stuff/d/b.bin")) == ZipArchiveTests.big)
        }
    }

    @Test func oneFolderAtTheTopIsNotWrappedAgain() throws {
        try sandbox { _, out in
            let c = try contents([MiniZip.part("proj/a.txt", "one"), MiniZip.part("proj/b.txt", "two")])
            _ = try ZipExtractor(c, zip: nil).extractAll(named: "stuff", into: out)
            #expect(tree(out) == ["proj", "proj/a.txt", "proj/b.txt"])
        }
    }

    @Test(arguments: ["../evil.txt", "a/../../evil.txt", "/tmp/owlink-zip-evil.txt", "..\\evil.txt", "a\\..\\..\\evil.txt", "..", "/", "", "a/\0b", "./../evil.txt",
                      String(repeating: "d/", count: 5000) + "evil.txt"])
    func anUnsafePathWritesNothingOutside(_ name: String) throws {
        try sandbox { base, out in
            let c = try contents([MiniZip.part(name, "evil"), MiniZip.part("good.txt", "good")])
            let r = try ZipExtractor(c, zip: nil).extractAll(named: "stuff", into: out)
            #expect(tree(base) == ["out", "out/stuff", "out/stuff/good.txt"])
            #expect(r.skipped.map(\.reason) == [.problem(.unsafePath)])
            #expect(!fm.fileExists(atPath: "/tmp/owlink-zip-evil.txt"))
        }
    }

    /// A link to outside, then a file "inside" it: the classic way out.
    @Test func linksAreNeverMade() throws {
        try sandbox { base, out in
            let c = try contents([.init(name: "sub", data: Data(base.path.utf8), mode: 0o120777), MiniZip.part("sub/evil.txt", "evil"),
                                  .init(name: "pipe", data: Data(), mode: 0o010644)])
            let r = try ZipExtractor(c, zip: nil).extractAll(named: "stuff", into: out)
            #expect(tree(base) == ["out", "out/stuff", "out/stuff/sub", "out/stuff/sub/evil.txt"])
            #expect(r.skipped.map(\.reason) == [.problem(.link), .problem(.link)])
        }
    }

    @Test func nothingIsOverwritten() throws {
        try sandbox { _, out in
            try Data("mine".utf8).write(to: out.appendingPathComponent("a.txt"))
            try fm.createDirectory(at: out.appendingPathComponent("stuff"), withIntermediateDirectories: false)
            let c = try contents([MiniZip.part("a.txt", "theirs"), MiniZip.part("b.txt", "b")])
            let x = ZipExtractor(c, zip: nil)
            #expect(try x.extract([c.roots[0]], into: out).created.map(\.lastPathComponent) == ["a 2.txt"])
            #expect(try x.extract([c.roots[0]], into: out).created.map(\.lastPathComponent) == ["a 3.txt"])
            #expect(try x.extractAll(named: "stuff", into: out).created.map(\.lastPathComponent) == ["stuff 2"])
            #expect(text(out.appendingPathComponent("a.txt")) == "mine")
            #expect(text(out.appendingPathComponent("a 2.txt")) == "theirs")
            #expect(tree(out.appendingPathComponent("stuff")).isEmpty)
        }
    }

    @Test func sameNamesInTheZipAllSurvive() throws {
        try sandbox { _, out in
            let c = try contents([MiniZip.part("a.txt", "1"), MiniZip.part("a.txt", "2"), MiniZip.part("a.txt/b", "3")])
            _ = try ZipExtractor(c, zip: nil).extractAll(named: "s", into: out)
            let s = out.appendingPathComponent("s")
            let files = tree(s).filter { var d: ObjCBool = false; _ = fm.fileExists(atPath: s.appendingPathComponent($0).path, isDirectory: &d); return !d.boolValue }
            #expect(Set(files.compactMap { text(s.appendingPathComponent($0)) }) == ["1", "2", "3"])
        }
    }

    @Test func aZipTooBigForTheDiskIsRefusedBeforeWriting() throws {
        try sandbox { base, out in
            let c = try contents((0..<4).map { Part(name: "b\($0)", data: Data("x".utf8), deflate: true, declaredSize: 0xFFFF_FFF0) })
            var x = ZipExtractor(c, zip: nil)
            x.available = 10 << 30
            #expect(throws: ZipExtractor.Failure.self) { try x.extractAll(named: "s", into: out) }
            #expect(tree(base) == ["out"])
        }
        // Sizes that overflow don't pass as small.
        try sandbox { _, out in
            let c = try contents((0..<3).map { Part(name: "b\($0)", data: Data("x".utf8), declaredSize: 0x3FFF_FFFF_FFFF_FFFF, zip64: true) })
            #expect(throws: ZipExtractor.Failure.self) { try ZipExtractor(c, zip: nil).extractAll(named: "s", into: out) }
        }
    }

    @Test func aLyingBombIsStoppedAndOnlyItIsLost() throws {
        try sandbox { _, out in
            let c = try contents([.init(name: "bomb", data: Data(count: 50 << 20), deflate: true, declaredSize: 1000), MiniZip.part("good.txt", "good"),
                                  .init(name: "bad", data: Data("x".utf8), crc: 7)])
            let r = try ZipExtractor(c, zip: nil).extractAll(named: "s", into: out)
            #expect(tree(out) == ["s", "s/good.txt"])
            #expect(r.skipped == [.init(name: "bad", reason: .damaged), .init(name: "bomb", reason: .damaged)])
        }
    }

    @Test func cancellingLeavesNothing() throws {
        try sandbox { base, out in
            let c = try contents([MiniZip.part("a.txt", "one"), .init(name: "b.bin", data: ZipArchiveTests.big, deflate: true)])
            var stop = false
            #expect(throws: CancellationError.self) {
                try ZipExtractor(c, zip: nil).extractAll(named: "s", into: out, isCancelled: { stop }, progress: { if $0 > 3 { stop = true } })
            }
            #expect(tree(base) == ["out"])
        }
    }

    @Test func whenNothingCanBeExtractedNothingIsMade() throws {
        try sandbox { base, out in
            let c = try contents([.init(name: "secret", data: Data("x".utf8), flags: 1)])
            #expect(throws: ZipExtractor.Failure.nothingExtracted([.init(name: "secret", reason: .problem(.encrypted))])) {
                try ZipExtractor(c, zip: nil).extractAll(named: "s", into: out)
            }
            #expect(tree(base) == ["out"])
        }
    }

    /// A folder whose files are all unreadable is not a result either.
    @Test func aFolderWithNothingReadableIsNotLeftEmpty() throws {
        try sandbox { base, out in
            let c = try contents([.init(name: "a.txt", data: Data("x".utf8), flags: 1), .init(name: "media/b.txt", data: Data("x".utf8), flags: 1)])
            #expect(throws: ZipExtractor.Failure.self) { try ZipExtractor(c, zip: nil).extractAll(named: "s", into: out) }
            #expect(tree(base) == ["out"])
        }
    }

    @Test func aZipOfEmptyFoldersStillExtracts() throws {
        try sandbox { _, out in
            let r = try ZipExtractor(contents([MiniZip.part("a/", ""), MiniZip.part("b/", "")]), zip: nil).extractAll(named: "s", into: out)
            #expect(tree(out) == ["s", "s/a", "s/b"] && r.skipped.isEmpty)
        }
    }

    @Test func aNameTooLongIsSkippedNotFatal() throws {
        try sandbox { _, out in
            let c = try contents([MiniZip.part(String(repeating: "n", count: 300), "x"), MiniZip.part("good.txt", "good")])
            let r = try ZipExtractor(c, zip: nil).extractAll(named: "s", into: out)
            #expect(tree(out) == ["s", "s/good.txt"] && r.skipped.count == 1)
        }
    }

    @Test func modesDatesAndQuarantineAreKept() throws {
        try sandbox { base, out in
            let zip = base.appendingPathComponent("z.zip")
            try MiniZip.build([.init(name: "run.sh", data: Data("x".utf8), mode: 0o106777, dosDate: 46 << 9 | 1 << 5 | 2),
                               .init(name: "none.txt", data: Data("x".utf8), mode: 0o100000)]).write(to: zip)
            let mark = Array("0083;00000000;Safari;".utf8)
            #expect(setxattr(zip.path, "com.apple.quarantine", mark, mark.count, 0, 0) == 0)
            let r = try ZipExtractor(ZipContents(url: zip), zip: zip).extractAll(named: "s", into: out)
            let run = r.created[0].appendingPathComponent("run.sh").path, none = r.created[0].appendingPathComponent("none.txt").path
            #expect(try fm.attributesOfItem(atPath: run)[.posixPermissions] as? Int == 0o755)
            #expect(try fm.attributesOfItem(atPath: none)[.posixPermissions] as? Int == 0o600)
            #expect(try fm.attributesOfItem(atPath: run)[.modificationDate] as? Date == Calendar.current.date(from: DateComponents(year: 2026, month: 1, day: 2)))
            #expect(getxattr(run, "com.apple.quarantine", nil, 0, 0, 0) > 0)
        }
    }

    /// Composed and decomposed é both come out as the zip spells them.
    @Test func namesKeepTheirExactSpelling() throws {
        try sandbox { _, out in
            for name in ["caf\u{E9}.txt", "nai\u{308}ve.txt"] {
                let c = try contents([MiniZip.part(name, "x"), MiniZip.part("d/" + name, "x")])
                _ = try ZipExtractor(c, zip: nil).extract(c.roots, into: out)
                for folder in [out, out.appendingPathComponent(name.hasPrefix("c") ? "d" : "d 2")] {
                    guard let dir = opendir(folder.path) else { Issue.record("no \(folder.lastPathComponent)"); return }
                    defer { closedir(dir) }
                    var found: [[UInt8]] = []
                    while let e = readdir(dir) { found.append(withUnsafeBytes(of: e.pointee.d_name) { Array($0.prefix(Int(e.pointee.d_namlen))) }) }
                    #expect(found.contains(Array(name.utf8)), "\(name) in \(folder.lastPathComponent)")
                }
            }
        }
    }

    /// Dragged out: written as the place it was dropped, replacing nothing.
    @Test func oneItemGoesWhereItIsDropped() throws {
        try sandbox { base, out in
            let c = try contents([MiniZip.part("a.txt", "new"), MiniZip.part("d/b.txt", "bb"), MiniZip.part("caf\u{E9}.txt", "x")])
            let x = ZipExtractor(c, zip: nil), a = c.roots[0], cafe = c.roots[1], d = c.roots[2]
            _ = try x.extract(a, to: out.appendingPathComponent("given.txt"))
            _ = try x.extract(d, to: out.appendingPathComponent("d"))
            #expect(tree(out) == ["d", "d/b.txt", "given.txt"] && text(out.appendingPathComponent("given.txt")) == "new")
            try Data("mine".utf8).write(to: out.appendingPathComponent("a.txt"))
            let r = try x.extract(a, to: out.appendingPathComponent("a.txt"))
            #expect(text(out.appendingPathComponent("a.txt")) == "mine")
            #expect(r.created.map(\.lastPathComponent) == ["a 2.txt"] && text(r.created[0]) == "new")
            // As the zip spells it, though the URL spells it another way.
            let other = base.appendingPathComponent("other")
            try fm.createDirectory(at: other, withIntermediateDirectories: true)
            _ = try x.extract(cafe, to: other.appendingPathComponent("cafe\u{301}.txt"))
            let dir = try #require(opendir(other.path))
            defer { closedir(dir) }
            var names: [[UInt8]] = []
            while let e = readdir(dir) { names.append(withUnsafeBytes(of: e.pointee.d_name) { Array($0.prefix(Int(e.pointee.d_namlen))) }) }
            #expect(names.contains(Array("caf\u{E9}.txt".utf8)))
        }
    }

    @Test func aStoppedDragLeavesNothing() throws {
        try sandbox { _, out in
            let c = try contents([MiniZip.part("a.txt", "0123456789")])
            let job = ZipExtraction()
            #expect(throws: CancellationError.self) {
                try job.run(ZipExtractor(c, zip: nil), c.roots[0], to: out.appendingPathComponent("a.txt")) { _ in job.cancel() }
            }
            job.cancelAndWait()
            #expect(tree(out).isEmpty)
        }
    }

    /// The copies viewer tabs show: private, not writable, gone when no
    /// tab has them; no other file is ever touched.
    @Test func copiesForViewersComeAndGo() throws {
        try sandbox { base, out in
            let copies = ZipItemCopies(session: base)
            func copy() throws -> URL {
                let url = try copies.newFolder().appendingPathComponent("p.png")
                try Data("x".utf8).write(to: url)
                copies.protect(url)
                return url
            }
            let a = try copy(), b = try copy()
            #expect(try fm.attributesOfItem(atPath: a.path)[.posixPermissions] as? Int == 0o400)
            #expect(try fm.attributesOfItem(atPath: copies.directory.path)[.posixPermissions] as? Int == 0o700)
            let mine = out.appendingPathComponent("mine.png")
            try Data("m".utf8).write(to: mine)
            #expect(copies.isCopy(a) && !copies.isCopy(mine) && !copies.isCopy(copies.directory))
            let sly = copies.directory.appendingPathComponent("\(UUID().uuidString)/../../out/mine.png")
            #expect(!copies.isCopy(sly))
            for url in [mine, sly, copies.directory] { copies.remove(url) }
            #expect(fm.fileExists(atPath: mine.path) && fm.fileExists(atPath: a.path))
            copies.prune(keeping: [b.path, mine.path])
            #expect(!fm.fileExists(atPath: a.path) && fm.fileExists(atPath: b.path))
            copies.remove(b)
            copies.prune(keeping: [])
            #expect(tree(base) == ["out", "out/mine.png"])
        }
    }

    @Test func tooManyImpliedFoldersAreRefused() throws {
        let deep = (0..<50).map { MiniZip.part("\($0)/" + String(repeating: "d/", count: 90) + "f", "x") }
        let archive = try ZipArchive(data: MiniZip.build(deep))
        #expect(throws: OfficeLimitError.tooLarge(.entries)) { try ZipContents(archive, maxNodes: 1000) }
    }
}
