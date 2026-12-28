import AppKit
import CedricCore

/// In-process check of the email (.eml) preview, run by Scripts/tools-check.sh like the other DevChecks: the email
/// shows, nothing in it reaches a server on this Mac, even in a tab whose preview was allowed the network, and the
/// file stays as it was.
///
///   CEDRIC_CHECK=emailpreview
@MainActor
extension DevChecks {
    static func emailPreviewCheck(_ app: AppDelegate) {
        let server = CountingServer()
        guard server.start() else { expect(false, "a local server"); finish(); return }
        let u = "http://127.0.0.1:\(server.port)"
        let head = "From: Olive Barn <olive@example.com>\r\nTo: Sam Field <sam@example.com>\r\nSubject: =?utf-8?Q?Owl_count_=E2=80=93_January?=\r\nDate: Tue, 5 Jan 2027 09:30:00 -0700\r\nMIME-Version: 1.0\r\n"
        let picture = "iVBORw0KGgoAAAANSUhEUgAAAAoAAAAKCAIAAAACUFjqAAAAEklEQVR4nGP4z8CAB+GTG8HSALfKY52fTcuYAAAAAElFTkSuQmCC"
        let html = """
            <html><head><style>@import "\(u)/import"; body { background: url(\(u)/css) }</style><link rel="stylesheet" href="\(u)/link"><script src="\(u)/script"></script></head>
            <body background="\(u)/background" onload="fetch('\(u)/onload')"><table width="600" cellpadding="12" style="background-color: #24405e"><tr><td><h1 style="color: #ffffff">Owl count</h1></td></tr></table>
            <p>Seven owls in the <b>north barn</b>. <a href="https://example.com/barn">See the map</a></p><img src="cid:owl@barn" width="60" height="60" alt="An owl">
            <img src="\(u)/pixel" width="1" height="1"><img srcset="\(u)/srcset 2x"><iframe src="\(u)/frame"></iframe><p style="background: url('\(u)/style')">Bring a lamp.</p></body></html>
            """
        let mail = head + ("Content-Type: multipart/mixed; boundary=\"m\"\n\n--m\nContent-Type: multipart/alternative; boundary=\"a\"\n\n--a\nContent-Type: text/plain; charset=utf-8\n\n"
            + "Seven owls in the north barn.\nMap: https://example.com/barn\n\n> How many owls?\n\n--a\nContent-Type: multipart/related; boundary=\"r\"\n\n--r\nContent-Type: text/html; charset=utf-8\n\n\(html)\n"
            + "--r\nContent-Type: image/png; name=\"owl.png\"\nContent-ID: <owl@barn>\nContent-Transfer-Encoding: base64\n\n\(picture)\n--r--\n--a--\n--m\nContent-Type: application/pdf; name=\"count.pdf\"\n"
            + "Content-Disposition: attachment; filename=\"count.pdf\"\nContent-Transfer-Encoding: base64\n\nJVBERi0xLjQK\n--m--\n").replacingOccurrences(of: "\n", with: "\r\n")
        let url = write("owls.eml", mail)
        let before = try? Data(contentsOf: url)
        let tab = app.open(url)!
        let formatted = app.open(write("formatted.eml", head + "Content-Type: text/html; charset=utf-8\r\n\r\n" + html))!
        for t in [tab, formatted] { sized(t) }
        run([
            sync {
                focus(tab)
                expect(tab.doc.language == .email, "an .eml file opens as an email", tab.doc.language.rawValue)
                expect(!tab.previewVisible, "the text opens first")
                key("p", [.command, .option])
                expect(tab.previewVisible, "⌥⌘P shows the email")
                expect(tab.previewPane?.bar.state.items == [.refresh, .zoomOut, .zoomIn, .detach], "the bar has no Network or JavaScript switch")
            },
            waitForPreview(tab, contains: "Seven owls", "the email renders"),
            { next in
                previewJS(tab, "[document.querySelector('h1').innerText, document.querySelector('.eml-text').offsetHeight > 0, document.querySelector('.eml-both').open, document.querySelectorAll('.eml-files li').length].join('|')") { v in
                    expect(v as? String == "Owl count – January|true|false|1", "the subject, the plain text and the attachment", "\(v ?? "nil")")
                    next()
                }
            },
            snapshot("email-plain.png", window: tab.window),
            { next in
                previewJS(tab, "document.querySelector('.eml-both > summary').click(); [document.querySelector('.eml-text').offsetHeight > 0, document.querySelector('.eml-html').offsetHeight > 0, document.querySelector('.eml-html img').naturalWidth].join('|')") { v in
                    expect((v as? String)?.hasPrefix("false|true|") == true, "Show Formatted swaps the two", "\(v ?? "nil")")
                    next()
                }
            },
            { next in DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { next() } },
            { next in
                previewJS(tab, "document.querySelector('.eml-html img').naturalWidth") { v in
                    expect((v as? NSNumber)?.intValue == 10, "the picture inside the email shows", "\(v ?? "nil")")
                    next()
                }
            },
            snapshot("email-formatted.png", window: tab.window),
            sync {
                focus(formatted)
                key("p", [.command, .option])
                // As if the tab had been allowed both as a web page before.
                formatted.preview?.allowNetwork = true
                formatted.preview?.allowJavaScript = true
                formatted.renderPreview()
            },
            waitForPreview(formatted, contains: "north barn", "an email with only HTML shows it"),
            { next in DispatchQueue.main.asyncAfter(deadline: .now() + 3) { next() } },
            sync {
                let seen = server.seen
                expect(seen.connections == 0, "nothing in the emails reached the server", "\(seen.connections): \(seen.paths.sorted())")
            },
            // The same HTML as a web page with Network on: the server would have seen it.
            sync {
                let page = app.open(write("control.html", html))!
                sized(page)
                focus(page)
                if !page.previewVisible { page.togglePreview() }
                page.preview?.allowNetwork = true
                page.preview?.forceReload()
                page.renderPreview()
            },
            { next in DispatchQueue.main.asyncAfter(deadline: .now() + 4) { next() } },
            sync {
                expect(server.seen.paths.contains("/pixel"), "control: as a web page it does load", "\(server.seen.paths.sorted())")
                expect(!tab.doc.isDirty && !formatted.doc.isDirty, "the text is untouched")
                expect((try? Data(contentsOf: url)) == before, "and so is the file")
                finish()
            },
        ])
    }
}
