import AppKit
import CedricCore

/// In-process check of the calendar (.ics) and contact card (.vcf)
/// previews, run by Scripts/tools-check.sh like the other DevChecks.
///
///   CEDRIC_CHECK=cardpreview
@MainActor
extension DevChecks {
    static func cardPreviewCheck(_ app: AppDelegate) {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMM"
        let month = f.string(from: Date())
        // The camp lasts to the month's end, so there is something to open at on any day.
        let nextMonth = f.string(from: Calendar.current.dateInterval(of: .month, for: Date())!.end)
        var ics = "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nX-WR-CALNAME:Field Trips\r\n"
        for m in 1...12 {
            ics += "BEGIN:VEVENT\r\nUID:old\(m)\r\nDTSTART:2024\(m < 10 ? "0" : "")\(m)05T090000\r\nSUMMARY:Old trip \(m)\r\nEND:VEVENT\r\n"
        }
        ics += "BEGIN:VEVENT\r\nUID:a\r\nDTSTART:\(month)03T093000\r\nDURATION:PT45M\r\nRRULE:FREQ=WEEKLY;COUNT=4\r\nSUMMARY:Owl count\r\nLOCATION:North barn\r\nDESCRIPTION:Bring a lamp.\\nMap: https://example.com/barn\r\nEND:VEVENT\r\n"
        ics += "BEGIN:VEVENT\r\nUID:b\r\nDTSTART;VALUE=DATE:\(month)10\r\nDTEND;VALUE=DATE:\(nextMonth)01\r\nSUMMARY:Camp <b>bold</b>\r\nEND:VEVENT\r\n"
        ics += "END:VCALENDAR\r\n"
        let vcf = "BEGIN:VCARD\r\nVERSION:3.0\r\nN:Barn;Olive;;;\r\nFN:Olive Barn\r\nORG:Night Watch\r\nTITLE:Lead counter\r\nTEL;TYPE=CELL:+1 555 0100\r\nEMAIL:olive@example.com\r\nADR;TYPE=HOME:;;1 Oak Lane;Denver;CO;80202;USA\r\nBDAY:1990-04-02\r\nNOTE:Works nights.\r\nPHOTO;VALUE=URI:https://example.com/olive.png\r\nEND:VCARD\r\n"
            + "BEGIN:VCARD\r\nVERSION:4.0\r\nFN:Sam Field\r\nTEL:+1 555 0101\r\nEND:VCARD\r\n"
        let cal = app.open(write("trips.ics", ics))!
        let cards = app.open(write("people.vcf", vcf))!
        // The other .vcf: genetic variants, a table and not contacts.
        let calls = app.open(write("calls.vcf", "##fileformat=VCFv4.2\n##source=owls\n#CHROM\tPOS\tREF\tALT\tINFO\nchr1\t8810\tA\tC\tDP=188\nchr1\t73082\tN\t.\t.\n"))!
        for t in [cal, cards, calls] { sized(t) }
        /// The page's scroll position, and where the opening month is in the view.
        let where_ = "[Math.round(scrollY), Math.round(document.getElementById('cal-upcoming').getBoundingClientRect().top)].join()"
        run([
            sync {
                focus(cal)
                expect(cal.doc.language == .calendar, "an .ics file opens as a calendar", cal.doc.language.rawValue)
                expect(!cal.previewVisible, "the text opens first")
                key("p", [.command, .option])
                expect(cal.previewVisible, "⌥⌘P shows the calendar")
                let items = cal.previewPane?.bar.state.items ?? []
                expect(items == [.refresh, .zoomOut, .zoomIn, .detach], "the bar has only what fits a calendar", "\(items)")
            },
            waitForPreview(cal, contains: "Field Trips", "the calendar renders"),
            { next in DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { next() } },
            { next in
                previewJS(cal, where_) { v in
                    let p = (v as? String ?? "").split(separator: ",").compactMap { Int($0) }
                    expect(p.count == 2 && p[0] > 200 && abs(p[1]) < 120, "it opens at this month, past the 2024 ones", "\(v ?? "nil")")
                    next()
                }
            },
            { next in
                previewJS(cal, "[document.querySelectorAll('.cal-list li').length, document.querySelectorAll('.cal-list b').length, document.querySelectorAll('.cal-today').length].join()") { v in
                    let p = (v as? String ?? "").split(separator: ",").compactMap { Int($0) }
                    expect(p.count == 3 && p[0] == 14, "every event is listed, a month's repeats as one entry", "\(v ?? "nil")")
                    expect(p.count == 3 && p[1] == 0, "markup in a title stays text", "\(v ?? "nil")")
                    expect(p.count == 3 && p[2] == 1, "today is marked", "\(v ?? "nil")")
                    next()
                }
            },
            snapshot("calendar-dark.png", window: cal.window),
            sync {
                expect(cal.text.replacingOccurrences(of: "\r\n", with: "\n") == ics.replacingOccurrences(of: "\r\n", with: "\n") && !cal.doc.isDirty,
                       "the text is untouched")
                // Live: rename an event in the text.
                let r = (cal.text as NSString).range(of: "Owl count")
                cal.textView.setSelectedRange(r)
                type("Bat count")
            },
            waitForPreview(cal, contains: "Bat count", "typing updates the calendar"),
            sync {
                cal.doc.markSaved()
                Settings.shared.themeOverride = .light
                NotificationCenter.default.post(name: .cedricAppearanceChanged, object: nil)
                cal.renderPreview()
            },
            { next in DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { next() } },
            { next in
                previewJS(cal, where_) { v in
                    let p = (v as? String ?? "").split(separator: ",").compactMap { Int($0) }
                    expect(p.count == 2 && p[0] > 200 && abs(p[1]) < 120, "a theme change stays at this month", "\(v ?? "nil")")
                    next()
                }
            },
            snapshot("calendar-light.png", window: cal.window),
            sync {
                key("p", [.command, .option, .shift])
                expect(cal.previewDetached, "the calendar detaches")
                expectDetachedInFront(cal, app, "cardpreview, ⇧⌥⌘P")
            },
            waitForPreview(cal, contains: "Bat count", "and still shows the events"),
            sync {
                key("p", [.command, .option, .shift])
                focus(cards)
                expect(cards.doc.language == .contact, "a .vcf file opens as contacts", cards.doc.language.rawValue)
                key("p", [.command, .option])
            },
            waitForPreview(cards, contains: "Olive Barn", "the contact cards render"),
            { next in
                previewJS(cards, "[document.querySelectorAll('article.vc').length, document.querySelectorAll('img').length, document.querySelectorAll('a[href^=\"mailto:\"]').length].join()") { v in
                    expect(v as? String == "2,0,1", "two cards, no linked photo loaded, a mail link", "\(v ?? "nil")")
                    next()
                }
            },
            snapshot("contacts-light.png", window: cards.window),
            sync {
                Settings.shared.themeOverride = .dark
                NotificationCenter.default.post(name: .cedricAppearanceChanged, object: nil)
                cards.renderPreview()
            },
            { next in DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { next() } },
            snapshot("contacts-dark.png", window: cards.window),
            sync {
                expect(!cards.doc.isDirty, "the contact text is untouched")
                focus(calls)
                expect(calls.doc.language == .csv, "a .vcf file of genetic variants opens as a table", calls.doc.language.rawValue)
                key("p", [.command, .option])
            },
            waitForGrid(calls, after: { 0 }, "the variants render in the grid"),
            sync {
                let g = calls.previewPane?.renderer as? CSVPreview
                expect(g?.table.tableColumns.map(\.title) == ["#CHROM", "POS", "REF", "ALT", "INFO"], "its header row is the grid's", "\(g?.table.tableColumns.map(\.title) ?? [])")
                expect(g?.table.numberOfRows == 2, "the ## lines aren't rows", "\(g?.table.numberOfRows ?? -1)")
                g?.selectField(row: 1, column: 1)
                let at = calls.textView.selectedRange().location
                expect((calls.text as NSString).substring(from: at).hasPrefix("73082"), "a cell leads to its place in the text", "\(at)")
            },
            snapshot("variants-dark.png", window: calls.window),
            sync {
                expect(!calls.doc.isDirty, "the variants' text is untouched")
                finish()
            },
        ])
    }
}
