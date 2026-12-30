import Foundation

/// A day as a number (0 = 1 January 1970, Gregorian), with no time zone:
/// what a calendar grid counts in. Integer math only, so a repeating event
/// is cheap to work out.
enum CivilDay {
    static func number(_ y: Int, _ m: Int, _ d: Int) -> Int {
        let y = m <= 2 ? y - 1 : y
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + d - 1
        return era * 146_097 + yoe * 365 + yoe / 4 - yoe / 100 + doy - 719_468
    }

    static func date(_ n: Int) -> (year: Int, month: Int, day: Int) {
        let z = n + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let m = mp < 10 ? mp + 3 : mp - 9
        return (yoe + era * 400 + (m <= 2 ? 1 : 0), m, doy - (153 * mp + 2) / 5 + 1)
    }

    /// 0 Sunday … 6 Saturday.
    static func weekday(_ n: Int) -> Int { ((n + 4) % 7 + 7) % 7 }

    static func daysInMonth(_ y: Int, _ m: Int) -> Int {
        m == 2 ? (y % 4 == 0 && (y % 100 != 0 || y % 400 == 0) ? 29 : 28) : [4, 6, 9, 11].contains(m) ? 30 : 31
    }
}

/// A date or date-time as an .ics file writes it.
struct CalendarTime: Equatable, Sendable {
    enum Zone: Equatable, Sendable {
        /// `VALUE=DATE`: a whole day, the same day everywhere.
        case allDay
        /// No zone given (or one nobody knows): the time as written.
        case floating
        case zone(TimeZone)
    }
    var day: Int
    /// Seconds into the day.
    var seconds: Int
    var zone: Zone

    var isAllDay: Bool { zone == .allDay }

    /// The local wall time as seconds since 1970, as if it were UTC.
    var wall: Int { day * 86_400 + seconds }

    /// The same moment on the wall clock of `display`. All-day and floating times stay as written.
    func wall(in display: TimeZone) -> Int {
        guard case .zone(let tz) = zone else { return wall }
        if tz == display { return wall }
        let instant = self.instant(in: tz)
        return instant + display.secondsFromGMT(for: Date(timeIntervalSince1970: Double(instant)))
    }

    /// Seconds since 1970 of this wall time in `tz`.
    func instant(in tz: TimeZone) -> Int {
        let guess = wall - tz.secondsFromGMT(for: Date(timeIntervalSince1970: Double(wall)))
        return wall - tz.secondsFromGMT(for: Date(timeIntervalSince1970: Double(guess)))
    }

    /// `20270105`, `20270105T090000`, `20270105T170000Z`.
    static func parse(_ s: String, tzid: String?) -> CalendarTime? {
        let u = Array(s.trimmingCharacters(in: .whitespaces).utf8)
        func digits(_ r: Range<Int>) -> Int? {
            guard r.upperBound <= u.count else { return nil }
            var n = 0
            for b in u[r] { guard b >= 0x30, b <= 0x39 else { return nil }; n = n * 10 + Int(b - 0x30) }
            return n
        }
        guard let y = digits(0..<4), let m = digits(4..<6), let d = digits(6..<8), y >= 1, (1...12).contains(m),
              d >= 1, d <= CivilDay.daysInMonth(y, m) else { return nil }
        let day = CivilDay.number(y, m, d)
        if u.count == 8 { return CalendarTime(day: day, seconds: 0, zone: .allDay) }
        guard u.count >= 13, u[8] == 0x54 || u[8] == 0x74, let h = digits(9..<11), let min = digits(11..<13), h < 24, min < 60 else { return nil }
        let sec = Swift.min(59, digits(13..<15) ?? 0)
        let zone: Zone = u.last == 0x5A || u.last == 0x7A ? .zone(TimeZone(identifier: "UTC")!)
            : tzid.flatMap(CalendarZones.zone(for:)).map(Zone.zone) ?? .floating
        return CalendarTime(day: day, seconds: h * 3600 + min * 60 + sec, zone: zone)
    }
}

