import Foundation
import Testing
@testable import CedricCore

/// `SecretMask` (0.7.3, astra-660/661): the secret rule's shapes as one type, and the mask built on it.
/// Every token is synthetic and built in pieces.
@Suite struct SecretMaskTests {
    static let github = "gh" + "p_" + String(repeating: "aB3dE", count: 8)
    static let aws = "AK" + "IA" + "IOSFODNN7EXAMPLE"
    static let pemBegin = "-----" + "BEGIN RSA PRIVATE" + " KEY-----"
    static let pemBody = "MIIEowIBAAKCAQEAfakefakefakefakefake"
    static let pemEnd = "-----" + "END RSA PRIVATE" + " KEY-----"
    static let nearMisses = ["gh" + "p_tooshort", "AK" + "IA" + "SHORT", "sk-learn-model-selection-utilities", "postgres://user:password@localhost/db"]

    static var doc: String {
        "Notes.\ntoken \(github) here\nkey \(aws)\n\(pemBegin)\n\(pemBody)\n\(pemEnd)\nids \(nearMisses[0]) and \(nearMisses[1]).\nThis are the end.\n"
    }

    @Test func findsTheRulesShapesInOrderAndNotTheNearMisses() {
        let found = SecretMask.matches(in: Self.doc)
        #expect(found.map(\.kind) == ["a GitHub token", "an AWS access key", "a private key"], "\(found.map(\.kind))")
        let ns = Self.doc as NSString
        #expect(ns.substring(with: found[0].range) == Self.github)
        #expect(ns.substring(with: found[1].range) == Self.aws)
        for m in Self.nearMisses { #expect(!SecretMask.containsSecret(m), "\(m)") }
        // The rule keeps reporting the first span, as before.
        #expect(RulesHintProvider.secret(Self.doc)?.range == found[0].range)
    }

    @Test func aPasswordInAURLIsOnlyThePassword() throws {
        let url = "postgres://app:" + "Xk29f" + "Pq7v@db.internal:5432/app"
        let m = try #require(SecretMask.matches(in: "DATABASE_URL=" + url).first)
        #expect(("DATABASE_URL=" + url as NSString).substring(with: m.range) == "Xk29f" + "Pq7v")
    }

    /// GUARD: text with no secret comes back byte for byte, with no spans.
    @Test func ordinaryTextIsUnchanged() {
        let text = "Hello, world.\nline two with a url https://example.com/a and ids \(Self.nearMisses[0])\n"
        let m = SecretMask.mask(text)
        #expect(m.text == text && m.spans.isEmpty)
        #expect(SecretMask.mask("").text == "")
    }

    @Test func maskReplacesEachSecretWithAStablePlaceholder() {
        let text = "a \(Self.github) b \(Self.aws) c \(Self.github) d"
        let m = SecretMask.mask(text)
        #expect(m.text == "a [secret-1] b [secret-2] c [secret-1] d")
        #expect(m.spans.map(\.placeholder) == ["[secret-1]", "[secret-2]", "[secret-1]"])
        #expect(!SecretMask.containsSecret(m.text))
    }

    @Test func aPrivateKeyIsMaskedFromItsBeginLineToItsEndLine() {
        let m = SecretMask.mask("before\n\(Self.pemBegin)\n\(Self.pemBody)\n\(Self.pemEnd)\nafter\n")
        #expect(m.text == "before\n[secret-1]\nafter\n")
        // The END is not in the text (a window cut it off): the body is not sent either.
        let cut = SecretMask.mask("before\n\(Self.pemBegin)\n\(Self.pemBody)\n")
        #expect(cut.text == "before\n[secret-1]" && !cut.text.contains(Self.pemBody))
    }

    @Test func aRangeInTheMaskedTextMapsBackToTheOriginal() throws {
        let m = SecretMask.mask(Self.doc)
        let masked = m.text as NSString
        let word = masked.range(of: "This are")
        let back = try #require(m.originalRange(ofMasked: word))
        #expect((Self.doc as NSString).substring(with: back) == "This are")
        let near = masked.range(of: "ids ")
        #expect((Self.doc as NSString).substring(with: try #require(m.originalRange(ofMasked: near))) == "ids ")
        // A range that touches a placeholder maps to nothing.
        #expect(m.originalRange(ofMasked: masked.range(of: "[secret-1]")) == nil)
    }

    @Test func restoreGivesTheOriginalsBackForPlaceholdersItHandedOut() {
        let session = SecretMask.Session()
        let masked = session.mask("x \(Self.github) y")
        #expect(masked == "x [secret-1] y")
        #expect(session.restore("keep [secret-1] and [secret-7] as is") == "keep \(Self.github) and [secret-7] as is")
        #expect(session.restore("nothing here") == "nothing here")
        // The same secret keeps its number across calls.
        #expect(session.mask(Self.github) == "[secret-1]")
        #expect(session.mask(Self.aws) == "[secret-2]")
        #expect(SecretMask.containsPlaceholder("see [secret-2]") && !SecretMask.containsPlaceholder("see [secret-]"))
    }

    @Test func aStreamFilterNeverShowsATokenCutAcrossPieces() {
        let session = SecretMask.Session()
        let filter = SecretMask.StreamFilter(session: session)
        let text = "The token is \(Self.github) and the key is \(Self.aws).\n\(Self.pemBegin)\n\(Self.pemBody)\n\(Self.pemEnd)\nDone."
        var shown = ""
        var rest = Substring(text)
        while !rest.isEmpty { shown += filter.feed(String(rest.prefix(5))); rest = rest.dropFirst(5) }
        shown += filter.finish()
        #expect(shown == "The token is [secret-1] and the key is [secret-2].\n[secret-3]\nDone.", Comment(rawValue: shown))
    }

    /// GUARD: the stream filter hands ordinary text through, all of it, in order.
    @Test func aStreamFilterPassesOrdinaryTextThrough() {
        let filter = SecretMask.StreamFilter(session: SecretMask.Session())
        var shown = ""
        for piece in ["Hel", "lo wor", "ld, this is ", "fine.\n", "Bye"] { shown += filter.feed(piece) }
        shown += filter.finish()
        #expect(shown == "Hello world, this is fine.\nBye")
    }

    /// FIX (astra-848): with no END line the mask ran to the end of the text, over the rest of the document and the question.
    @Test func aKeyWithoutItsEndLineTakesOnlyItsOwnLines() {
        let ask = "\(Self.pemBegin)\n\(Self.pemBody)\n\(Self.pemBody)\nab==\n\nThe rest of the notes.\n```\n\nQuestion: is this safe?"
        #expect(SecretMask.mask(ask).text == "[secret-1]\n\nThe rest of the notes.\n```\n\nQuestion: is this safe?")
        // Two of them, each on its own.
        let two = "a b.\n\(Self.pemBegin)\n\(Self.pemBody)\nc d.\n\(Self.pemBegin)\nMIIEother0123456789abc\ne f."
        #expect(SecretMask.mask(two).text == "a b.\n[secret-1]\nc d.\n[secret-2]\ne f.")
    }

    /// GUARD: no part of the body goes out, however the key is written down.
    @Test func noLineOfACutKeyIsLeft() {
        let lines = ["MIIEowIBAAKCAQEAfakefakefakefakefake", "Zm9vYmFyYmF6cXV4Zm9vYmFyYmF6cXV4", "Qx7+Zk/9=="]
        let forms: [(String) -> String] = [{ $0 }, { "    " + $0 }, { "> " + $0 }, { "# " + $0 }, { "// " + $0 }, { "\"" + $0 + "\\n\" +" },
                                           { "12 | " + $0 }, { "7: " + $0 }, { $0 + "\r" }, { $0 + "  " }, { "+" + $0 }]
        for form in forms {
            let text = "Notes.\n" + form(Self.pemBegin) + "\n" + lines.map(form).joined(separator: "\n") + "\nThat was the key.\n"
            let masked = SecretMask.mask(text).text
            for l in lines { #expect(!masked.contains(l), "\(masked)") }
            #expect(masked.hasPrefix("Notes.") && masked.hasSuffix("[secret-1]" + (form("") == "\r" ? "\r" : "") + "\nThat was the key.\n"), "\(masked)")
        }
        let header = "\(Self.pemBegin)\nProc-Type: 4,ENCRYPTED\nDEK-Info: AES-128-CBC,0123ABCD\n\n\(Self.pemBody)\nQx7+Zk/9==\n"
        #expect(SecretMask.mask(header).text == "[secret-1]")
        let oneLine = "key = \"\(Self.pemBegin)\\n\(Self.pemBody)\\n\"\nnext line here."
        #expect(SecretMask.mask(oneLine).text == "key = \"[secret-1]\nnext line here.")
        #expect(SecretMask.mask("\(Self.pemBegin)\nMIIE owIB AAKC AQEA\nThat was it.").text == "[secret-1]\nThat was it.")
    }
}
