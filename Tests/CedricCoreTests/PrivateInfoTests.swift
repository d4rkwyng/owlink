import Foundation
import Testing
@testable import CedricCore

/// Check for Private Info: what it finds, what it leaves alone, and that hiding changes nothing else.
/// Every number and address here is a published example or made up.
@Suite struct PrivateInfoTests {
    func found(_ text: String, _ language: Language = .plain) -> [String] {
        let ns = text as NSString
        return PrivateInfo.check(text, language: language)!.findings.map { "\($0.id.dropFirst(8)): \(ns.substring(with: $0.range!))" }
    }

    @Test func emails() {
        #expect(found("Write to priya.raman@example.com, or a+b@mail.example.co.uk.") == ["email: priya.raman@example.com", "email: a+b@mail.example.co.uk"])
        #expect(found("git clone git@github.com:owner/repo.git", .shell) == [])
        #expect(found("owl-idle@2x.png and react@18.2.0", .shell) == [])
    }

    @Test func cardsNeedAnIssuerAndACheckDigit() {
        #expect(found("Card 4111 1111 1111 1111 123, 12/27") == ["card: 4111 1111 1111 1111"])
        #expect(found("5555555555554444") == ["card: 5555555555554444"])
        #expect(found("3782-822463-10005") == ["card: 3782-822463-10005"])
        #expect(found("4111 1111 1111 1112") == [])
        #expect(found("id 1234567812345670 0000000000000000", .json) == [])
    }

    @Test func bankAccountsNeedTheirLengthAndChecksum() {
        #expect(found("IBAN GB82 WEST 1234 5698 7654 32 PAID", .sql) == ["bankAccount: GB82 WEST 1234 5698 7654 32"])
        #expect(found("DE89370400440532013000", .sql) == ["bankAccount: DE89370400440532013000"])
        #expect(found("DE89370400440532013001", .sql) == [])
    }

    @Test func socialSecurityNumbers() {
        #expect(found("SSN 078-05-1120") == ["socialSecurity: 078-05-1120"])
        #expect(found("ssn: 078051120", .yaml) == ["socialSecurity: 078051120"])
        #expect(found("078051120", .yaml) == [])
        #expect(found("000-12-3456 and 900-12-3456", .yaml) == [])
    }

    @Test func phonesAndAddresses() {
        #expect(found("Call (415) 555-0132 today.", .yaml) == ["phone: (415) 555-0132"])
        #expect(found("Build 555-0132 failed at 2026-12-26 16:11:03 on 192.168.100.200.", .yaml) == [])
        #expect(found("Ship to 1600 Example Avenue, Springfield, IL 62701", .yaml) == ["address: 1600 Example Avenue, Springfield, IL 62701"])
    }

    /// Apple's detector misses a number between commas with a date after it, and a tel: link.
    /// Chinese and Japanese put no space before a number.
    @Test func phonesNextToOtherScripts() {
        for number in ["(415) 555-0132", "415-555-0132", "+44 20 7946 0958"] {
            #expect(found("电话\(number)请打", .yaml) == ["phone: \(number)"])
            #expect(found("電話は\(number)です", .yaml) == ["phone: \(number)"])
        }
        #expect(found("partA415-555-0132", .yaml) == [])
        #expect(found("415-555-0132B", .yaml) == [])
    }

    @Test func phonesInTables() {
        #expect(found("7,(415) 555-0132,2026-12-26,note\n8,415-555-0132,2026-12-26,x\n", .yaml) == ["phone: (415) 555-0132", "phone: 415-555-0132"])
        #expect(found("tel:+14155550132", .yaml) == ["phone: +14155550132"])
        #expect(found("id;+44 20 7946 0958;x", .yaml) == ["phone: +44 20 7946 0958"])
        #expect(found("v123-456-78901, 2026.123.4567.8, a+12345678901234567", .yaml) == [])
    }

    @Test func hidingThousandsDoesNotTakeLong() {
        let text = String(repeating: "a@example.com\n", count: 40_000), ns = text as NSString
        let findings = PrivateInfo.check(text, language: .yaml)!.findings
        let start = ProcessInfo.processInfo.systemUptime
        #expect(OwlChecks.planSafeFixes(findings, in: ns).count == 40_000)
        #expect(ProcessInfo.processInfo.systemUptime - start < 5)
    }