/// TZID names: IANA's, the same with a vendor's prefix, and Outlook's Windows names.
enum CalendarZones {
    static func zone(for id: String) -> TimeZone? {
        let id = id.trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
        if let w = windows[id] { return TimeZone(identifier: w) }
        if TimeZone.knownTimeZoneIdentifiers.contains(id) || ["UTC", "GMT", "Etc/UTC", "Etc/GMT"].contains(id) { return TimeZone(identifier: id) }
        // "/mozilla.org/20070129_1/Europe/Berlin", "/citadel.org/…/America/Argentina/Salta".
        let parts = id.split(separator: "/")
        for n in [3, 2] where parts.count > n {
            let tail = parts.suffix(n).joined(separator: "/")
            if TimeZone.knownTimeZoneIdentifiers.contains(tail) { return TimeZone(identifier: tail) }
        }
        // Older IANA names ("US/Eastern") the system still knows. Not abbreviations:
        // "EST" or "IST" could mean several places.
        return id.contains("/") && !id.hasPrefix("/") ? TimeZone(identifier: id) : nil
    }

    static let windows: [String: String] = [
        "Dateline Standard Time": "Etc/GMT+12", "Hawaiian Standard Time": "Pacific/Honolulu", "Alaskan Standard Time": "America/Anchorage",
        "Pacific Standard Time": "America/Los_Angeles", "US Mountain Standard Time": "America/Phoenix", "Mountain Standard Time": "America/Denver",
        "Central Standard Time": "America/Chicago", "Canada Central Standard Time": "America/Regina",
        "Central Standard Time (Mexico)": "America/Mexico_City", "Eastern Standard Time": "America/New_York",
        "US Eastern Standard Time": "America/Indiana/Indianapolis", "SA Pacific Standard Time": "America/Bogota",
        "Atlantic Standard Time": "America/Halifax", "Pacific SA Standard Time": "America/Santiago", "Newfoundland Standard Time": "America/St_Johns",
        "E. South America Standard Time": "America/Sao_Paulo", "Argentina Standard Time": "America/Buenos_Aires",
        "Azores Standard Time": "Atlantic/Azores", "GMT Standard Time": "Europe/London", "Greenwich Standard Time": "Atlantic/Reykjavik",
        "W. Europe Standard Time": "Europe/Berlin", "Central Europe Standard Time": "Europe/Budapest", "Romance Standard Time": "Europe/Paris",
        "Central European Standard Time": "Europe/Warsaw", "W. Central Africa Standard Time": "Africa/Lagos",
        "GTB Standard Time": "Europe/Bucharest", "E. Europe Standard Time": "Europe/Chisinau", "FLE Standard Time": "Europe/Kiev",
        "Egypt Standard Time": "Africa/Cairo", "South Africa Standard Time": "Africa/Johannesburg", "Israel Standard Time": "Asia/Jerusalem",
        "Turkey Standard Time": "Europe/Istanbul", "Russian Standard Time": "Europe/Moscow", "Arab Standard Time": "Asia/Riyadh",
        "E. Africa Standard Time": "Africa/Nairobi", "Iran Standard Time": "Asia/Tehran", "Arabian Standard Time": "Asia/Dubai",
        "Afghanistan Standard Time": "Asia/Kabul", "Pakistan Standard Time": "Asia/Karachi", "India Standard Time": "Asia/Kolkata",
        "Sri Lanka Standard Time": "Asia/Colombo", "Nepal Standard Time": "Asia/Kathmandu", "Bangladesh Standard Time": "Asia/Dhaka",
        "SE Asia Standard Time": "Asia/Bangkok", "China Standard Time": "Asia/Shanghai", "Singapore Standard Time": "Asia/Singapore",
        "Taipei Standard Time": "Asia/Taipei", "W. Australia Standard Time": "Australia/Perth", "Tokyo Standard Time": "Asia/Tokyo",
        "Korea Standard Time": "Asia/Seoul", "Cen. Australia Standard Time": "Australia/Adelaide", "AUS Central Standard Time": "Australia/Darwin",
        "E. Australia Standard Time": "Australia/Brisbane", "AUS Eastern Standard Time": "Australia/Sydney",
        "Tasmania Standard Time": "Australia/Hobart", "New Zealand Standard Time": "Pacific/Auckland",
    ]
}

