import Foundation

/// The previews of an .ics file (month grids, then each month's events),
/// a .vcf file (contact cards) and an .eml file (the email), as the body of the page the Markdown preview
/// uses: same palette, same policy, no JavaScript, nothing from the network.
/// Read-only, and made from a copy of the text off the main thread. All text
/// from the file is escaped here.
public enum CardPreview {
    /// UTF-16 units read; the rest of a longer file isn't shown (a note says so).
    public static let maxLength = 16_000_000
    /// An email's attachments are in its text: room for the 35 MB most mail servers allow at most.
    static let maxEmailLength = 50_000_000
    /// Months drawn, the ones around today first.
    static let maxMonths = 240
    /// Where a calendar opens: the first month with something still to come.
    public static let openingAnchor = "cal-upcoming"

    /// `encoding`: how the text's file was read (an email names its own character sets).
    public static func body(_ text: String, language: Language, encoding: TextEncoding = .utf8, now: Date = Date(), timeZone: TimeZone = .current,
                            locale: Locale = .current, firstWeekday: Int = Calendar.current.firstWeekday) -> String {
        let ns = text as NSString
        let limit = language == .email ? maxEmailLength : maxLength
        let cut = ns.length > limit
        let text = cut ? ns.substring(to: limit) : text
        if language == .email { return EmailPage(zone: timeZone, locale: locale).body(text, encoding: encoding, cut: cut) }
        return language == .contact ? contacts(text, cut: cut)
            : CalendarPage(ICalendar.parse(text), cut: cut, now: now, timeZone: timeZone, locale: locale, firstWeekday: firstWeekday).body
    }

    static func e(_ s: String) -> String { Markdown.escape(s) }