    @Test func secretsWinOverTheEmailTheyLookLike() {
        let text = "https://deploy:hunter2xyz@db.example.com/x\npassword = \"tr0ub4dor&3\"\n"
        #expect(found(text, .ini) == ["secret: hunter2xyz", "secret: tr0ub4dor&3"])
    }

    @Test func theListDoesNotWriteOutSecretsAndNumbers() {
        let text = "4111 1111 1111 1111\nGB82 WEST 1234 5698 7654 32\n078-05-1120\napi_key = \"abcd1234efgh\"\n"
        let r = PrivateInfo.check(text, language: .ini)!
        #expect(r.findings.count == 4)
        for f in r.findings { #expect(!f.message.contains(f.expected!)) }
    }

    @Test func namesAreOnlyPossibleAndNotHiddenWithTheRest() {
        let text = "Patient John Okafor was seen on Monday. DOB unknown. Mail john@example.com."
        #expect(!PrivateInfo.check(text, language: .swift)!.findings.contains { $0.id == "private.name" })
        let r = PrivateInfo.check(text, language: .plain)!
        // The iOS test process has no app around it, and the system's name finder finds nothing there.
        guard PrivateInfo.findsNames else { #expect(r.namesMissing); return }
        #expect(!r.namesMissing)
        let name = r.findings.first { $0.id == "private.name" }
        #expect(name?.expected == "John Okafor")
        #expect(name?.canFix == true && name?.safeForAll == false)
        #expect(!r.findings.contains { $0.expected == "DOB" })
    }

    /// A list without names because the device can't find any says so.
    @Test func missingNamesAreSaid() {
        let r = PrivateInfo.check("Patient John Okafor, john@example.com", language: .plain, namesWork: { false })!
        #expect(r.findings.map(\.id) == ["private.email"] && r.namesMissing)
        #expect(r.summary.contains("couldn’t look for names"))
        #expect(!PrivateInfo.check("let a = 1", language: .swift, namesWork: { false })!.namesMissing)
    }

    @Test func hidingChangesNothingElse() {
        let text = "é👩‍👩‍👧 a@example.com\r\nCard 4111 1111 1111 1111.\nEnd\n"
        let r = PrivateInfo.check(text, language: .yaml)!
        let ns = text as NSString
        #expect(OwlChecks.applying(OwlChecks.planSafeFixes(r.findings, in: ns), to: ns) == "é👩‍👩‍👧 [email]\r\nCard [card number].\nEnd\n")
        let again = PrivateInfo.check("[email] [card number] [secret] password = \"[secret]\"", language: .yaml)!
        #expect(again.findings.isEmpty)
    }

    @Test func linesAreTheDocuments() {
        let r = PrivateInfo.check("one\n\na@example.com\nb@example.com c@example.com\nlast\n", language: .yaml)!
        #expect(r.findings.map(\.line) == [3, 4, 4])
        #expect(r.lastLine == 5 && r.whole)
    }

    /// The detectors get a long text in pieces; what lies across a cut is found once and whole.
    @Test func piecesLoseNothing() {
        let filler = String(repeating: "lorem ipsum ", count: 1364)   // a little under one piece, no line break
        for shift in stride(from: 0, to: 60, by: 7) {
            let text = filler + String(repeating: "x ", count: shift / 2) + "call (415) 555-0132 now " + filler
            #expect(found(text, .yaml) == ["phone: (415) 555-0132"], "shift \(shift)")
        }
        let ns = String(repeating: "👩‍👩‍👧", count: 20_000) as NSString
        let pieces = PrivateInfo.pieces(of: ns)
        #expect(pieces.first?.location == 0 && pieces.last.map(NSMaxRange) == ns.length)
        for (a, b) in zip(pieces, pieces.dropFirst()) { #expect(b.location <= NSMaxRange(a) && b.location > a.location) }
    }

    @Test func aLongTextIsCutAtALineAndSaysSo() {
        let r = PrivateInfo.check("a@example.com\nb@example.com\nc@example.com\n", language: .yaml, limit: 30)!
        #expect(r.findings.count == 2 && !r.whole && r.lastLine == 2)
        #expect(r.summary.contains("1–2"))
    }

    @Test func aCancelledCheckReportsNothing() {
        #expect(PrivateInfo.check("a@example.com", language: .plain, cancelled: { true }) == nil)
    }
}