/// RRULE: how an event repeats. Nil from `parse` for a part Owlink doesn't
/// work out (hourly rules, BYWEEKNO…): the view then shows the first date
/// and says so, rather than wrong dates.
struct RecurrenceRule: Equatable, Sendable {
    enum Frequency: String, Sendable { case daily = "DAILY", weekly = "WEEKLY", monthly = "MONTHLY", yearly = "YEARLY" }
    struct Day: Equatable, Sendable {
        /// `2` in `2TU`, `-1` in `-1FR`, 0 for every one.
        var ordinal: Int
        /// 0 Sunday … 6 Saturday.
        var weekday: Int
    }
    var frequency: Frequency
    var interval = 1
    var count: Int?
    var until: CalendarTime?
    var byDay: [Day] = []
    var byMonthDay: [Int] = []
    var byMonth: [Int] = []
    var bySetPos: [Int] = []
    var weekStart = 1

    static let weekdays = ["SU", "MO", "TU", "WE", "TH", "FR", "SA"]

    static func parse(_ s: String) -> RecurrenceRule? {
        var parts: [String: String] = [:]
        for p in s.uppercased().split(separator: ";") {
            guard let eq = p.firstIndex(of: "=") else { return nil }
            parts[p[..<eq].trimmingCharacters(in: .whitespaces)] = p[p.index(after: eq)...].trimmingCharacters(in: .whitespaces)
        }
        guard let f = parts.removeValue(forKey: "FREQ").flatMap(Frequency.init) else { return nil }
        var r = RecurrenceRule(frequency: f)
        func ints(_ v: String, _ range: ClosedRange<Int>) -> [Int]? {
            let n = v.split(separator: ",").map { Int($0) }
            guard !n.isEmpty, n.allSatisfy({ $0.map { $0 != 0 && range.contains($0) } ?? false }) else { return nil }
            return n.compactMap { $0 }
        }
        for (key, v) in parts {
            switch key {
            case "INTERVAL": guard let n = Int(v), n > 0, n < 100_000 else { return nil }; r.interval = n
            case "COUNT": guard let n = Int(v), n > 0 else { return nil }; r.count = n
            case "UNTIL": guard let t = CalendarTime.parse(v, tzid: nil) else { return nil }; r.until = t
            case "BYDAY":
                for d in v.split(separator: ",") {
                    guard let w = weekdays.firstIndex(of: String(d.suffix(2))) else { return nil }
                    let o = d.dropLast(2)
                    guard let n = o.isEmpty ? 0 : Int(o), abs(n) <= 53, o.isEmpty || n != 0 else { return nil }
                    // An ordinal only means something in a month or a year.
                    if n != 0, f == .daily || f == .weekly { return nil }
                    r.byDay.append(Day(ordinal: n, weekday: w))
                }
            case "BYMONTHDAY": guard f != .weekly, let n = ints(v, -31...31) else { return nil }; r.byMonthDay = n
            case "BYMONTH": guard let n = ints(v, 1...12) else { return nil }; r.byMonth = n
            case "BYSETPOS": guard let n = ints(v, -366...366) else { return nil }; r.bySetPos = n
            case "WKST": guard let w = weekdays.firstIndex(of: v) else { return nil }; r.weekStart = w
            default: return nil
            }
        }
        return r
    }

