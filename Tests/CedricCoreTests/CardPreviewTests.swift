import Foundation
import Testing
@testable import CedricCore

/// The calendar (.ics) and contact card (.vcf) previews: reading the files,
/// working out repeating events, and the page made from them.
@Suite struct CardPreviewTests {
    static let denver = TimeZone(identifier: "America/Denver")!
    static let us = Locale(identifier: "en_US")

    static func ics(_ body: String) -> String {
        "BEGIN:VCALENDAR\r\nVERSION:2.0\r\n" + body.replacingOccurrences(of: "\n", with: "\r\n") + "\r\nEND:VCALENDAR\r\n"
    }
    static func event(_ body: String) -> String { ics("BEGIN:VEVENT\n" + body + "\nEND:VEVENT") }
    static func day(_ y: Int, _ m: Int, _ d: Int) -> Int { CivilDay.number(y, m, d) }
    /// The dates (yyyy-mm-dd) an .ics text falls on.
    static func dates(_ text: String, today: Int = day(2027, 1, 10), zone: TimeZone = denver) -> [String] {
        ICalendar.parse(text).expand(today: today, display: zone).occurrences.map {
            let d = CivilDay.date($0.day)
            return String(format: "%04d-%02d-%02d", d.year, d.month, d.day)
        }
    }
    static func page(_ text: String, language: Language = .calendar, now: String = "2027-01-10T12:00:00Z") -> String {
        CardPreview.body(text, language: language, now: ISO8601DateFormatter().date(from: now)!, timeZone: denver, locale: us, firstWeekday: 1)
    }

    // MARK: Opening