    /// Text with its line breaks, and its http(s) addresses as links (which ask before opening).
    static func rich(_ s: String) -> String {
        var out = "", rest = Substring(s)
        while let r = rest.range(of: #"https?://[^\s<>"]+"#, options: [.regularExpression, .caseInsensitive]) {
            var link = rest[r]
            while let c = link.last, ".,;:!?)]}'".contains(c), !(c == ")" && link.contains("(")) { link = link.dropLast() }
            out += e(String(rest[..<r.lowerBound])) + "<a href=\"\(e(String(link)))\">\(e(String(link)))</a>"
            rest = rest[link.endIndex...]
        }
        return (out + e(String(rest))).replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "<br>")
    }

    static func webLink(_ s: String) -> Bool {
        let l = s.lowercased()
        return l.hasPrefix("https://") || l.hasPrefix("http://")
    }

    static func note(_ s: String) -> String { "<p class=\"card-note\">\(e(s))</p>\n" }

    // MARK: Contacts

    static func contacts(_ text: String, cut: Bool = false) -> String {
        let (cards, truncated) = VCard.parse(text)
        guard !cards.isEmpty else { return note(String(localized: "No contacts found in this file.")) }
        var out = ""
        if truncated || cut { out += note(String(localized: "Showing the first \(cards.count.formatted()) contacts.")) }
        else if cards.count > 1 { out += note(String(localized: "\(cards.count.formatted()) contacts")) }
        for c in cards { out += card(c) }
        return out
    }

    private static func card(_ c: VCard) -> String {
        var s = "<article class=\"vc\"><header>"
        if let p = c.photo {
            s += "<img class=\"vc-photo\" alt=\"\" src=\"data:image/\(p.format);base64,\(p.base64)\">"
        } else {
            s += "<span class=\"vc-photo\" aria-hidden=\"true\">\(e(c.initials))</span>"
        }
        let name = c.displayName.isEmpty ? String(localized: "No Name") : c.displayName
        s += "<div><h2>\(e(name))</h2>"
        if !c.nickname.isEmpty, c.nickname != name { s += "<p>“\(e(c.nickname))”</p>" }
        let job = [c.title, c.organization == name ? "" : c.organization].filter { !$0.isEmpty }.joined(separator: " · ")
        if !job.isEmpty { s += "<p>\(e(job))</p>" }
        s += "</div></header>"
        if !c.fields.isEmpty {
            s += "<dl>"
            for f in c.fields {
                s += "<dt>\(e(f.label.isEmpty ? defaultLabel(f.kind) : f.label))</dt><dd>\(value(f))</dd>"
            }
            s += "</dl>"
        }
        if !c.notes.isEmpty { s += "<p class=\"vc-notes\">\(rich(c.notes))</p>" }
        if !c.categories.isEmpty { s += "<p>" + c.categories.map { "<span class=\"tag\">\(e($0))</span>" }.joined(separator: " ") + "</p>" }
        return s + "</article>\n"
    }

    private static func defaultLabel(_ k: VCard.Field.Kind) -> String {
        switch k {
        case .phone: return String(localized: "Phone")
        case .email: return String(localized: "Email")
        case .address: return String(localized: "Address")
        case .url: return String(localized: "Website")
        case .date: return String(localized: "Date")
        case .handle: return String(localized: "Profile")
        case .other: return String(localized: "Other")
        }
    }

    private static func value(_ f: VCard.Field) -> String {
        switch f.kind {
        case .email:
            // Only an address: `a@b?bcc=…` would fill in more than the card shows.
            guard f.value.range(of: #"^[^\s@?&<>"%]+@[^\s@?&<>"%]+$"#, options: .regularExpression) != nil else { return e(f.value) }
            return "<a href=\"mailto:\(e(f.value))\">\(e(f.value))</a>"
        default: return rich(f.value)
        }
    }

    // MARK: Styles

    /// Added to the preview page's own styles.
    public static func styles(_ p: EditorPalette) -> String {
        let line = PreviewHTML.hex(p.currentLine), dim = PreviewHTML.hex(p.color(for: .comment)), accent = PreviewHTML.hex(p.color(for: .link))
        return """
        .card-note { color: \(dim); font-size: .87em; margin: 0 0 1em; }
        .cal-head h1 { border: 0; margin: 0; padding: 0; }
        .cal-head p { color: \(dim); font-size: .87em; margin: .2em 0; }
        .cal-head nav { display: flex; flex-wrap: wrap; gap: .3em .9em; margin: .6em 0 0; font-size: .93em; }
        .cal-month h2 { border: 0; margin: 1.6em 0 .5em; padding: 0; }
        table.cal-grid { width: 100%; table-layout: fixed; border-collapse: collapse; }
        .cal-grid th { border: 0; padding: 2px 4px; font-size: .8em; font-weight: 500; color: \(dim); text-align: right; }
        .cal-grid td { height: 4.6em; padding: 3px; vertical-align: top; overflow: hidden; }
        .cal-grid td.cal-out { border-color: \(line); background: none; }
        .cal-day { display: block; text-align: right; font-size: .8em; line-height: 1.7; font-variant-numeric: tabular-nums; }
        .cal-today .cal-day b { display: inline-block; min-width: 1.7em; text-align: center; border-radius: 1em; background: \(accent); color: \(PreviewHTML.hex(p.background)); }
        a.cal-chip { display: block; margin: 1px 0; padding: 0 4px; border-radius: 3px; font-size: .75em; line-height: 1.55; color: inherit; text-decoration: none;
                     white-space: nowrap; overflow: hidden; text-overflow: ellipsis; background: color-mix(in srgb, \(accent) 20%, transparent); }
        a.cal-chip.cal-timed { background: none; box-shadow: inset 2px 0 \(accent); }
        .cal-more { display: block; padding: 0 4px; font-size: .72em; color: \(dim); }
        .cal-off { text-decoration: line-through; opacity: .65; }
        ul.cal-list { list-style: none; margin: .8em 0 0; padding: 0; }
        .cal-list > li { margin: 0; padding: .6em 0 .6em .8em; border-top: 1px solid \(line); overflow-wrap: anywhere; }
        .cal-list > li:first-child { border-top: 0; }
        .cal-when { font-size: .87em; color: \(dim); }
        .cal-title { font-weight: 600; }
        .cal-list details { font-size: .93em; margin-top: .2em; }
        .cal-list summary { cursor: pointer; color: \(accent); }
        .cal-list details p { margin: .4em 0; }
        body:has(> .vc) { display: grid; grid-template-columns: repeat(auto-fill, minmax(min(100%, 330px), 1fr)); gap: 14px; align-items: start; align-content: start; }
        body:has(> .vc) > .card-note { grid-column: 1 / -1; margin: 0; }
        .vc { border: 1px solid \(line); border-radius: 12px; padding: 16px; overflow-wrap: anywhere; }
        .vc header { display: flex; gap: 14px; align-items: center; }
        .vc h2 { border: 0; margin: 0; padding: 0; font-size: 1.25em; }
        .vc header p { margin: 0; color: \(dim); font-size: .93em; }
        .vc-photo { flex: none; width: 60px; height: 60px; border-radius: 50%; object-fit: cover; }
        span.vc-photo { display: flex; align-items: center; justify-content: center; font-size: 22px; font-weight: 500; color: \(accent);
                        background: color-mix(in srgb, \(accent) 18%, transparent); }
        .vc dl { display: grid; grid-template-columns: minmax(4.5em, max-content) 1fr; gap: .35em .9em; margin: 14px 0 0; }
        .vc dt { color: \(dim); font-size: .87em; line-height: 1.78; max-width: 9em; }
        .vc dd { margin: 0; }
        .vc-notes { margin: 12px 0 0; padding-top: 10px; border-top: 1px solid \(line); }
        @media (max-width: 520px) {
          body { padding-left: 14px; padding-right: 14px; }
          .cal-grid td { height: 2.9em; padding: 2px; text-align: center; }
          .cal-grid th, .cal-day { text-align: center; }
          a.cal-chip, a.cal-chip.cal-timed { display: inline-block; width: 6px; height: 6px; padding: 0; margin: 0 1px; border-radius: 50%; font-size: 0; line-height: 0;
                       vertical-align: top; box-shadow: none; background: \(accent); }
          .cal-more { display: none; }
        }

        """ + EmailPage.styles(line: line, dim: dim, accent: accent)
    }
}