    /// The days the event falls on, from its start through `last`, in
    /// order. The start is always the first (and counts toward COUNT), as
    /// calendar apps do even when the rule doesn't match it. `from`: days
    /// before it may be left out (a rule without COUNT skips straight
    /// there). `budget`: periods left to look at, shared by a whole file,
    /// so no rule can hang the preview.
    func days(start: Int, untilDay: Int?, from: Int, through last: Int, budget: inout Int) -> [Int] {
        let last = min(last, untilDay ?? .max)
        guard start <= last else { return untilDay.map { $0 < start } == true && start >= from ? [start] : [] }
        var out: [Int] = start >= from ? [start] : []
        var n = 1
        if let count, count <= 1 { return out }
        let s = CivilDay.date(start)
        let week0 = start - (CivilDay.weekday(start) - weekStart + 7) % 7
        var k = 0
        if count == nil, from > start {
            // Skip the periods that end before `from`.
            switch frequency {
            case .daily: k = (from - start) / interval
            case .weekly: k = max(0, (from - week0) / 7 / interval)
            case .monthly:
                let f = CivilDay.date(from)
                k = max(0, ((f.year - s.year) * 12 + f.month - s.month) / interval)
            case .yearly: k = max(0, (CivilDay.date(from).year - s.year) / interval)
            }
        }
        while budget > 0 {
            budget -= 1
            var c: [Int]
            let first: Int
            switch frequency {
            case .daily:
                first = start + k * interval
                c = [first].filter { matches($0) }
            case .weekly:
                first = week0 + k * interval * 7
                c = byDay.isEmpty ? [first + start - week0] : byDay.map { first + ($0.weekday - weekStart + 7) % 7 }
                c = c.filter { byMonth.isEmpty || byMonth.contains(CivilDay.date($0).month) }
            case .monthly:
                let m = s.year * 12 + s.month - 1 + k * interval
                first = CivilDay.number(m / 12, m % 12 + 1, 1)
                c = byMonth.isEmpty || byMonth.contains(m % 12 + 1) ? month(m / 12, m % 12 + 1, startDay: s.day) : []
            case .yearly:
                let y = s.year + k * interval
                first = CivilDay.number(y, 1, 1)
                c = year(y, start: s)
            }
            if first > last { break }
            c = Array(Set(c)).sorted()
            if !bySetPos.isEmpty {
                let all = c
                c = Array(Set(bySetPos.compactMap { p in
                    let i = p > 0 ? p - 1 : all.count + p
                    return all.indices.contains(i) ? all[i] : nil
                })).sorted()
            }
            for d in c where d > start {
                if d > last { return out }
                n += 1
                if d >= from { out.append(d) }
                if let count, n >= count { return out }
            }
            k += 1
        }
        return out
    }

    /// DAILY's filters.
    private func matches(_ day: Int) -> Bool {
        let d = CivilDay.date(day)
        if !byMonth.isEmpty, !byMonth.contains(d.month) { return false }
        if !byMonthDay.isEmpty {
            let len = CivilDay.daysInMonth(d.year, d.month)
            guard byMonthDay.contains(where: { $0 > 0 ? $0 == d.day : len + $0 + 1 == d.day }) else { return false }
        }
        return byDay.isEmpty || byDay.contains { $0.weekday == CivilDay.weekday(day) }
    }

    private func month(_ y: Int, _ m: Int, startDay: Int) -> [Int] {
        let len = CivilDay.daysInMonth(y, m), first = CivilDay.number(y, m, 1)
        let dates = byMonthDay.map { $0 > 0 ? $0 : len + $0 + 1 }.filter { (1...len).contains($0) }.map { first + $0 - 1 }
        if byDay.isEmpty {
            if !byMonthDay.isEmpty { return dates }
            // The 31st in a 30-day month: no event that month.
            return startDay <= len ? [first + startDay - 1] : []
        }
        let days = weekdays(from: first, length: len)
        return byMonthDay.isEmpty ? days : days.filter(Set(dates).contains)
    }

    /// The BYDAY days in the `length` days from `first`.
    private func weekdays(from first: Int, length: Int) -> [Int] {
        byDay.flatMap { d -> [Int] in
            let a = first + (d.weekday - CivilDay.weekday(first) + 7) % 7
            let all = Array(stride(from: a, to: first + length, by: 7))
            if d.ordinal == 0 { return all }
            let i = d.ordinal > 0 ? d.ordinal - 1 : all.count + d.ordinal
            return all.indices.contains(i) ? [all[i]] : []
        }
    }

