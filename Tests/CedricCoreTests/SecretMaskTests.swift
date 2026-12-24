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

    /// What can be in front of or after each line of a key, one or two of them at once.
    static let keyForms: [(name: String, line: @Sendable (String) -> String)] = {
        let one: [(String, @Sendable (String) -> String)] = [
            ("plain", { $0 }), ("indented", { "    " + $0 }), ("tab", { "\t" + $0 }), ("quoted", { "> " + $0 }), ("hash", { "# " + $0 }),
            ("slashes", { "// " + $0 }), ("star", { " * " + $0 }), ("string", { "\"" + $0 + "\\n\" +" }), ("JSON", { "\"" + $0 + "\"," }),
            ("numbered", { "12| " + $0 }), ("numbered, spaced", { "12 | " + $0 }), ("numbered, colon", { "7: " + $0 }), ("numbered, bare", { "12  " + $0 }),
            ("CR", { $0 + "\r" }), ("trailing spaces", { $0 + "  " }), ("added", { "+" + $0 }), ("removed", { "-" + $0 }), ("HTML", { "<p>" + $0 + "<br>" }),
            ("no-break space", { "\u{A0}" + $0 }),
        ]
        return one + one.flatMap { a in one.map { b in (a.0 + " + " + b.0, { @Sendable in a.1(b.1($0)) }) } }
    }()

    static let keyBody = ["MIIEowIBAAKCAQEAfakefakefakefakefakefakefakefakefakefakefakefake0",
                          "Zm9vYmFyYmF6cXV4Zm9vYmFyYmF6cXV4Zm9vYmFyYmF6cXV4Zm9vYmFyYmF6cXV4", "Qx7+Zk/9=="]
    /// The BEGIN line and what follows it, for a plain key, an encrypted one, and one with empty lines in it.
    static let keyLayouts: [[String]] = [
        [pemBegin] + keyBody,
        [pemBegin, "Proc-Type: 4,ENCRYPTED", "DEK-Info: AES-128-CBC,0123ABCD", ""] + keyBody,
        [pemBegin, "", keyBody[0], "", "", keyBody[1], "", keyBody[2]],
    ]

    /// GUARD: no line of the body goes out, however the key is written down, and the text after it is kept.
    @Test func noLineOfACutKeyIsLeft() {
        for form in Self.keyForms {
            for (n, layout) in Self.keyLayouts.enumerated() {
                let text = "Notes.\n" + (layout + [""]).map(form.line).joined(separator: "\n") + "\nThat was the key, I think.\n"
                let masked = SecretMask.mask(text).text
                for l in Self.keyBody + ["0123ABCD"] { #expect(!masked.contains(l), "\(form.name), \(n): \(masked)") }
                #expect(masked.hasPrefix("Notes.") && masked.contains("That was the key, I think."), "\(form.name), \(n): \(masked)")
                // Nothing after it: masked to the end.
                let end = SecretMask.mask(layout.map(form.line).joined(separator: "\n")).text
                for l in Self.keyBody { #expect(!end.contains(l), "\(form.name), \(n), at the end: \(end)") }
            }
        }
        let oneLine = "key = \"\(Self.pemBegin)\\n\(Self.pemBody)\\n\"\nnext line here."
        #expect(SecretMask.mask(oneLine).text == "key = \"[secret-1]\nnext line here.")
        #expect(SecretMask.mask("\(Self.pemBegin)\nMIIE owIB AAKC AQEA\nThat was it.").text == "[secret-1]\nThat was it.")
        // A line of something else in the middle of it.
        let broken = "\(Self.pemBegin)\n\(Self.keyBody[0])\n(page 2 of 3)\n\(Self.keyBody[1])\n\(Self.keyBody[2])\nThat was it."
        #expect(SecretMask.mask(broken).text == "[secret-1]\nThat was it.")
    }

    // MARK: Named secrets (astra-847)

    private static let word = "Xk29f" + "Pq7vLm"
    private static let jwt = "ey" + "JhbGciOiJIUzI1NiJ9." + "ey" + "JzdWIiOiIxMjM0NTY3ODkwIn0." + "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1g"

    /// FIX: a value that is a secret because of its name is not sent.
    @Test func namedSecretsAreMasked() {
        let v = Self.word
        for text in ["password = \(v)", "Password: \(v)", "DB_PASSWORD=\(v)", "DB_PASSWORD=correcthorse", "export API_KEY=\"\(v)\"", "\"api_key\": \"\(v)\",",
                     "{'client_secret': '\(v)'}", "secretKey: `\(v)`", "config[\"token\"] = \"\(v)\";", "auth-token=\(v)", "pwd := \"\(v)\"", ":password => '\(v)'",
                     "https://example.com/hook?token=\(v)", "\"password\": \"correcthorse\"", "passphrase: \"four words and 1\"",
                     "Authorization: Bearer \(v)\(v)", "curl -H 'Authorization: Basic \(v)==' x", "AccountName=me;AccountKey=\(v)\(v)==;EndpointSuffix=net",
                     "cookie \(Self.jwt) end", "password = Pa$$" + "w0rd*9"] {
            let m = SecretMask.mask(text), hidden = m.spans.map { (text as NSString).substring(with: $0.original) }
            #expect(!hidden.isEmpty, "\(text)")
            for s in [v, "correcthorse", "four words", Self.jwt, "w0rd"] { #expect(!m.text.contains(s), "\(m.text)") }
            // The placeholder stands for the same text, and masking again changes nothing.
            let session = SecretMask.Session()
            #expect(session.restore(session.mask(text)) == text)
            #expect(SecretMask.mask(m.text).text == m.text, "\(m.text)")
        }
        #expect(SecretMask.mask("\"api_key\": \"\(v)\",").text == "\"api_key\": \"[secret-1]\",")
        #expect(SecretMask.mask("token: \(v), next").text == "token: [secret-1], next")
        #expect(SecretMask.mask("AccountKey=\(v)\(v)==;x=1").text.hasPrefix("AccountKey=[secret-1]"))
    }

    /// GUARD: code and prose about passwords and tokens go out as they are.
    @Test func codeAndProseAboutSecretsAreLeft() {
        for text in ["let token = nextToken()", "password: String", "password: String?", "var apiKey: APIKey!", "token = tokens[index1]", "secret = os.environ['X1']", "password = config.password",
                     "Password: ", "The password: ask Anna.", "max_tokens: 4096", "token_type: bearer", "API_KEY=${API_KEY1}", "api_key: <your-key-1>", "password: \"changeme\"",
                     "\"password\": \"Enter your password\"", "TOKEN=$TOKEN", "pwd=/Users/anna/work1", "Bearer of bad news and more of it", "secret: ****", "key: value1",
                     "tokens: [1, 2, 3]", "password = getenv(\"DB_PASS1\")", "She kept the secret = her own."] {
            #expect(SecretMask.mask(text).text == text)
        }
    }

    /// GUARD: the rule on screen names what it named before, and a named key block is still hidden whole.
    @Test func theRuleIsUnchangedAndAKeyBlockStaysHidden() {
        #expect(!SecretMask.containsSecret("password = \(Self.word)"))
        #expect(RulesHintProvider.secret("password = \(Self.word)") == nil)
        let named = "private_key = \"\(Self.pemBegin)\n\(Self.pemBody)\n\(Self.pemEnd)\"\nnext line."
        let m = SecretMask.mask(named).text
        #expect(!m.contains(Self.pemBody) && m.hasSuffix("next line."), "\(m)")
        let oneLine = "private_key = \"\(Self.pemBegin)\\n\(Self.pemBody)\\n\(Self.pemEnd)\"\nnext line."
        #expect(!SecretMask.mask(oneLine).text.contains(Self.pemBody) && SecretMask.mask(oneLine).text.hasSuffix("next line."))
        let token = "token: \(Self.github)"
        #expect(SecretMask.mask(token).text == "token: [secret-1]")
    }

    @Test func aLongTextIsMaskedQuickly() {
        let line = "let password = makePassword(from: seed) // token, secret and api_key are words here: nothing else\n"
        let text = String(repeating: line, count: 4_000) + String(repeating: "a", count: 200_000)
        let start = Date()
        #expect(SecretMask.mask(text).text == text)
        #expect(Date().timeIntervalSince(start) < 5)
    }
}
