import Foundation
import Testing
@testable import CedricCore

/// Compare Mediums, wave 13: astra-542 (final newline and canonical
/// equivalence), astra-616 (Compare with Disk / Last Commit off the main
/// thread), astra-734 (Compare with Disk decodes a rewritten file afresh).
@Suite struct CompareMediumsWave13Tests {
    static func rows(_ l: String, _ r: String) -> (left: [String], right: [String], rows: [LineDiff.Row]) {
        let c = LineDiff.compareTexts(l, r)
        return (c.left, c.right, LineDiff.rows(c.ops))
    }
    static func changed(_ l: String, _ r: String) -> Int { rows(l, r).rows.filter { $0.kind != .same }.count }

    @Test("FIX astra-542 - a final-newline difference is a difference")
    func finalNewlineShown() {
        let marker = LineDiff.noFinalNewlineMarker
        // Left has the newline, right doesn't: the marker is on the right.
        let a = Self.rows("a\nb\n", "a\nb")
        #expect(a.right.last == marker)
        #expect(a.left.last == "b")
        #expect(a.rows.filter { $0.kind != .same }.count == 1)
        #expect(a.rows.last?.kind == .added)
        // And the other way round.
        let b = Self.rows("a\nb", "a\nb\n")
        #expect(b.left.last == marker)
        #expect(b.rows.last?.kind == .removed)
        // One line.
        #expect(Self.changed("x\n", "x") == 1)
        #expect(Self.changed("x", "x\n") == 1)
        // A difference on the last line plus the ending: both show.
        #expect(Self.changed("a\nb\n", "a\nc") == 2)
    }

    @Test("GUARD astra-542 - same endings, and empty text, compare as before")
    func finalNewlineGuards() {
        #expect(Self.changed("a\nb\n", "a\nb\n") == 0)
        #expect(Self.changed("a\nb", "a\nb") == 0)
        #expect(!Self.rows("a\nb", "a\nb").left.contains(LineDiff.noFinalNewlineMarker))
        // Empty text against a lone newline: already different lines, no marker added.
        let e = Self.rows("", "\n")
        #expect(!e.right.contains(LineDiff.noFinalNewlineMarker))
        #expect(e.rows.count == 1 && e.rows[0].kind == .added)
        #expect(Self.rows("", "").rows.isEmpty)
        // Ordinary differences unchanged.
        let d = Self.rows("a\nb\nc\n", "a\nx\nc\n")
        #expect(d.rows.map(\.kind) == [.same, .changed, .same])
        // lines itself is unchanged (git gutter, bookmarks).
        #expect(LineDiff.lines("a\nb") == LineDiff.lines("a\nb\n"))
    }

    @Test("FIX astra-542 - lines that differ only in canonical equivalence are changed")
    func canonicalShown() {
        let nfc = "caf\u{E9}"
        let nfd = "cafe\u{301}"
        #expect(nfc == nfd)   // String equality folds them
        let d = Self.rows("one\n\(nfc)\nthree\n", "one\n\(nfd)\nthree\n")
        #expect(d.rows.map(\.kind) == [.same, .changed, .same])
        // Not matched across positions either.
        let m = Self.rows("\(nfc)\nb\n", "b\n\(nfd)\n")
        #expect(m.rows.contains { $0.kind != .same })
        // Identical spellings stay the same.
        #expect(Self.changed("\(nfd)\n", "\(nfd)\n") == 0)
        #expect(Self.changed("\(nfc)\n", "\(nfc)\n") == 0)
    }

    @Test("GUARD astra-542 - the approximate flag (astra-387) still reported")
    func approximateKept() {
        let a = (0..<2002).map { "a\($0)" }.joined(separator: "\n")
        let b = (0..<2002).map { "b\($0)" }.joined(separator: "\n")
        #expect(LineDiff.compareTexts(a, b).approximate)
        #expect(!LineDiff.compareTexts("a\nb", "a\nc").approximate)
        // Plain diff keeps canonical equality for its other users.
        #expect(LineDiff.rows(LineDiff.diff(["caf\u{E9}"], ["cafe\u{301}"])).allSatisfy { $0.kind == .same })
    }

    @Test("FIX astra-542 - FileCompare prepares Compare's lines")
    func fileCompareUsesCompareTexts() {
        guard case .ready(let p) = FileCompare.prepare(leftText: "a\nb\n", read: { FileCompare.textOnly("a\nb") }) else {
            Issue.record("not ready"); return
        }
        #expect(p.right.last == LineDiff.noFinalNewlineMarker)
        #expect(p.rows.contains { $0.kind != .same })
        guard case .ready(let q) = FileCompare.prepare(leftText: "caf\u{E9}\n", read: { FileCompare.textOnly("cafe\u{301}\n") }) else {
            Issue.record("not ready"); return
        }
        #expect(q.rows.map(\.kind) == [.changed])
    }

    @Test("FIX astra-616 - preparing two texts runs in the background and completes", .offPool)
    func textsInBackground() {
        final class Box: @unchecked Sendable { var ready = false; var readOffMain = false }
        let box = Box()
        let done = DispatchSemaphore(value: 0)
        FileCompare.prepareInBackground(leftText: "a\nb\n", read: {
            box.readOffMain = !Thread.isMainThread
            return FileCompare.textOnly("a\nb")
        }, completionQueue: DispatchQueue.global()) { o in
            if case .ready(let p) = o { box.ready = p.rows.contains { $0.kind != .same } && p.right.last == LineDiff.noFinalNewlineMarker }
            done.signal()
        }
        Waits.signal(done, "the background compare completed")
        #expect(box.ready)
        #expect(box.readOffMain)
    }

    @Test("FIX astra-734 - a file rewritten in another encoding is decoded afresh for Compare with Disk")
    func diskCompareRereads() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("owlink-wave13-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("cafe.txt")
        // Opened as Latin-1, then rewritten as UTF-8 with BOM by another app.
        try Data([0x63, 0x61, 0x66, 0xE9, 0x0A]).write(to: url)
        let opened = try DocumentRead.read(url, encoding: nil).0
        #expect(opened.text == "caf\u{E9}\n")
        let old = opened.encoding
        try Data([0xEF, 0xBB, 0xBF] + Array("caf\u{E9} latte\n".utf8)).write(to: url)
        // The old way: read in the tab's encoding.
        if old != .utf8 {
            let wrong = try? DocumentRead.read(url, encoding: old).0.text
            #expect(wrong != "caf\u{E9} latte\n")
        }
        let r = try DocumentRead.reread(url, encoding: old, chosen: false)
        #expect(r.decoded.text == "caf\u{E9} latte\n")
        guard case .ready(let p) = FileCompare.prepare(leftText: opened.text, read: {
            try DocumentRead.reread(url, encoding: old, chosen: false).decoded
        }) else { Issue.record("not ready"); return }
        #expect(p.right == ["caf\u{E9} latte"])
    }
}