    private func year(_ y: Int, start s: (year: Int, month: Int, day: Int)) -> [Int] {
        if byMonth.isEmpty, byMonthDay.isEmpty, !byDay.isEmpty {
            let first = CivilDay.number(y, 1, 1)
            return weekdays(from: first, length: CivilDay.number(y + 1, 1, 1) - first)
        }
        let months = byMonth.isEmpty ? (byMonthDay.isEmpty ? [s.month] : Array(1...12)) : byMonth
        return months.flatMap { month(y, $0, startDay: s.day) }
    }
}

/// The events and to-dos of an .ics file.
struct ICalendar: Sendable {
    struct Event: Equatable, Sendable {
        var isToDo = false
        var uid = ""
        var summary = ""
        var start: CalendarTime?
        var end: CalendarTime?
        /// DURATION, in seconds, when there is no end.
        var duration: Int?
        var location = ""
        var notes = ""
        var url = ""
        var status = ""
        var organizer = ""
        var attendees: [String] = []
        var categories: [String] = []
        /// RRULE as written ("" for none), and as read (nil: a rule Owlink doesn't work out).
        var ruleText = ""
        var rule: RecurrenceRule?
        var extraDates: [CalendarTime] = []
        var excluded: [CalendarTime] = []
        /// RECURRENCE-ID: this is the changed copy of that one date.
        var replaces: CalendarTime?
        /// A TZID nobody knows, for a note beside the time.
        var unknownZone = ""

        var cancelled: Bool { status == "CANCELLED" }
        var completed: Bool { status == "COMPLETED" }
    }
    var name = ""
    var events: [Event] = []
    /// The file has more than `maxEvents`; the rest isn't read.
    var truncated = false

    static let maxEvents = 5_000
    /// Attendees and dates kept per event.
    static let maxList = 1_000

    static func parse(_ text: String, maxEvents: Int = Self.maxEvents) -> ICalendar {
        var cal = ICalendar(), stack: [String] = [], e = Event(), inside = false
        ContentLine.forEach(in: text) { l in
            switch l.name {
            case "BEGIN":
                let what = l.value.trimmingCharacters(in: .whitespaces).uppercased()
                if what == "VEVENT" || what == "VTODO" {
                    if cal.events.count >= maxEvents { cal.truncated = true; return false }
                    // An event with no END before the next one still shows.
                    if inside { cal.events.append(e) }
                    e = Event()
                    e.isToDo = what == "VTODO"
                    inside = true
                    stack.removeAll { $0 != "VCALENDAR" }
                }
                stack.append(what)
                return true
            case "END":
                let what = l.value.trimmingCharacters(in: .whitespaces).uppercased()
                if let i = stack.lastIndex(of: what) { stack.removeSubrange(i...) }
                if inside, what == "VEVENT" || what == "VTODO" { cal.events.append(e); inside = false }
                return true
            default: break
            }
            if inside {
                // Not an alarm's own DESCRIPTION or DURATION.
                if stack.last == "VEVENT" || stack.last == "VTODO" { e.read(l) }
            } else if l.name == "X-WR-CALNAME" || (l.name == "NAME" && cal.name.isEmpty), stack.last == "VCALENDAR" {
                cal.name = l.text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return true
        }
        // A file cut short: the event it stops in still shows.
        if inside, cal.events.count < maxEvents { cal.events.append(e) }
        return cal
    }
}

extension ICalendar.Event {
    fileprivate mutating func time(_ l: ContentLine, _ value: String) -> CalendarTime? {
        let t = CalendarTime.parse(value, tzid: l.param("TZID"))
        if t?.zone == .floating, let id = l.param("TZID") { unknownZone = id }
        return t
    }