    @Test func icsAndVcfOpenWithAPreview() {
        for name in ["a.ics", "A.ICS", "a.ical"] { #expect(LanguageDetector.language(forFileName: name) == .calendar, "\(name)") }
        for name in ["a.vcf", "a.vcard"] { #expect(LanguageDetector.language(forFileName: name) == .contact, "\(name)") }
        #expect(LanguageDetector.sniff("BEGIN:VCALENDAR\r\nVERSION:2.0\r\n") == .calendar)
        #expect(LanguageDetector.sniff("begin:vcard\nversion:3.0\n") == .contact)
        for l in [Language.calendar, .contact] {
            #expect(l.hasPreview && l.hasCardPreview && !ContextBarSet.hasBar(l))
            #expect(!SpellScope.checks(language: l, fileName: nil), "names and codes aren't spell checked")
            // No JavaScript or Network switch: these pages never use either.
            #expect(PreviewBarItem.items(for: l, certificate: false) == [.refresh, .zoomOut, .zoomIn, .detach])
        }
        #expect(!Language.csv.hasCardPreview && !Language.markdown.hasCardPreview)
    }

    // MARK: Lines

    @Test func foldedLinesJoinAndEscapesUndo() {
        let cal = ICalendar.parse(Self.event("DTSTART:20270105T090000\nSUMMARY:Plan\\, re\n view\\; part 2\nDESCRIPTION:one\\ntwo\\\\n"))
        #expect(cal.events.first?.summary == "Plan, review; part 2")
        #expect(cal.events.first?.notes == "one\ntwo\\n")
    }

    /// A fold may cut a character's bytes in two (RFC 5545 3.1 folds by octet).
    @Test func foldInsideACharacterJoins() {
        var bytes = Array("BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\nSUMMARY:Caf".utf8)
        bytes += Array("é au lait".utf8)
        bytes += Array("\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n".utf8)
        #expect(ICalendar.parse(String(decoding: bytes, as: UTF8.self)).events.first?.summary == "Café au lait")
    }

    @Test func quotedParametersKeepColonsAndCommas() throws {
        let l = try #require(ContentLine.parse(#"ATTENDEE;CN="Lee, Ann: PhD";ROLE=REQ-PARTICIPANT:mailto:ann@example.com"#))
        #expect(l.name == "ATTENDEE" && l.param("CN") == "Lee, Ann: PhD" && l.value == "mailto:ann@example.com")
        #expect(ContentLine.parse("no colon here") == nil)
        #expect(ContentLine.parse(": nothing") == nil)
    }

    @Test func allLineBreakKindsRead() {
        let text = Self.event("DTSTART;VALUE=DATE:20270105\nSUMMARY:A")
        for b in ["\n", "\r", "\r\n"] {
            #expect(ICalendar.parse(text.replacingOccurrences(of: "\r\n", with: b)).events.first?.summary == "A")
        }
    }

    // MARK: Times

    @Test func civilDaysMatchFoundation() {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        for n in stride(from: -200_00, to: 60_000, by: 37) {
            let d = CivilDay.date(n), f = c.dateComponents([.year, .month, .day, .weekday], from: Date(timeIntervalSince1970: Double(n) * 86_400))
            #expect(d.year == f.year && d.month == f.month && d.day == f.day && CivilDay.weekday(n) + 1 == f.weekday)
            #expect(CivilDay.number(d.year, d.month, d.day) == n)
        }
    }

    @Test func timesMoveToTheReadersZone() {
        func start(_ line: String) -> (day: Int, minute: Int)? {
            ICalendar.parse(Self.event(line)).expand(today: Self.day(2027, 1, 10), display: Self.denver).occurrences.first
                .map { ($0.day, ($0.start - $0.day * 86_400) / 60) }
        }
        let utc = start("DTSTART:20270105T020000Z")
        #expect(utc?.day == Self.day(2027, 1, 4) && utc?.minute == 19 * 60)
        #expect(start("DTSTART;TZID=America/New_York:20270105T090000")?.minute == 7 * 60)
        // Outlook's names, and a vendor's prefix.
        #expect(start("DTSTART;TZID=Eastern Standard Time:20270705T090000")?.minute == 7 * 60)
        #expect(start("DTSTART;TZID=/mozilla.org/20070129_1/America/New_York:20270105T090000")?.minute == 7 * 60)
        // No zone: as written. An unknown one: as written, and the page says so.
        #expect(start("DTSTART:20270105T090000")?.minute == 9 * 60)
        #expect(start("DTSTART;TZID=Our Office:20270105T090000")?.minute == 9 * 60)
        #expect(Self.page(Self.event("DTSTART;TZID=Our Office:20270105T090000\nSUMMARY:X")).contains("Our Office"))
        // A date is that date everywhere.
        #expect(start("DTSTART;VALUE=DATE:20270105")?.day == Self.day(2027, 1, 5))
    }

    @Test func badDatesAreNotGuessed() {
        for s in ["20270230", "20271301", "2027010", "20270105T2500", "", "tomorrow"] { #expect(CalendarTime.parse(s, tzid: nil) == nil, "\(s)") }
        let cal = ICalendar.parse(Self.event("DTSTART:20270230\nSUMMARY:Bad"))
        #expect(cal.expand(today: 0, display: Self.denver).undated == [0])
        #expect(Self.page(Self.event("DTSTART:20270230\nSUMMARY:Bad")).contains("No Date"))
    }

    @Test func endsAreExclusive() {
        func last(_ s: String) -> Int? { ICalendar.parse(Self.event(s)).expand(today: 0, display: Self.denver).occurrences.first?.lastDay }
        #expect(last("DTSTART;VALUE=DATE:20270105\nDTEND;VALUE=DATE:20270108") == Self.day(2027, 1, 7))
        #expect(last("DTSTART;VALUE=DATE:20270105") == Self.day(2027, 1, 5))
        #expect(last("DTSTART:20270105T200000\nDTEND:20270106T000000") == Self.day(2027, 1, 5))
        #expect(last("DTSTART:20270105T200000\nDURATION:PT5H") == Self.day(2027, 1, 6))
        // An end before its start: no length, not a crash.
        #expect(last("DTSTART:20270105T200000\nDTEND:20260101T000000") == Self.day(2027, 1, 5))
        #expect(ICalendar.Event.seconds("P1DT2H30M") == 95_400 && ICalendar.Event.seconds("P2W") == 1_209_600 && ICalendar.Event.seconds("-PT5M") == nil)
    }

    // MARK: Repeating

    static func rule(_ rule: String, from start: String = "20270105T090000") -> [String] { dates(event("DTSTART:\(start)\nRRULE:\(rule)")) }

    @Test func commonRules() {
        #expect(Self.rule("FREQ=DAILY;COUNT=3") == ["2027-01-05", "2027-01-06", "2027-01-07"])
        #expect(Self.rule("FREQ=DAILY;INTERVAL=10;UNTIL=20270126") == ["2027-01-05", "2027-01-15", "2027-01-25"])
        #expect(Self.rule("FREQ=WEEKLY;BYDAY=TU,TH;COUNT=4") == ["2027-01-05", "2027-01-07", "2027-01-12", "2027-01-14"])
        #expect(Self.rule("FREQ=WEEKLY;INTERVAL=2;COUNT=3") == ["2027-01-05", "2027-01-19", "2027-02-02"])
        #expect(Self.rule("FREQ=MONTHLY;BYDAY=2TU;COUNT=3", from: "20270112T090000") == ["2027-01-12", "2027-02-09", "2027-03-09"])
        #expect(Self.rule("FREQ=MONTHLY;BYDAY=-1FR;COUNT=3", from: "20270129T090000") == ["2027-01-29", "2027-02-26", "2027-03-26"])
        #expect(Self.rule("FREQ=MONTHLY;BYMONTHDAY=-1;COUNT=3", from: "20270131T090000") == ["2027-01-31", "2027-02-28", "2027-03-31"])
        // The 31st: only the months that have one.
        #expect(Self.rule("FREQ=MONTHLY;COUNT=3", from: "20270131T090000") == ["2027-01-31", "2027-03-31", "2027-05-31"])
        // The last weekday of the month.
        #expect(Self.rule("FREQ=MONTHLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1;COUNT=2", from: "20270129T090000") == ["2027-01-29", "2027-02-26"])
        #expect(Self.rule("FREQ=YEARLY;COUNT=2", from: "20280229T090000") == ["2028-02-29", "2032-02-29"])
        // US Thanksgiving.
        #expect(Self.rule("FREQ=YEARLY;BYMONTH=11;BYDAY=4TH;COUNT=2", from: "20271125T090000") == ["2027-11-25", "2028-11-23"])
    }

    /// RFC 5545's own example of WKST changing the dates.
    @Test func weekStartMatters() {
        #expect(Self.rule("FREQ=WEEKLY;INTERVAL=2;COUNT=4;BYDAY=TU,SU;WKST=MO", from: "19970805T090000") == ["1997-08-05", "1997-08-10", "1997-08-19", "1997-08-24"])
        #expect(Self.rule("FREQ=WEEKLY;INTERVAL=2;COUNT=4;BYDAY=TU,SU;WKST=SU", from: "19970805T090000") == ["1997-08-05", "1997-08-17", "1997-08-19", "1997-08-31"])
    }

    /// UNTIL is a moment in UTC: 5 January 17:00 in Denver is already the 6th there.
    @Test func untilIsAMoment() {
        let s = "DTSTART;TZID=America/Denver:20270104T170000\nRRULE:FREQ=DAILY;UNTIL="
        #expect(Self.dates(Self.event(s + "20270106T000000Z")) == ["2027-01-04", "2027-01-05"])
        #expect(Self.dates(Self.event(s + "20270105T235959Z")) == ["2027-01-04"])
    }

    /// 9:00 in New York stays 9:00 there across the clock change.
    @Test func repeatsKeepTheirOwnClock() {
        let text = Self.event("DTSTART;TZID=America/New_York:20270312T090000\nRRULE:FREQ=DAILY;COUNT=4")
        let phoenix = TimeZone(identifier: "America/Phoenix")!
        let minutes = ICalendar.parse(text).expand(today: Self.day(2027, 3, 1), display: phoenix).occurrences.map { ($0.start - $0.day * 86_400) / 60 }
        #expect(minutes == [420, 420, 360, 360])
    }

    @Test func exceptionsMovesAndExtraDates() {
        let text = Self.ics("""
        BEGIN:VEVENT
        UID:s
        DTSTART:20270105T090000
        RRULE:FREQ=WEEKLY;COUNT=4
        EXDATE:20270112T090000
        RDATE:20270301T090000
        SUMMARY:Series
        END:VEVENT
        BEGIN:VEVENT
        UID:s
        RECURRENCE-ID:20270119T090000
        DTSTART:20270120T140000
        SUMMARY:Moved
        END:VEVENT
        """)
        #expect(Self.dates(text) == ["2027-01-05", "2027-01-20", "2027-01-26", "2027-03-01"])
        #expect(Self.page(text).contains("1 event "), "the moved date is part of its series, not another event")
    }

    /// An endless rule from years ago shows about a year from now, with a note.
    @Test func endlessRulesShowAYear() {
        let text = Self.event("DTSTART:20050103T090000\nRRULE:FREQ=WEEKLY\nSUMMARY:Standup")
        let d = Self.dates(text)
        #expect(d.first == "2026-12-14" && d.last == "2027-12-06" && d.count == 52)
        #expect(Self.page(text).contains("about a year"))
        // Over long ago: its last year, not nothing.
        let old = Self.dates(Self.event("DTSTART:19900101T090000\nRRULE:FREQ=DAILY;UNTIL=20100101"))
        #expect(old.last == "2010-01-01" && old.count == 367)
    }

    /// A series with no date in the year shown still shows, and says when it was or is next.
    @Test func aSeriesNeverVanishes() {
        // Over long ago, by count.
        let counted = Self.dates(Self.event("DTSTART:20000103T090000\nRRULE:FREQ=DAILY;COUNT=1000"))
        #expect(counted.last == "2002-09-28" && counted.count == 367)
        // Years apart: the last one and the next.
        #expect(Self.dates(Self.event("DTSTART;VALUE=DATE:20040229\nRRULE:FREQ=YEARLY")) == ["2024-02-29", "2028-02-29"])
        #expect(Self.dates(Self.event("DTSTART;VALUE=DATE:19950601\nRRULE:FREQ=YEARLY;INTERVAL=10")) == ["2025-06-01", "2035-06-01"])
    }

    /// The calendar's name may come after its events.
    @Test func aLateNameIsRead() {
        #expect(ICalendar.parse(Self.ics("BEGIN:VEVENT\nDTSTART:20270105T090000\nEND:VEVENT\nX-WR-CALNAME:Late")).name == "Late")
    }

    /// A rule Owlink can't work out shows its first date and says so, never made-up dates.
    @Test func unknownRulesSayso() {
        for r in ["FREQ=HOURLY", "FREQ=YEARLY;BYWEEKNO=20", "FREQ=WEEKLY;BYDAY=XX", "FREQ=WEEKLY;BYMONTHDAY=13", "FREQ=MONTHLY;INTERVAL=0", "nonsense"] {
            let text = Self.event("DTSTART:20270105T090000\nRRULE:\(r)")
            #expect(Self.dates(text) == ["2027-01-05"], "\(r)")
            #expect(Self.page(text).contains("only the first date is shown"), "\(r)")
        }
    }

    /// No file can hang the preview: rules that never match, and thousands of endless ones.
    @Test func hostileRulesStop() {
        let never = Self.event("DTSTART:20270105T090000\nRRULE:FREQ=YEARLY;BYMONTH=2;BYMONTHDAY=30")
        #expect(Self.dates(never) == ["2027-01-05"])
        let one = "BEGIN:VEVENT\nDTSTART:00010101T000000\nRRULE:FREQ=DAILY;COUNT=999999999;BYMONTH=2;BYMONTHDAY=30\nSUMMARY:x\nEND:VEVENT\n"
        let x = ICalendar.parse(Self.ics(String(repeating: one, count: 3_000))).expand(today: Self.day(2027, 1, 1), display: Self.denver)
        #expect(x.truncated)
        let many = Self.ics(String(repeating: "BEGIN:VEVENT\nDTSTART:20200101T090000\nRRULE:FREQ=DAILY\nEND:VEVENT\n", count: 6_000))
        let cal = ICalendar.parse(many)
        #expect(cal.events.count == ICalendar.maxEvents && cal.truncated)
        let y = cal.expand(today: Self.day(2027, 1, 1), display: Self.denver)
        #expect(y.truncated && y.occurrences.count == ICalendar.maxOccurrences)
    }

    // MARK: The calendar page

    @Test func pageShowsMonthsAndEvents() {
        let html = Self.page(Self.ics("""
        X-WR-CALNAME:Team <Ops>
        BEGIN:VEVENT
        DTSTART;TZID=America/Denver:20270112T090000
        DTEND;TZID=America/Denver:20270112T093000
        SUMMARY:Review & plan
        LOCATION:Room 4
        DESCRIPTION:Join https://example.com/j?a=1&b=2.
        ORGANIZER;CN=Ann Lee:mailto:ann@example.com
        END:VEVENT
        BEGIN:VEVENT
        DTSTART;VALUE=DATE:20270302
        SUMMARY:Holiday
        STATUS:CANCELLED
        END:VEVENT
        """))
        #expect(html.contains("<h1>Team &lt;Ops&gt;</h1>"))
        #expect(html.contains("<h2>January 2027</h2>") && html.contains("<h2>March 2027</h2>") && !html.contains("February 2027"))
        #expect(html.contains("Review &amp; plan") && html.contains("Room 4") && html.contains("Organizer: Ann Lee"))
        #expect(html.contains("Tue, Jan 12 · 9:00\u{202F}AM – 9:30\u{202F}AM"))
        // In a day's cell the title comes first, so a narrow cell cuts the time, not the name.
        #expect(html.contains(">Review &amp; plan 9:00\u{202F}AM</a>"))
        #expect(html.contains("<a href=\"https://example.com/j?a=1&amp;b=2\">"), "the period isn't part of the link")
        #expect(html.contains("Canceled") && html.contains("cal-off"))
        #expect(html.contains("Times are in America/Denver"))
        #expect(html.components(separatedBy: "cal-today").count == 2, "today is marked once")
    }

    /// The page opens at the first month with something still to come.
    @Test func pageOpensAtWhatIsNext() {
        let two = Self.ics("BEGIN:VEVENT\nDTSTART:20250105T090000\nEND:VEVENT\nBEGIN:VEVENT\nDTSTART:20270305T090000\nEND:VEVENT")
        #expect(Self.page(two).contains("id=\"cal-2027-03\"><a id=\"cal-upcoming\"></a>"))
        // Nothing to come: the top.
        #expect(Self.page(two, now: "2030-01-01T00:00:00Z").contains("<header class=\"cal-head\"><a id=\"cal-upcoming\"></a>"))
    }

    @Test func weekStartsWhereTheReaderSaysAndWeekdaysLineUp() {
        let text = Self.event("DTSTART:20270105T090000")
        let mon = CardPreview.body(text, language: .calendar, now: Date(timeIntervalSince1970: 0), timeZone: Self.denver, locale: Self.us, firstWeekday: 2)
        #expect(mon.contains("<tr><th scope=\"col\" abbr=\"Monday\">Mon</th>"))
        // 1 January 2027 is a Friday: four empty cells before it, five in a week from Sunday.
        let empty = "<td class=\"cal-out\"></td>"
        #expect(mon.contains("<tbody><tr>" + String(repeating: empty, count: 4) + "<td>"))
        #expect(Self.page(text).contains("<tbody><tr>" + String(repeating: empty, count: 5) + "<td>"))
    }

    @Test func cutShortAndEmptyFiles() {
        #expect(ICalendar.parse("BEGIN:VCALENDAR\nBEGIN:VEVENT\nDTSTART:20270105\nSUMMARY:Cut").events.first?.summary == "Cut")
        #expect(ICalendar.parse("BEGIN:VEVENT\nSUMMARY:A\nBEGIN:VEVENT\nSUMMARY:B\nEND:VEVENT").events.map(\.summary) == ["A", "B"])
        // An alarm's own text isn't the event's.
        let alarm = ICalendar.parse(Self.event("DESCRIPTION:Mine\nBEGIN:VALARM\nDESCRIPTION:Reminder\nEND:VALARM\nLOCATION:Here")).events.first
        #expect(alarm?.notes == "Mine" && alarm?.location == "Here")
        #expect(Self.page("").contains("No events found"))
        #expect(Self.page("", language: .contact).contains("No contacts found"))
    }

    // MARK: Contacts

    static let apple = """
    BEGIN:VCARD
    VERSION:3.0
    N:Lee;Ann;Q.;Dr.;
    FN:Dr. Ann Q. Lee
    ORG:Example\\, Inc.;Research
    TITLE:Lead
    item1.TEL;type=CELL;type=VOICE;type=pref:+1 555 0100
    TEL;type=WORK;type=FAX:+1 555 0101
    item2.EMAIL;type=INTERNET:ann@example.com
    item2.X-ABLabel:_$!<School>!$_
    ADR;type=HOME:;;1 Main St;Denver;CO;80202;USA
    BDAY;X-APPLE-OMIT-YEAR=1604:1604-04-12
    NOTE:Met at <b>WWDC</b>\\nSee https://example.com
    CATEGORIES:Friends,Work
    END:VCARD
    """

    @Test func readsAVersion3Card() throws {
        let c = try #require(VCard.parse(Self.apple).cards.first)
        #expect(c.name == "Dr. Ann Q. Lee" && c.organization == "Example, Inc., Research" && c.title == "Lead")
        #expect(c.fields.map(\.label) == ["Mobile", "Work Fax", "School", "Home", "Birthday"])
        #expect(c.fields[3].value == "1 Main St\nDenver, CO 80202\nUSA")
        #expect(c.categories == ["Friends", "Work"])
        #expect(VCard.date("1604-04-12", omitYear: "1604", locale: Self.us) == "April 12")
        #expect(VCard.date("19850412T000000Z", locale: Self.us) == "April 12, 1985")
        #expect(VCard.date("--0412", locale: Self.us) == "April 12")
        #expect(VCard.date("circa 1800", locale: Self.us) == "circa 1800")
    }

    /// Old phones' vCard 2.1: quoted-printable with soft breaks and a charset, bare types.
    @Test func readsAVersion21Card() throws {
        let c = try #require(VCard.parse("""
        BEGIN:VCARD
        VERSION:2.1
        N;CHARSET=ISO-8859-1;ENCODING=QUOTED-PRINTABLE:M=FCller;J=F6rg;;;
        TEL;WORK;CELL:555
        NOTE;ENCODING=QUOTED-PRINTABLE:first=0D=0Asec=
        ond=C3=A9
        END:VCARD
        """).cards.first)
        #expect(c.name == "Jörg Müller" && c.initials == "JM")
        #expect(c.fields.map(\.label) == ["Work Mobile"])
        #expect(c.notes == "first\nsecondé")
    }

    @Test func manyCardsAndNoEnd() {
        let r = VCard.parse("BEGIN:VCARD\nFN:A\nBEGIN:VCARD\nFN:B\nEND:VCARD\nBEGIN:VCARD\nORG:C Co\nX-ABShowAs:COMPANY")
        #expect(r.cards.map(\.displayName) == ["A", "B", "C Co"] && r.cards[2].initials == "C" && !r.truncated)
        #expect(VCard.parse(String(repeating: "BEGIN:VCARD\nFN:A\nEND:VCARD\n", count: 5), maxCards: 3).truncated)
        #expect(Self.page("BEGIN:VCARD\nFN:A\nEND:VCARD\nBEGIN:VCARD\nFN:B\nEND:VCARD", language: .contact).contains("2 contacts"))
    }

    /// A picture in the file is drawn only when its bytes are one; a linked picture is never fetched.
    @Test func photos() {
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + [UInt8](repeating: 0, count: 40)).base64EncodedString()
        func html(_ line: String) -> String { Self.page("BEGIN:VCARD\nFN:A\n\(line)\nEND:VCARD", language: .contact) }
        #expect(html("PHOTO;ENCODING=b;TYPE=PNG:\(png.prefix(20))\n  \(png.dropFirst(20))").contains("src=\"data:image/png;base64,\(png)\""))
        #expect(html("PHOTO:data:image/png;base64,\(png)").contains("data:image/png;base64,"))
        for bad in ["PHOTO;VALUE=uri:https://tracker.example/me.png", "PHOTO:https://tracker.example/me.png",
                    "PHOTO;ENCODING=b:\(Data("<svg onload=x()></svg>".utf8).base64EncodedString())",
                    "PHOTO;ENCODING=b:\"><script>x()</script>", "PHOTO:data:image/svg+xml;base64,\(png.prefix(8))"] {
            let h = html(bad)
            #expect(!h.contains("<img") && !h.contains("tracker.example") && !h.contains("<script"), "\(bad)")
        }
    }

    // MARK: Safety

    /// Nothing from the file reaches the page as markup, wherever it is.
    @Test func everythingIsEscaped() {
        let x = "\"><img src=x onerror=y()><script>z()</script>"
        let cal = Self.page(Self.ics("""
        X-WR-CALNAME:\(x)
        BEGIN:VEVENT
        UID:\(x)
        DTSTART;TZID="\(x.replacingOccurrences(of: "\"", with: ""))":20270112T090000
        SUMMARY:\(x)
        LOCATION:\(x)
        DESCRIPTION:https://example.com/\(x)
        URL:https://example.com/\(x)
        STATUS:\(x)
        ORGANIZER;CN=\(x.replacingOccurrences(of: "\"", with: "")):mailto:a
        ATTENDEE:\(x)
        CATEGORIES:\(x)
        RRULE:\(x)
        END:VEVENT
        """))
        let card = Self.page("""
        BEGIN:VCARD
        FN:\(x)
        NICKNAME:\(x)
        ORG:\(x)
        TITLE:\(x)
        TEL:\(x)
        EMAIL:\(x)
        ADR:\(x);\(x)
        URL:https://example.com/\(x)
        BDAY:\(x)
        NOTE:\(x)
        CATEGORIES:\(x)
        X-SOCIALPROFILE;X-SERVICE-TYPE=\(x.replacingOccurrences(of: "\"", with: "")):\(x)
        a.TEL:1
        a.X-ABLABEL:\(x)
        END:VCARD
        """, language: .contact)
        for h in [cal, card] {
            #expect(!h.contains("<script") && !h.contains("<img"))
            #expect(h.contains("&lt;script&gt;"))
        }
        // Only web and mail links, and a mail link holds an address alone.
        let links = Self.page("BEGIN:VCARD\nFN:A\nURL:javascript:x()\nEMAIL:a@b.c?bcc=d@e.f\nTEL:tel:+1555\nEND:VCARD", language: .contact)
        #expect(!links.contains("href="))
        #expect(Self.page("BEGIN:VCARD\nEMAIL:a@b.c\nEND:VCARD", language: .contact).contains("href=\"mailto:a@b.c\""))
    }

    /// Big files stay quick: 5,000 events and 5,000 contacts.
    @Test func bigFilesAreQuick() {
        let events = Self.ics((0..<5_000).map { "BEGIN:VEVENT\nUID:\($0)\nDTSTART:\(2020 + $0 % 10)\(String(format: "%02d%02d", $0 % 12 + 1, $0 % 28 + 1))T090000Z\nSUMMARY:Event \($0)\nDESCRIPTION:Some words about it\nEND:VEVENT" }.joined(separator: "\n"))
        let cards = String(repeating: Self.apple + "\n", count: 5_000)
        let t = Date()
        let a = Self.page(events), b = Self.page(cards, language: .contact)
        let s = Date().timeIntervalSince(t)
        #expect(a.contains("Event 4999") && b.contains("5,000 contacts"))
        #expect(s < 20, "\(s) s")
        print("card preview: 5,000 events and 5,000 contacts in \(s) s, \(a.utf8.count) and \(b.utf8.count) bytes")
    }
}
