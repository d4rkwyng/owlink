import Foundation
import Testing
@testable import CedricCore

/// Compare Mediums, wave 11: astra-387 (the edit-distance limit is reported),
/// astra-389 (Compare with Last Commit and a binary property list).
@Suite struct CompareMediumsWave11Tests {
    static func numbered(_ prefix: String, _ n: Int) -> [String] { (0..<n).map { "\(prefix)\($0)" } }

    @Test("FIX astra-387 - past the 4000 edit-distance limit the diff says it is approximate")
    func approximatePastLimit() {
        // 2002 + 2002 = 4004 edits: past the limit.
        let a = Self.numbered("a", 2002), b = Self.numbered("b", 2002)
        let d = LineDiff.diffWithStatus(a, b)
        #expect(d.approximate)
        #expect(d.ops == LineDiff.diff(a, b))
        #expect(LineDiff.apply(d.ops, a: a, b: b) == b)
        // Shared prefix and suffix don't hide it.
        let p = LineDiff.diffWithStatus(["head"] + a + ["tail"], ["head"] + b + ["tail"])
        #expect(p.approximate)
    }

    @Test("GUARD astra-387 - a diff within the limit, even a full replacement, is exact")
    func exactWithinLimit() {
        // 2000 + 2000 = 4000 edits: exactly the limit, still exact.
        #expect(!LineDiff.diffWithStatus(Self.numbered("a", 2000), Self.numbered("b", 2000)).approximate)
        #expect(!LineDiff.diffWithStatus(["a", "b", "c"], ["a", "x", "c"]).approximate)
        #expect(!LineDiff.diffWithStatus([], []).approximate)
        #expect(!LineDiff.diffWithStatus([], ["x"]).approximate)
        #expect(!LineDiff.diffWithStatus(["x"], []).approximate)
        // Many lines, few differences.
        let a = Self.numbered("l", 10_000)
        var b = a
        b[5000] = "changed"
        let d = LineDiff.diffWithStatus(a, b)
        #expect(!d.approximate)
        #expect(LineDiff.rows(d.ops).filter { $0.kind == .changed }.count == 1)
    }

    @Test("FIX astra-387 - Compare With a file carries the approximate flag")
    func fileCompareCarriesFlag() {
        let a = Self.numbered("a", 2002).joined(separator: "\n")
        let b = Self.numbered("b", 2002).joined(separator: "\n")
        guard case .ready(let p) = FileCompare.prepare(leftText: a, read: { DecodedText(text: b, encoding: .utf8, lineEnding: .lf, mixedLineEndings: false) }) else {
            Issue.record("not ready"); return
        }
        #expect(p.approximate)
        guard case .ready(let q) = FileCompare.prepare(leftText: "a\nb", read: { DecodedText(text: "a\nc", encoding: .utf8, lineEnding: .lf, mixedLineEndings: false) }) else {
            Issue.record("not ready"); return
        }
        #expect(!q.approximate)
    }

    @Test("FIX astra-389 - HEAD's binary property list is the XML text the editor shows")
    func gitBaseOfBinaryPlistIsXML() throws {
        let object: [String: Any] = ["Name": "Owlink", "Count": 42, "List": ["a", "b"]]
        let binary = try PropertyListSerialization.data(fromPropertyList: object, format: .binary, options: 0)
        #expect(PlistFile.isBinaryPlist(binary))
        let xml = try PlistFile.xmlText(fromBinary: binary)
        let base = PlistFile.gitBaseText(binary, encoding: .utf8)
        #expect(base == xml)
        // The editor side is the same XML, so an unchanged file compares equal.
        let rows = LineDiff.rows(LineDiff.diff(LineDiff.lines(base ?? ""), LineDiff.lines(xml)))
        #expect(rows.allSatisfy { $0.kind == .same })
        // Before: the raw bytes decoded as text differ from the XML.
        let raw = TextCodec.decode(binary)?.text
        #expect(raw != xml)
    }

    @Test("GUARD astra-389 - other blobs decode as before")
    func gitBaseOfTextUnchanged() throws {
        let text = Data("hello\nworld\n".utf8)
        #expect(PlistFile.gitBaseText(text, encoding: .utf8) == "hello\nworld\n")
        let xmlPlist = try PropertyListSerialization.data(fromPropertyList: ["a": 1], format: .xml, options: 0)
        #expect(PlistFile.gitBaseText(xmlPlist, encoding: .utf8) == String(decoding: xmlPlist, as: UTF8.self))
        // Not a valid binary plist despite the header: decoded as before.
        let broken = Data("bplist00".utf8) + Data([0xFF, 0xFE, 0x01])
        #expect(PlistFile.gitBaseText(broken, encoding: .utf8) == TextCodec.decode(broken)?.text)
    }
}