    fileprivate mutating func read(_ l: ContentLine) {
        switch l.name {
        case "UID": uid = l.value
        case "SUMMARY": summary = l.text.trimmingCharacters(in: .whitespacesAndNewlines)
        case "DTSTART": start = time(l, l.value)
        case "DTEND", "DUE": end = time(l, l.value)
        case "DURATION": duration = Self.seconds(l.value)
        case "LOCATION": location = l.text.trimmingCharacters(in: .whitespacesAndNewlines)
        case "DESCRIPTION": notes = l.text.trimmingCharacters(in: .whitespacesAndNewlines)
        case "URL": url = l.value.trimmingCharacters(in: .whitespaces)
        case "STATUS": status = l.value.trimmingCharacters(in: .whitespaces).uppercased()
        case "ORGANIZER": organizer = Self.person(l)
        case "ATTENDEE": if attendees.count < ICalendar.maxList { attendees.append(Self.person(l)) }
        case "CATEGORIES": categories += l.parts(",").filter { !$0.isEmpty }
        case "RRULE":
            ruleText = l.value
            rule = RecurrenceRule.parse(l.value)
        case "RDATE", "EXDATE":
            for v in l.value.split(separator: ",") {
                // A period (start/end): its start.
                guard let t = time(l, String(v.prefix { $0 != "/" })) else { continue }
                if l.name == "RDATE" { if extraDates.count < ICalendar.maxList { extraDates.append(t) } }
                else if excluded.count < ICalendar.maxList { excluded.append(t) }
            }
        case "RECURRENCE-ID": replaces = time(l, l.value)
        default: break
        }
    }

    /// `CN` when given, else the address without `mailto:`.
    private static func person(_ l: ContentLine) -> String {
        if let cn = l.param("CN"), !cn.isEmpty { return cn }
        let v = l.value.trimmingCharacters(in: .whitespaces)
        return v.lowercased().hasPrefix("mailto:") ? String(v.dropFirst(7)) : v
    }

    /// `PT1H30M`, `P2D`, `P1W`.
    static func seconds(_ s: String) -> Int? {
        var n: Int?, total = 0, time = false
        for c in s.uppercased() {
            if let d = c.wholeNumberValue, c.isASCII {
                n = min((n ?? 0) * 10 + d, 100_000_000)
                continue
            }
            switch c {
            case "+", "P": continue
            case "-": return nil
            case "T": time = true; continue
            default: break
            }
            guard let v = n else { return nil }
            switch c {
            case "W": total += v * 604_800
            case "D": total += v * 86_400
            case "H" where time: total += v * 3600
            case "M" where time: total += v * 60
            case "S" where time: total += v
            default: return nil
            }
            n = nil
        }
        return total
    }
}

/// One date an event falls on, on the reader's clock.
struct CalendarOccurrence: Equatable, Sendable {
    var event: Int
    /// The first and last day it covers.
    var day: Int
    var lastDay: Int
    /// Wall seconds since 1970; equal for a moment (no length). All-day events count whole days.
    var start: Int
    var end: Int
    var allDay: Bool
}

extension ICalendar {
    struct Expansion: Sendable {
        var occurrences: [CalendarOccurrence] = []
        /// To-dos and events with no date.
        var undated: [Int] = []
        /// Some repeating event goes on past what is shown.
        var windowed = false
        var truncated = false
    }
    static let maxOccurrences = 20_000