/// The calendar page of an .ics file.
struct CalendarPage {
    let cal: ICalendar
    let cut: Bool
    let zone: TimeZone
    let locale: Locale
    /// 1 Sunday … 7 Saturday (Calendar.firstWeekday).
    let firstWeekday: Int
    let today: Int
    private let time = DateFormatter(), dayFull = DateFormatter(), dayShort = DateFormatter(), dayYear = DateFormatter(), monthName = DateFormatter()
    /// Events named in a day's cell before "+N more".
    static let chips = 3

    init(_ cal: ICalendar, cut: Bool, now: Date, timeZone: TimeZone, locale: Locale, firstWeekday: Int) {
        self.cal = cal
        self.cut = cut
        zone = timeZone
        self.locale = locale
        self.firstWeekday = firstWeekday
        let wall = now.timeIntervalSince1970 + Double(timeZone.secondsFromGMT(for: now))
        today = Int((wall / 86_400).rounded(.down))
        // Wall times are kept as if in UTC, so they are written as UTC.
        for f in [time, dayFull, dayShort, dayYear, monthName] {
            f.calendar = Calendar(identifier: .gregorian)
            f.locale = locale
            f.timeZone = TimeZone(identifier: "UTC")
        }
        time.dateStyle = .none
        time.timeStyle = .short
        dayFull.setLocalizedDateFormatFromTemplate("EEEMMMd")
        dayShort.setLocalizedDateFormatFromTemplate("MMMd")
        dayYear.setLocalizedDateFormatFromTemplate("yMMMd")
        monthName.setLocalizedDateFormatFromTemplate("yMMMM")
    }

