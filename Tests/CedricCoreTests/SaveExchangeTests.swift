import Foundation
import Testing
@testable import CedricCore

/// dl-swap-01: another program's write between a save's last look and its rename was thrown away. The save now
/// exchanges the two files, looks at the one that came out, and puts it back when it isn't the file it checked.
@Suite struct SaveExchangeTests {
    private let fm = FileManager.default
    private let old = Data("old\n".utf8), theirs = Data("their text\n".utf8)
    private let mine = Data([0xEF, 0xBB, 0xBF]) + Data("mine\r\nand\nmine\r".utf8)

    private func inFolder(_ body: (_ dir: URL, _ doc: URL) throws -> Void) throws {
        let dir = tempDir()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        try body(dir, dir.appendingPathComponent("doc.txt"))
    }

    private func names(_ dir: URL) throws -> [String] { try fm.contentsOfDirectory(atPath: dir.path).sorted() }

    /// Saves `mine` while `meanwhile` runs after the last look.
    private func save(_ doc: URL, noSwap: Bool = false, _ meanwhile: @escaping @Sendable () -> Void) throws {
        var f = DocumentWrite.Faults()
        f.beforeRename = meanwhile
        f.noSwap = noSwap
        try DocumentWrite.write(mine, to: doc, faults: f)
    }

    /// The save was refused because the file changed.
    private func refused(_ body: () throws -> Void) -> Bool {
        do { try body(); return false } catch {
            let n = error as NSError
            return n.code == Int(EBUSY) || (n.userInfo[NSUnderlyingErrorKey] as? NSError)?.code == Int(EBUSY)
        }
    }

    enum Other: CaseIterable, Sendable { case writesInPlace, savesAtomically }

    @Test(arguments: Other.allCases) func anotherProgramsTextIsPutBack(_ other: Other) throws {
        try inFolder { dir, doc in
            try old.write(to: doc)
            let theirs = theirs
            let stopped = refused {
                try save(doc) {
                    switch other {
                    case .writesInPlace:
                        guard let h = try? FileHandle(forWritingTo: doc) else { return }
                        try? h.truncate(atOffset: 0)
                        try? h.write(contentsOf: theirs)
                        try? h.close()
                    case .savesAtomically: try? theirs.write(to: doc, options: .atomic)
                    }
                }
            }
            #expect(stopped)
            #expect(try Data(contentsOf: doc) == theirs)
            #expect(try names(dir) == ["doc.txt"], "no new file left beside it")
        }
    }

    @Test func aFileThatAppearedIsNotReplaced() throws {
        try inFolder { dir, doc in
            let theirs = theirs
            let stopped = refused { try save(doc) { try? theirs.write(to: doc) } }
            #expect(stopped)
            let left = try Data(contentsOf: doc), all = try names(dir)
            #expect(left == theirs)
            #expect(all == ["doc.txt"])
        }
    }

    @Test func aLinkOrFolderPutThereStays() throws {
        for folder in [false, true] {
            try inFolder { dir, doc in
                try old.write(to: doc)
                let elsewhere = dir.appendingPathComponent("elsewhere.txt")
                try theirs.write(to: elsewhere)
                #expect(throws: (any Error).self) {
                    try save(doc) {
                        unlink(doc.path)
                        if folder { mkdir(doc.path, 0o755) } else { symlink(elsewhere.path, doc.path) }
                    }
                }
                var st = stat()
                #expect(lstat(doc.path, &st) == 0 && st.st_mode & S_IFMT == (folder ? S_IFDIR : S_IFLNK))
                #expect(try Data(contentsOf: elsewhere) == theirs)
                #expect(try names(dir) == ["doc.txt", "elsewhere.txt"])
            }
        }
    }

    /// GUARD: what saved before still does, byte for byte, with nothing left beside the file.
    @Test func ordinarySavesAreWhole() throws {
        for noSwap in [false, true] {
            for existing in [true, false] {
                for deleted in [false, true] {
                    try inFolder { dir, doc in
                        if existing { try old.write(to: doc); chmod(doc.path, 0o640) }
                        try save(doc, noSwap: noSwap) { if deleted { unlink(doc.path) } }
                        #expect(try Data(contentsOf: doc) == mine)
                        #expect(try names(dir) == ["doc.txt"])
                        var st = stat()
                        #expect(stat(doc.path, &st) == 0)
                        if existing { #expect(st.st_mode & 0o777 == 0o640) }
                    }
                }
            }
        }
    }

    /// GUARD: a change of the file's tags or permissions meanwhile is no change of its text.
    @Test func aTagSetMeanwhileDoesNotFailTheSave() throws {
        try inFolder { dir, doc in
            try old.write(to: doc)
            try save(doc) { setxattr(doc.path, "org.owlink.test", "v", 1, 0, 0) }
            #expect(try Data(contentsOf: doc) == mine)
            #expect(try names(dir) == ["doc.txt"])
        }
    }

    /// Replace in Files writes the same way.
    @Test func replaceInFilesPutsAnotherProgramsTextBack() throws {
        try inFolder { dir, doc in
            try old.write(to: doc)
            let fd = open(dir.path, O_RDONLY | O_DIRECTORY)
            defer { close(fd) }
            #expect(throws: TreeWrite.ChangedBeforeRename.self) {
                try TreeWrite.replace(mine, name: "doc.txt", in: fd, mode: 0o644, afterLastLook: { try? theirs.write(to: doc) })
            }
            #expect(try Data(contentsOf: doc) == theirs)
            #expect(try names(dir) == ["doc.txt"])
            try TreeWrite.replace(mine, name: "doc.txt", in: fd, mode: 0o644)
            #expect(try Data(contentsOf: doc) == mine)
            #expect(try names(dir) == ["doc.txt"])
        }
    }
}
