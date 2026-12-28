import Foundation
import UniformTypeIdentifiers

/// The preview of an email: who, when and what, the message, and its attachments' names. Plain text comes first when
/// the message has it; its formatted version is one click away (`<details>`, so without any script).
struct EmailPage {
    let zone: TimeZone
    let locale: Locale
    /// Names listed in one From, To or Cc line.
    static let maxPeople = 100
    /// UTF-16 units of one plain text drawn.
    static let maxPlain = 2_000_000

    private func e(_ s: String) -> String { Markdown.escape(s) }

    func body(_ text: String, encoding: TextEncoding, cut: Bool) -> String {
        let m = EmailMessage.parse(text, encoding: encoding)
        guard !m.headers.isEmpty else { return CardPreview.note(String(localized: "No email found in this file.")) }
        return (cut ? tooLarge : "") + message(m)
    }

    private var tooLarge: String { CardPreview.note(String(localized: "This email is too large to show in full. Some of it is left out.")) }

    private func message(_ m: EmailMessage) -> String {
        let subject = m.header("Subject") ?? ""
        var s = "<header class=\"eml-head\"><h1>\(e(subject.isEmpty ? String(localized: "No Subject") : subject))</h1><dl>"
        func row(_ label: String, _ html: String) { if !html.isEmpty { s += "<dt>\(e(label))</dt><dd>\(html)</dd>" } }
        let from = people(m, "From")
        row(String(localized: "From"), from)
        let reply = people(m, "Reply-To")
        if reply != from { row(String(localized: "Reply to"), reply) }
        row(String(localized: "To"), people(m, "To"))
        row(String(localized: "Cc"), people(m, "Cc"))
        row(String(localized: "Bcc"), people(m, "Bcc"))
        if let d = m.header("Date") { row(String(localized: "Date"), e(Self.date(d).map(string) ?? d)) }
        s += "</dl><details class=\"eml-all\"><summary>\(e(String(localized: "All Headers")))</summary><dl>"
        for h in m.headers { s += "<dt>\(e(h.name))</dt><dd>\(e(h.value))</dd>" }
        s += "</dl></details></header>\n"

        var content = "", blocked = 0, shown = Set<String>(), truncated = m.truncated
        for b in m.blocks {
            var html = ""
            for h in b.html {
                let r = MailHTML.clean(h, pictures: m.pictures)
                html += r.html
                blocked += r.blocked
                shown.formUnion(r.shown)
                truncated = truncated || r.truncated
            }
            let boxed = html.isEmpty ? "" : "<article class=\"eml-html\">\(html)</article>"
            guard let p = b.plain else { content += boxed + "\n"; continue }
            truncated = truncated || p.utf16.count > Self.maxPlain
            let plain = "<div class=\"eml-text\">\(Self.plain(p))</div>\n"
            content += boxed.isEmpty ? plain
                : "<details class=\"eml-both\"><summary><span>\(e(String(localized: "Show Formatted")))</span><span>\(e(String(localized: "Show Plain Text")))</span></summary>\(boxed)</details>\(plain)"
        }
        if truncated { s += tooLarge }
        if m.encrypted { s += CardPreview.note(String(localized: "This email is encrypted or sealed, so Owlink can’t show its text.")) }
        for c in m.unknownCharsets { s += CardPreview.note(String(localized: "Owlink doesn’t know the character set “\(c)”. The text is shown as Latin-1, so some characters may be wrong.")) }
        if blocked > 0 { s += CardPreview.note(blocked == 1 ? String(localized: "1 image from the internet isn’t loaded.") : String(localized: "\(blocked.formatted()) images from the internet aren’t loaded.")) }
        if content.isEmpty, !m.encrypted, m.nested.isEmpty { s += CardPreview.note(String(localized: "This email has no text.")) }
        s += content
        // A picture the message shows isn't listed too.
        s += attachments(m.attachments.filter { $0.contentID.isEmpty || !shown.contains($0.contentID) })
        for n in m.nested {
            let title = n.header("Subject") ?? ""
            s += "<details class=\"eml-nested\"><summary>\(e(title.isEmpty ? String(localized: "Attached email") : String(localized: "Attached email: \(title)")))</summary>\(message(n))</details>\n"
        }
        return s
    }