    /// Every date to show, in order. A repeating event that ends and has
    /// at most 366 dates shows them all; any other shows from a month
    /// before `today` (or its start) for about a year.
    func expand(today: Int, display: TimeZone, maxOccurrences: Int = Self.maxOccurrences) -> Expansion {
        var out = Expansion()
        var budget = 400_000
        // Changed copies of one date: the series leaves that date out.
        var replaced: [String: [CalendarTime]] = [:]
        for e in events { if let r = e.replaces { replaced[e.uid, default: []].append(r) } }

        for (i, e) in events.enumerated() {
            guard let start = e.start ?? e.end else { out.undated.append(i); continue }
            let length = e.length(display: display)
            let allDay = start.isAllDay
            var starts = [start]
            if let rule = e.rule, e.replaces == nil {
                let untilDay: Int? = rule.until.map { u in
                    // UNTIL is a moment (UTC): the last day on the event's own clock.
                    guard case .zone = u.zone, case .zone(let tz) = start.zone else {
                        // Without a zone it is on the event's own clock already (hunt30-20).
                        return u.zone == .floating && !start.isAllDay && u.seconds < start.seconds ? u.day - 1 : u.day
                    }
                    let w = u.wall(in: tz)
                    let d = Int((Double(w) / 86_400).rounded(.down))
                    return w - d * 86_400 < start.seconds ? d - 1 : d
                }
                func days(from: Int, through: Int) -> [Int] {
                    rule.days(start: start.day, untilDay: untilDay, from: from, through: through, budget: &budget)
                }
                var picked: [Int]?
                if rule.count.map({ $0 <= 366 }) == true || untilDay.map({ $0 - start.day <= 366 * 10 }) == true {
                    // (A century on at most: a rule may match no day at all.)
                    let all = days(from: start.day, through: start.day + 36_600)
                    if all.count <= 366 { picked = all }
                }
                if picked == nil {
                    let from = max(start.day, today - 31), through = from + 366
                    picked = days(from: from, through: through)
                    if picked?.isEmpty == true {
                        // Nothing in that year: a long series that is over (its last
                        // year), or one that skips years (29 February). Never nothing.
                        let end = min(untilDay ?? .max, start.day + 36_600)
                        let all = untilDay.map { $0 < from } == true ? days(from: max(start.day, end - 366), through: end)
                            : days(from: start.day, through: end)
                        let past = all.filter { $0 < from }
                        picked = past.filter { $0 >= (past.last ?? 0) - 366 } + all.filter { $0 > through }.prefix(1)
                        if picked?.isEmpty == true { picked = [start.day] }
                    }
                    out.windowed = true
                }
                starts = (picked ?? []).map { CalendarTime(day: $0, seconds: start.seconds, zone: start.zone) }
            }
            if e.replaces == nil { for t in e.extraDates where !starts.contains(t) { starts.append(t) } }
            let skip = e.excluded + (e.replaces == nil && !e.uid.isEmpty ? replaced[e.uid] ?? [] : [])
            // Compared as moments; a date alone leaves out that whole day.
            let skipDays = Set(skip.filter(\.isAllDay).map(\.day))
            let skipWalls = Set(skip.filter { !$0.isAllDay }.map { $0.wall(in: display) })
            for t in starts {
                let w = t.wall(in: display)
                if skipDays.contains(t.day) || (!allDay && skipWalls.contains(w)) { continue }
                if out.occurrences.count >= maxOccurrences { out.truncated = true; break }
                let end = w + length
                let day = Int((Double(w) / 86_400).rounded(.down))
                // The end is exclusive: an event to midnight doesn't touch the next day.
                let last = max(day, Int((Double(end - 1) / 86_400).rounded(.down)))
                out.occurrences.append(CalendarOccurrence(event: i, day: day, lastDay: last, start: w, end: end, allDay: allDay))
            }
            if out.truncated { break }
        }
        if budget <= 0 { out.truncated = true }
        out.occurrences.sort {
            ($0.day, $0.allDay ? 0 : 1, $0.start, $0.event) < ($1.day, $1.allDay ? 0 : 1, $1.start, $1.event)
        }
        return out
    }
}

extension ICalendar.Event {
    /// Seconds from start to end (never negative; whole days for an all-day event).
    func length(display: TimeZone) -> Int {
        guard let start else { return end?.isAllDay == true ? 86_400 : 0 }
        // A to-do's DUE date is a day it is due on, not an exclusive end.
        var n = end.map { $0.wall(in: display) - start.wall(in: display) + (isToDo && $0.isAllDay ? 86_400 : 0) } ?? duration ?? 0
        if start.isAllDay { n = max(86_400, n / 86_400 * 86_400) }
        return min(max(0, n), 86_400 * 36_600)
    }
}
