import AppKit
import CedricCore

/// CEDRIC_CHECK=tabwidths (Scripts/tools-check.sh): switching between tabs
/// keeps the window's frame, the folder sidebar at the left edge at its
/// width, and every pane inside the window. A table and a calendar with
/// their previews, a 3D model and a Markdown note, with the folder open.
/// Then a PDF beside the sidebar keeps its page.
@MainActor
extension DevChecks {
    static func tabWidthsCheck(_ app: AppDelegate) {
        let hikes = dir.appendingPathComponent("hikes", isDirectory: true)
        let csv = write("hikes/trails.csv", "Name,Miles,Climb,Level\n" + (1...14).map { "Trail \($0),\($0).5,\($0 * 90),Easy\n" }.joined())
        let ics = write("hikes/club.ics", "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//Club//EN\r\nX-WR-CALNAME:Club Hikes\r\n" + (1...14).map {
            "BEGIN:VEVENT\r\nUID:h\($0)@example.com\r\nDTSTAMP:20261201T090000Z\r\nDTSTART:202701\($0 + 10)T090000\r\nDTEND:202701\($0 + 10)T120000\r\nSUMMARY:Hike \($0)\r\nLOCATION:Gate\r\nEND:VEVENT\r\n"
        }.joined() + "END:VCALENDAR\r\n")
        let note = write("hikes/notes.md", "# Notes\n\n" + (1...40).map { "Line \($0) of the club's notes.\n\n" }.joined())
        let stl = hikes.appendingPathComponent("ridge.stl")
        try? sheetSTL(40).write(to: stl)
        let start = app.tabs.first
        var frame = NSRect.zero
        var windows: [(String, NSWindow)] = []
        var previews: [String: CGFloat] = [:]

        /// What a person sees after picking the tab.
        func look(_ name: String, _ when: String) {
            guard let w = windows.first(where: { $0.0 == name })?.1, let s = FolderSidebar.shared, let content = w.contentView else { expect(false, "\(name) is open"); return }
            w.layoutIfNeeded()
            let side = s.convert(s.bounds, to: nil)
            let split = s.superview as? NSSplitView
            let panes = (split?.arrangedSubviews ?? []).map { v in let f = v.convert(v.bounds, to: nil); return "\(Int(f.minX))–\(Int(f.maxX))" }
            print("check: note: \(name), \(when): window \(w.frame), content \(content.frame.size), split \(split.map { "\($0.convert($0.bounds, to: nil))" } ?? "-"), panes \(panes)")
            expect(w.frame == frame, "\(name), \(when): the window keeps its frame", "\(w.frame), was \(frame)")
            expect(s.window === w && abs(side.minX) < 1 && abs(side.width - s.width) < 1.5, "\(name), \(when): the sidebar is at the left edge, at its width",
                   "\(side), width \(s.width)")
            let right = (split?.arrangedSubviews ?? []).map { $0.convert($0.bounds, to: nil).maxX }.max() ?? 0
            expect(abs(right - w.frame.width) < 1.5, "\(name), \(when): the panes fill the window and end at its edge", "\(right) of \(w.frame.width)")
            guard when != "before its preview", let panes = split?.arrangedSubviews, panes.count == 3 else { return }
            if let was = previews[name] { expect(abs(panes[2].frame.width - was) < 1.5, "\(name), \(when): the preview keeps its width", "\(panes[2].frame.width), was \(was)") }
            previews[name] = panes[2].frame.width
        }
        /// By its tab, or by a click on its row in the sidebar.
        func pick(_ name: String, row: Bool = false) -> Step {
            { next in
                let url = ["table": csv, "calendar": ics, "note": note, "model": stl][name]!
                if row { app.openFromFolder(FolderNode(url: url, entry: FolderEntry(name: url.lastPathComponent, isDirectory: false))) }
                else { windows.first { $0.0 == name }?.1.makeKeyAndOrderFront(nil) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { MainActor.assumeIsolated { next() } }
            }
        }
        func preview(_ name: String) -> Step {
            { next in
                app.tabs.first { $0.window === windows.first(where: { $0.0 == name })?.1 }?.togglePreview()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { MainActor.assumeIsolated { next() } }
            }
        }
        var steps: [Step] = [
            sync {
                for (n, u) in [("table", csv), ("calendar", ics), ("note", note)] { if let w = app.open(u)?.window { windows.append((n, w)) } }
                _ = app.open(stl)
                if let w = app.viewerTab(for: stl)?.window { windows.append(("model", w)) }
                expect(windows.count == 4, "four tabs open", "\(windows.map(\.0))")
                start?.window?.close()
                app.openFolder(hikes)
                let tabbed = windows.first?.1.tabGroup?.windows.count ?? 0
                expect(tabbed == 4, "in one window", "\(tabbed)")
                let area = windows[0].1.screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1024, height: 768)
                frame = NSRect(x: area.minX, y: area.minY + 20, width: 1120, height: min(700, area.height - 40))
                (windows[0].1.tabGroup?.selectedWindow ?? windows[0].1).setFrame(frame, display: true)
            },
            until("the folder is listed") { FolderSidebar.shared?.root.isLoaded == true },
        ]
        for n in ["note", "table", "calendar"] { steps += [pick(n), sync { look(n, "before its preview") }, preview(n), sync { look(n, "with its preview") }] }
        for round in 1...2 {
            for n in ["note", "table", "model", "calendar", "model", "table"] { steps += [pick(n, row: round == 1), sync { look(n, round == 1 ? "from the sidebar" : "by its tab") }] }
        }
        steps += [pick("model"), snapshot("tabwidths-model.png"), pick("calendar"), snapshot("tabwidths-calendar.png")]
        // A PDF read beside the sidebar: its page stays through all of it.
        let manual = hikes.appendingPathComponent("manual.pdf")
        var pdf: PDFTabController?
        func onPage3(_ when: String) -> Step {
            sync {
                pdf?.window?.contentView?.layoutSubtreeIfNeeded()
                expect(pdf?.currentPageIndex == 2, "a PDF stays on page 3 \(when)", "\(pdf?.currentPageIndex ?? -1)")
            }
        }
        func beat(_ work: @escaping () -> Void) -> Step {
            { next in work(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { MainActor.assumeIsolated { next() } } }
        }
        steps += [
            beat {
                expect(makePDF(manual, pages: 5), "made a PDF")
                app.openFromFolder(FolderNode(url: manual, entry: FolderEntry(name: "manual.pdf", isDirectory: false)))
                pdf = app.pdfTab(for: manual)
                expect(FolderSidebar.shared?.window === pdf?.window && pdf != nil, "the sidebar is beside the PDF")
            },
            beat { pdf?.goToPage(2) }, onPage3("when asked for it"),
            pick("note"), beat { pdf?.window?.makeKeyAndOrderFront(nil) }, onPage3("after another tab"),
            pick("model"), beat { pdf?.window?.makeKeyAndOrderFront(nil) }, onPage3("after a 3D model"),
            beat { FolderSidebar.shared?.hide() }, onPage3("when the sidebar hides"),
            beat { pdf.map { FolderSidebar.shared?.show(in: $0) } }, onPage3("when the sidebar shows"),
            beat { windows.forEach { $0.1.close() } }, onPage3("when the tab bar goes"),
            beat { _ = app.open(note) }, beat { pdf?.window?.makeKeyAndOrderFront(nil) }, onPage3("when the tab bar comes back"),
        ]
        run(steps)
    }
}