    private func people(_ m: EmailMessage, _ name: String) -> String {
        let all = m.headers.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }.flatMap { MailText.addresses($0.raw) }
        var s = all.prefix(Self.maxPeople).map { a in
            // The address always shows: a name can say anything.
            a.name.isEmpty || a.name == a.address ? e(a.address) : a.address.isEmpty ? e(a.name) : "\(e(a.name)) <span class=\"eml-addr\">&lt;\(e(a.address))&gt;</span>"
        }.joined(separator: ", ")
        if all.count > Self.maxPeople { s += " " + e(String(localized: "and \((all.count - Self.maxPeople).formatted()) more")) }
        return s
    }

    private func attachments(_ files: [EmailMessage.Attachment]) -> String {
        guard !files.isEmpty else { return "" }
        let n = files.count
        var s = "<section class=\"eml-files\"><h2>\(e(n == 1 ? String(localized: "1 Attachment") : String(localized: "\(n.formatted()) Attachments")))</h2><ul>"
        for a in files {
            let kind = UTType(mimeType: a.type)?.localizedDescription ?? a.type
            s += "<li><b>\(e(a.name.isEmpty ? String(localized: "Unnamed") : a.name))</b> <span>\(e(kind)) · \(e(Int64(a.size).formatted(.byteCount(style: .file, spellsOutZero: false).locale(locale))))</span></li>"
        }
        return s + "</ul></section>\n"
    }

    // MARK: Plain text

    private nonisolated(unsafe) static let address = try! NSRegularExpression(pattern: #"https?://[^\s<>"]+"#, options: .caseInsensitive)

    /// The text with its web addresses as links, and quoted lines (">") dimmed.
    static func plain(_ text: String) -> String {
        var ns = text as NSString
        if ns.length > maxPlain { ns = ns.substring(to: ns.rangeOfComposedCharacterSequence(at: maxPlain).location) as NSString }
        var linked = "", last = 0
        for m in address.matches(in: ns as String, range: NSRange(location: 0, length: ns.length)) {
            var link = Substring(ns.substring(with: m.range))
            while let c = link.last, ".,;:!?)]}'".contains(c), !(c == ")" && link.contains("(")) { link = link.dropLast() }
            linked += Markdown.escape(ns.substring(with: NSRange(location: last, length: m.range.location - last)))
            linked += "<a href=\"\(Markdown.escape(String(link)))\">\(Markdown.escape(String(link)))</a>"
            last = m.range.location + link.utf16.count
        }
        linked += Markdown.escape(ns.substring(from: last))
        var out = "", quoted = false
        for line in linked.split(separator: "\n", omittingEmptySubsequences: false) {
            let q = line.hasPrefix("&gt;")
            if q != quoted { out += q ? "<span class=\"eml-quote\">" : "</span>"; quoted = q }
            out += line + "\n"
        }
        while out.last?.isWhitespace == true { out.removeLast() }
        return out + (quoted ? "</span>" : "")
    }

    // MARK: Date

    /// "Tue, 5 Jan 2027 09:30:00 -0700 (MST)"
    static func date(_ s: String) -> Date? {
        var s = s
        if let paren = s.firstIndex(of: "(") { s = String(s[..<paren]) }
        if let comma = s.firstIndex(of: ",") { s = String(s[s.index(after: comma)...]) }
        s = s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = TimeZone(identifier: "UTC")
        f.isLenient = false
        f.twoDigitStartDate = Date(timeIntervalSince1970: -631_152_000)
        for format in ["d MMM yy HH:mm:ss Z", "d MMM yy HH:mm Z", "d MMM yy HH:mm:ss zzz", "d MMM yy HH:mm zzz", "d MMM yy HH:mm:ss"] {
            f.dateFormat = format
            if let d = f.date(from: s) { return d }
        }
        return nil
    }

    private func string(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = locale
        f.timeZone = zone
        f.dateStyle = .full
        f.timeStyle = .short
        return f.string(from: d)
    }

    // MARK: Styles

    static func styles(line: String, dim: String, accent: String) -> String {
        """
        .eml-head h1 { border: 0; margin: 0 0 .5em; padding: 0; overflow-wrap: anywhere; }
        .eml-head dl { display: grid; grid-template-columns: max-content 1fr; gap: .2em .9em; margin: 0; }
        .eml-head dt { color: \(dim); }
        .eml-head dd { margin: 0; min-width: 0; overflow-wrap: anywhere; }
        .eml-addr { color: \(dim); }
        .eml-all { margin: .6em 0 0; }
        .eml-all dl { grid-template-columns: minmax(6em, 11em) 1fr; margin-top: .5em; font-size: .8em; }
        .eml-all dt { overflow-wrap: anywhere; }
        .eml-all summary, .eml-both > summary, .eml-nested > summary { cursor: pointer; color: \(accent); font-size: .93em; }
        .eml-head { border-bottom: 1px solid \(line); padding-bottom: 1em; margin-bottom: 1em; }
        .eml-both { margin: 0 0 1em; }
        .eml-both[open] > summary { margin-bottom: 1em; }
        .eml-both[open] > summary > span:first-child, .eml-both:not([open]) > summary > span:last-child, .eml-both[open] + .eml-text { display: none; }
        .eml-text { white-space: pre-wrap; overflow-wrap: anywhere; }
        .eml-quote { color: \(dim); }
        .eml-html { all: initial; display: block; position: relative; contain: content; overflow: auto; margin: 0 0 1em; padding: 14px; border-radius: 8px; box-sizing: border-box;
                    max-width: 100%; background: #fff; color: #1a1a1a; color-scheme: light; font: 15px/1.45 -apple-system, system-ui, sans-serif; }
        .eml-html a { color: #0b57d0; }
        .eml-html :is(h1, h2, h3, h4, h5, h6) { color: inherit; border: 0; padding: 0; }
        .eml-html blockquote { color: inherit; border-left-color: #ccc; }
        .eml-html :is(code, pre) { background: #f2f2f2; }
        .eml-html img { max-width: 100%; }
        .eml-html table { border-collapse: separate; max-width: 100%; --eml-pad: 1px; --eml-line: 0px; }
        .eml-html :is(td, th) { padding: var(--eml-pad); border: var(--eml-line) solid #bbb; }
        .eml-files { border-top: 1px solid \(line); margin-top: 1.4em; }
        .eml-files h2 { border: 0; font-size: 1em; margin: 1em 0 .4em; padding: 0; }
        .eml-files ul { list-style: none; margin: 0; padding: 0; }
        .eml-files li { margin: .35em 0; overflow-wrap: anywhere; }
        .eml-files li span { color: \(dim); font-size: .87em; }
        .eml-nested { border: 1px solid \(line); border-radius: 8px; padding: .7em 1em; margin-top: 1em; }
        .eml-nested[open] > summary { margin-bottom: 1em; }
        """
    }
}