    private func e(_ s: String) -> String { Markdown.escape(s) }
    private func string(_ f: DateFormatter, day: Int) -> String { f.string(from: Date(timeIntervalSince1970: Double(day) * 86_400)) }
    private func string(_ f: DateFormatter, wall: Int) -> String { f.string(from: Date(timeIntervalSince1970: Double(wall))) }
    private static func month(of day: Int) -> Int { let d = CivilDay.date(day); return d.year * 12 + d.month - 1 }
    private static func anchor(_ month: Int) -> String { String(format: "cal-%04d-%02d", month / 12, month % 12 + 1) }
    private func title(_ i: Int) -> String {
        let s = cal.events[i].summary
        return s.isEmpty ? String(localized: "Untitled") : s
    }

    var body: String {
        guard !cal.events.isEmpty else { return CardPreview.note(String(localized: "No events found in this file.")) }
        let x = cal.expand(today: today, display: zone)
        var months: [Int: [CalendarOccurrence]] = [:]
        for o in x.occurrences {
            // An event of many months is drawn in its first three.
            let first = Self.month(of: o.day)
            for m in first...max(first, min(Self.month(of: o.lastDay), first + 2)) { months[m, default: []].append(o) }
        }
        var keys = months.keys.sorted()
        let thisMonth = Self.month(of: today)
        let upcoming = x.occurrences.first { $0.lastDay >= today }.map { max(Self.month(of: $0.day), min(thisMonth, Self.month(of: $0.lastDay))) }
        var dropped = false
        if keys.count > CardPreview.maxMonths {
            // Most of the room for what is coming, the rest for what just was.
            let i = keys.firstIndex { $0 >= thisMonth } ?? keys.count
            let lo = max(0, min(i - CardPreview.maxMonths / 2, keys.count - CardPreview.maxMonths))
            keys = Array(keys[lo..<(lo + CardPreview.maxMonths)])
            dropped = true
        }
        let opening = upcoming.flatMap { u in keys.first { $0 >= u } }

        var out = "<header class=\"cal-head\">"
        if opening == nil || opening == keys.first { out += "<a id=\"\(CardPreview.openingAnchor)\"></a>" }
        out += "<h1>\(e(cal.name.isEmpty ? String(localized: "Calendar") : cal.name))</h1>"
        let n = cal.events.filter { $0.replaces == nil }.count
        let count = n == 1 ? String(localized: "1 event") : String(localized: "\(n.formatted()) events")
        out += "<p>\(e(count)) · \(e(String(localized: "Times are in \(zone.identifier.replacingOccurrences(of: "_", with: " "))")))</p>"
        if x.windowed { out += "<p>\(e(String(localized: "Events that keep repeating are shown for about a year.")))</p>" }
        if cal.truncated || cut || x.truncated || dropped { out += "<p>\(e(String(localized: "This file is too large to show in full. Some events are left out.")))</p>" }
        out += nav(keys, opening: opening)
        out += "</header>\n"

        for m in keys {
            out += section(m, months[m]!, marksOpening: m == opening && m != keys.first)
        }
        if !x.undated.isEmpty {
            out += "<section class=\"cal-month\"><h2>\(e(String(localized: "No Date")))</h2><ul class=\"cal-list\">"
            for i in x.undated { out += item(i, when: "", id: nil) }
            out += "</ul></section>\n"
        }
        return out
    }

    /// Links to the next month with events and to each year (or, within a year, each month).
    private func nav(_ keys: [Int], opening: Int?) -> String {
        guard keys.count > 2 else { return "" }
        func link(_ m: Int, _ s: String) -> String { "<a href=\"#\(Self.anchor(m))\">\(e(s))</a>" }
        var s = "<nav>"
        if let opening, opening != keys.first { s += link(opening, String(localized: "Upcoming")) }
        if keys.count <= 12 {
            for m in keys { s += link(m, string(monthName, day: CivilDay.number(m / 12, m % 12 + 1, 1))) }
        } else {
            var seen = Set<Int>()
            for m in keys where seen.insert(m / 12).inserted { s += link(m, String(m / 12)) }
        }
        return s + "</nav>"
    }

