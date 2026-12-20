import Foundation
import Testing
@testable import CedricCore

@Suite struct DailyWordsCalendarTests {
    /// A fixed instant on 2026-11-21 at `hour`:00 UTC. Built with a
    /// Gregorian calendar so the instant does not follow the system
    /// calendar's own year, month, and day numbers.
    private func utcInstant(hour: Int) -> Date {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        var parts = DateComponents()
        parts.calendar = utc
        parts.timeZone = utc.timeZone
        parts.year = 2026
        parts.month = 11
        parts.day = 21
        parts.hour = hour
        parts.minute = 0
        return utc.date(from: parts)!
    }

    /// Noon UTC on this instant is 2569-11-21 in the Buddhist calendar.
    /// The stored day stays the Gregorian date.
    @Test func dayStringIsGregorianInABuddhistCalendar_FIX() {
        var buddhist = Calendar(identifier: .buddhist)
        buddhist.timeZone = TimeZone(secondsFromGMT: 0)!
        #expect(DailyWords.dayString(for: utcInstant(hour: 12), calendar: buddhist) == "2026-11-21")
    }

    @Test func dayStringAgreesAcrossCalendarsForTheSameInstant_FIX() {
        let instant = utcInstant(hour: 12)
        let zone = TimeZone(secondsFromGMT: 0)!
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = zone
        var buddhist = Calendar(identifier: .buddhist)
        buddhist.timeZone = zone
        var japanese = Calendar(identifier: .japanese)
        japanese.timeZone = zone
        var hebrew = Calendar(identifier: .hebrew)
        hebrew.timeZone = zone
        let day = DailyWords.dayString(for: instant, calendar: gregorian)
        #expect(DailyWords.dayString(for: instant, calendar: buddhist) == day)
        #expect(DailyWords.dayString(for: instant, calendar: japanese) == day)
        #expect(DailyWords.dayString(for: instant, calendar: hebrew) == day)
        #expect(day == "2026-11-21")
    }

    /// 2026-11-21 02:00 UTC is still the 21st in Tokyo (Japan standard
    /// time, UTC+9) and already the 20th in Los Angeles (Pacific standard
    /// time, UTC−8; US daylight time ended on 1 November 2026).
    @Test func dayStringStillFollowsTheCalendarsTimeZone_GUARD() {
        let instant = utcInstant(hour: 2)
        var tokyo = Calendar(identifier: .gregorian)
        tokyo.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        var losAngeles = Calendar(identifier: .gregorian)
        losAngeles.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        #expect(DailyWords.dayString(for: instant, calendar: tokyo) == "2026-11-21")
        #expect(DailyWords.dayString(for: instant, calendar: losAngeles) == "2026-11-20")
    }
}