    private func section(_ m: Int, _ all: [CalendarOccurrence], marksOpening: Bool) -> String {
        let y = m / 12, mo = m % 12 + 1
        let first = CivilDay.number(y, mo, 1), len = CivilDay.daysInMonth(y, mo), name = string(monthName, day: first)
        var out = "<section class=\"cal-month\" id=\"\(Self.anchor(m))\">"
        if marksOpening { out += "<a id=\"\(CardPreview.openingAnchor)\"></a>" }
        out += "<h2>\(e(name))</h2><table class=\"cal-grid\" aria-label=\"\(e(name))\"><thead><tr>"
        let symbols = time.shortStandaloneWeekdaySymbols ?? [], full = time.standaloneWeekdaySymbols ?? []
        for i in 0..<7 {
            let w = (firstWeekday - 1 + i) % 7
            out += "<th scope=\"col\" abbr=\"\(e(full[w]))\">\(e(symbols[w]))</th>"
        }
        out += "</tr></thead><tbody>"

        // The month's list: one entry per event and time, however often it repeats.
        struct Key: Hashable { let event, from, to: Int }
        var groups: [(key: Key, days: [CalendarOccurrence])] = [], index: [Key: Int] = [:]
        var byDay: [Int: [(CalendarOccurrence, Int)]] = [:]
        for o in all {
            let k = Key(event: o.event, from: o.start - o.day * 86_400, to: o.end - o.start)
            let g = index[k] ?? groups.count
            if g == groups.count { index[k] = g; groups.append((k, [])) }
            groups[g].days.append(o)
            for d in max(first, o.day)...max(first, min(o.lastDay, first + len - 1)) { byDay[d, default: []].append((o, g)) }
        }

        var d = first - (CivilDay.weekday(first) - (firstWeekday - 1) + 7) % 7
        while d < first + len {
            out += "<tr>"
            for _ in 0..<7 {
                if d < first || d >= first + len {
                    out += "<td class=\"cal-out\"></td>"
                } else {
                    out += "<td\(d == today ? " class=\"cal-today\"" : "")><span class=\"cal-day\"><b>\(d - first + 1)</b></span>"
                    let here = byDay[d] ?? []
                    for (o, g) in here.prefix(here.count == Self.chips + 1 ? Self.chips + 1 : Self.chips) {
                        let ev = cal.events[o.event]
                        // The title first: a narrow cell cuts the end off.
                        let label = o.allDay || o.day != d ? title(o.event) : title(o.event) + " " + string(time, wall: o.start)
                        out += "<a class=\"cal-chip\(o.allDay ? "" : " cal-timed")\(ev.cancelled || ev.completed ? " cal-off" : "")\" href=\"#\(Self.anchor(m))-\(g)\" title=\"\(e(label))\">\(e(label))</a>"
                    }
                    if here.count > Self.chips + 1 {
                        out += "<span class=\"cal-more\">\(e(String(localized: "+\(here.count - Self.chips) more")))</span>"
                    }
                    out += "</td>"
                }
                d += 1
            }
            out += "</tr>"
        }
        out += "</tbody></table><ul class=\"cal-list\">"
        for (g, group) in groups.enumerated() {
            out += item(group.key.event, when: when(group.days), id: "\(Self.anchor(m))-\(g)")
        }
        return out + "</ul></section>\n"
    }

    /// "Tue, Jan 5 · 9:00 – 9:30 AM", or for several days "Jan 5, 12, 19".
    private func when(_ days: [CalendarOccurrence]) -> String {
        let o = days[0]
        let sameDay = o.lastDay == o.day
        if days.count == 1, !sameDay {
            // Over a new year, both ends say their year.
            // An end at midnight is on the day it begins, not the last one covered (hunt30-18).
            let endDay = o.allDay ? o.lastDay : Int((Double(o.end) / 86_400).rounded(.down))
            let f = CivilDay.date(o.day).year == CivilDay.date(endDay).year ? dayFull : dayYear
            let a = string(f, day: o.day), b = string(f, day: endDay)
            if o.allDay { return "\(a) – \(b)" }
            return "\(a), \(string(time, wall: o.start)) – \(b), \(string(time, wall: o.end))"
        }
        let dates = days.count == 1 ? string(dayFull, day: o.day) : days.map { string(dayShort, day: $0.day) }.joined(separator: ", ")
        if o.allDay { return "\(dates) · \(String(localized: "All day"))" }
        let from = string(time, wall: o.start)
        return "\(dates) · \(o.end > o.start ? "\(from) – \(string(time, wall: o.end))" : from)"
    }

    private func item(_ i: Int, when: String, id: String?) -> String {
        let ev = cal.events[i]
        var s = "<li\(id.map { " id=\"\($0)\"" } ?? "")>"
        if !when.isEmpty { s += "<div class=\"cal-when\">\(e(when))</div>" }
        let box = ev.isToDo ? (ev.completed ? "☑ " : "☐ ") : ""
        s += "<div class=\"cal-title\(ev.cancelled || ev.completed ? " cal-off" : "")\">\(box)\(e(title(i)))</div>"
        var facts: [String] = []
        if ev.cancelled { facts.append(String(localized: "Canceled")) }
        if ev.status == "TENTATIVE" { facts.append(String(localized: "Tentative")) }
        if !ev.unknownZone.isEmpty { facts.append(String(localized: "Time zone “\(ev.unknownZone)” isn’t known, so the time is as written")) }
        if !ev.ruleText.isEmpty, ev.replaces == nil { facts.append(repeats(ev)) }
        for f in facts { s += "<div class=\"cal-when\">\(e(f))</div>" }
        if !ev.location.isEmpty { s += "<div>\(CardPreview.rich(ev.location))</div>" }
        var more = ""
        if !ev.notes.isEmpty { more += "<p>\(CardPreview.rich(ev.notes))</p>" }
        if CardPreview.webLink(ev.url), !ev.notes.contains(ev.url), ev.location != ev.url { more += "<p>\(CardPreview.rich(ev.url))</p>" }
        if !ev.organizer.isEmpty { more += "<p>\(e(String(localized: "Organizer: \(ev.organizer)")))</p>" }
        if !ev.attendees.isEmpty { more += "<p>\(e(String(localized: "Invited: \(ev.attendees.joined(separator: ", "))")))</p>" }
        if !ev.categories.isEmpty { more += "<p>" + ev.categories.map { "<span class=\"tag\">\(e($0))</span>" }.joined(separator: " ") + "</p>" }
        if !more.isEmpty { s += "<details><summary>\(e(String(localized: "Details")))</summary>\(more)</details>" }
        return s + "</li>"
    }

    private func repeats(_ ev: ICalendar.Event) -> String {
        guard let r = ev.rule else { return String(localized: "Repeats in a way Owlink can’t work out, so only the first date is shown") }
        let n = r.interval
        var s: String
        switch r.frequency {
        case .daily: s = n == 1 ? String(localized: "Repeats daily") : String(localized: "Repeats every \(n) days")
        case .weekly: s = n == 1 ? String(localized: "Repeats weekly") : String(localized: "Repeats every \(n) weeks")
        case .monthly: s = n == 1 ? String(localized: "Repeats monthly") : String(localized: "Repeats every \(n) months")
        case .yearly: s = n == 1 ? String(localized: "Repeats yearly") : String(localized: "Repeats every \(n) years")
        }
        if let c = r.count { s += c == 1 ? String(localized: ", once") : String(localized: ", \(c) times") }
        if let u = r.until {
            let wall = u.wall(in: zone)
            s += String(localized: ", until \(string(dayYear, day: Int((Double(wall) / 86_400).rounded(.down))))")
        }
        return s
    }
}
