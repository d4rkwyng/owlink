import Foundation

/// An email's HTML made safe to show inside the preview's page. It is read tag by tag and written anew: only tags,
/// attributes and CSS properties on the lists below come through, every value is escaped again, and every tag that is
/// opened is closed. So nothing in it can run, load from the network (or from a folder), end the box it is shown in
/// or draw outside it. The preview's Content-Security-Policy and WebKit's rule list stand behind this.
enum MailHTML {
    struct Result {
        var html = ""
        /// Pictures and backgrounds the message wanted from the network.
        var blocked = 0
        /// The Content-IDs of the pictures it shows.
        var shown: Set<String> = []
        var truncated = false
    }

    /// UTF-8 bytes read of one HTML part.
    static let maxLength = 4_000_000

    static let tags: Set<String> = [
        "a", "abbr", "address", "b", "bdi", "bdo", "big", "blockquote", "br", "caption", "center", "cite", "code", "col", "colgroup",
        "dd", "del", "dfn", "div", "dl", "dt", "em", "font", "h1", "h2", "h3", "h4", "h5", "h6", "hr", "i", "ins", "kbd", "li",
        "mark", "ol", "p", "pre", "q", "s", "samp", "small", "span", "strike", "strong", "sub", "sup", "table", "tbody", "td", "tfoot",
        "th", "thead", "tr", "tt", "u", "ul", "var", "wbr",
    ]
    /// Shown as a plain box. `article` is among them: it is the element the email is shown in, so the email can't have or end one.
    static let boxes: Set<String> = ["article", "aside", "body", "figcaption", "figure", "footer", "header", "main", "nav", "section"]
    static let void: Set<String> = ["br", "col", "hr", "wbr"]
    /// Gone with what is inside them.
    static let dropped: Set<String> = ["script", "style", "title", "textarea", "xmp", "iframe", "noembed", "noframes", "template", "svg", "math",
                                       "object", "applet", "audio", "video", "canvas", "select"]
    static let attributes: Set<String> = ["align", "alt", "bgcolor", "border", "cellpadding", "cellspacing", "color", "colspan", "dir", "face", "height",
                                          "lang", "nowrap", "rowspan", "size", "span", "start", "type", "valign", "width"]
    static let properties: Set<String> = [
        "background", "background-color", "border-collapse", "border-radius", "border-spacing", "box-sizing", "caption-side", "clear", "color", "direction",
        "display", "empty-cells", "float", "font", "height", "letter-spacing", "line-height", "list-style", "list-style-position", "list-style-type",
        "max-height", "max-width", "min-height", "min-width", "opacity", "overflow", "overflow-wrap", "table-layout", "vertical-align", "visibility",
        "white-space", "width", "word-break", "word-spacing", "word-wrap",
    ]
    static let propertyFamilies = ["border-", "font-", "margin", "padding", "text-"]
    static let cssFunctions: Set<String> = ["rgb", "rgba", "hsl", "hsla", "calc"]

    static func clean(_ html: String, pictures: [String: String] = [:]) -> Result {
        var c = Cleaner(html, pictures: pictures)
        c.run()
        return c.result
    }

    /// A link the reader may follow (the app asks first): the web, or an email address with nothing filled in.
    static func link(_ value: String) -> String? {
        let s = url(value), l = s.lowercased()
        if l.hasPrefix("https://") || l.hasPrefix("http://") { return s }
        guard l.hasPrefix("mailto:") else { return nil }
        let to = String(s.dropFirst(7).prefix { $0 != "?" })
        return to.range(of: #"^[^\s@?&<>"%]+@[^\s@?&<>"%]+$"#, options: .regularExpression) != nil ? "mailto:" + to : nil
    }

    /// As a browser reads an address: no spaces around it, no tabs or line breaks in it.
    static func url(_ s: String) -> String {
        String(String.UnicodeScalarView(s.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F })).trimmingCharacters(in: .whitespaces)
    }

    /// The declarations of a `style` that are on the list. Each is judged by itself, and one that has an escape, a comment,
    /// an open quote or bracket, or any function but a color or `calc()` goes.
    static func css(_ s: String, blocked: inout Int) -> String {
        var out: [String] = []
        for d in s.split(separator: ";") {
            guard let colon = d.firstIndex(of: ":") else { continue }
            let name = d[..<colon].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let value = d[d.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
            let low = value.lowercased()
            if name.hasPrefix("background"), low.contains("url("), low.contains("//") { blocked += 1 }
            guard properties.contains(name) || propertyFamilies.contains(where: name.hasPrefix),
                  name.utf8.allSatisfy({ ($0 >= 0x61 && $0 <= 0x7A) || $0 == 0x2D }), !low.isEmpty, low.utf8.count < 400,
                  !low.unicodeScalars.contains(where: { "\\{}<>@".unicodeScalars.contains($0) || $0.value < 0x20 }), !low.contains("/*"),
                  low.utf8.filter({ $0 == 0x22 }).count % 2 == 0, low.utf8.filter({ $0 == 0x27 }).count % 2 == 0,
                  functionsAllowed(low) else { continue }
            out.append(name + ": " + value)
        }
        return out.joined(separator: "; ")
    }

    private static func functionsAllowed(_ s: String) -> Bool {
        var depth = 0, word = ""
        for c in s {
            if c == "(" {
                guard cssFunctions.contains(word) || (word.isEmpty && depth > 0) else { return false }
                depth += 1
                word = ""
            } else if c == ")" { depth -= 1; if depth < 0 { return false }; word = "" }
            else if c.isLetter || c == "-" || c.isNumber || c == "_" { word.append(c) } else { word = "" }
        }
        return depth == 0
    }

    private struct Cleaner {
        let b: [UInt8]
        let pictures: [String: String]
        var result = Result()
        var out: [UInt8] = []
        var open: [String] = []
        /// Lower-case names whose closing tag isn't in the rest of the text: looked for once.
        var neverCloses: Set<String> = []

        init(_ html: String, pictures: [String: String]) {
            var u = Array(html.utf8.prefix(MailHTML.maxLength + 1))
            if u.count > MailHTML.maxLength {
                result.truncated = true
                // Not in the middle of a character.
                u.removeLast()
                while let l = u.last, l & 0xC0 == 0x80 { u.removeLast() }
                if let l = u.last, l >= 0xC0 { u.removeLast() }
            }
            b = u
            self.pictures = pictures
            out.reserveCapacity(u.count)
        }

        static func isSpace(_ c: UInt8) -> Bool { c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0C || c == 0x0D }
        static func isLetter(_ c: UInt8) -> Bool { (c | 0x20) >= 0x61 && (c | 0x20) <= 0x7A }

        mutating func run() {
            var i = 0
            while i < b.count {
                let c = b[i]
                if c != 0x3C {
                    if c == 0x3E { out += Array("&gt;".utf8) } else if c != 0 { out.append(c) }
                    i += 1
                    continue
                }
                guard i + 1 < b.count else { out += Array("&lt;".utf8); break }
                let n = b[i + 1]
                if n == 0x21 || n == 0x3F { i = afterMarkup(i); continue }
                let closing = n == 0x2F
                let from = closing ? i + 2 : i + 1
                guard from < b.count, Self.isLetter(b[from]) else {
                    // `</3`: a browser reads up to the ">" as a comment. `< 3` is text.
                    if closing { i = after(0x3E, i) } else { out += Array("&lt;".utf8); i += 1 }
                    continue
                }
                i = tag(from, closing: closing)
            }
            while let t = open.popLast() { out += Array("</\(t)>".utf8) }
            result.html = String(decoding: out, as: UTF8.self)
        }

        private func after(_ c: UInt8, _ i: Int) -> Int {
            var k = i
            while k < b.count, b[k] != c { k += 1 }
            return min(k + 1, b.count)
        }

        /// Past a comment, a doctype or `<![if …]>`.
        private func afterMarkup(_ i: Int) -> Int {
            guard i + 3 < b.count, b[i + 1] == 0x21, b[i + 2] == 0x2D, b[i + 3] == 0x2D else { return after(0x3E, i) }
            var k = i + 4
            if k < b.count, b[k] == 0x3E { return k + 1 }
            while k + 2 < b.count { if b[k] == 0x2D, b[k + 1] == 0x2D, b[k + 2] == 0x3E { return k + 3 }; k += 1 }
            return b.count
        }

        /// Past `</name`, its spaces and ">" after `i`; nil when it never comes.
        private mutating func afterClosing(_ name: String, _ i: Int) -> Int? {
            guard !neverCloses.contains(name) else { return nil }
            let n = Array(name.utf8)
            var k = i
            while k + 2 + n.count <= b.count {
                if b[k] == 0x3C, b[k + 1] == 0x2F, zip(b[(k + 2)...], n).allSatisfy({ $0 | 0x20 == $1 }) {
                    let e = k + 2 + n.count
                    if e == b.count || Self.isSpace(b[e]) || b[e] == 0x3E || b[e] == 0x2F { return after(0x3E, e) }
                }
                k += 1
            }
            neverCloses.insert(name)
            return nil
        }

        /// The tag whose name starts at `from`; returns where the text goes on.
        private mutating func tag(_ from: Int, closing: Bool) -> Int {
            var i = from
            while i < b.count, !Self.isSpace(b[i]), b[i] != 0x3E, b[i] != 0x2F { i += 1 }
            var name = String(decoding: b[from..<i], as: UTF8.self).lowercased()
            var attrs: [(String, String)] = []
            // Attributes, as the HTML standard's tokenizer reads them.
            while true {
                while i < b.count, Self.isSpace(b[i]) || b[i] == 0x2F { i += 1 }
                // A tag cut off by the end of the text is no tag.
                guard i < b.count else { return b.count }
                if b[i] == 0x3E { i += 1; break }
                let a = i
                i += 1
                while i < b.count, !Self.isSpace(b[i]), b[i] != 0x3E, b[i] != 0x2F, b[i] != 0x3D { i += 1 }
                let key = String(decoding: b[a..<i], as: UTF8.self).lowercased()
                while i < b.count, Self.isSpace(b[i]) { i += 1 }
                var value = ""
                if i < b.count, b[i] == 0x3D {
                    i += 1
                    while i < b.count, Self.isSpace(b[i]) { i += 1 }
                    guard i < b.count else { return b.count }
                    if b[i] == 0x22 || b[i] == 0x27 {
                        let q = b[i], s = i + 1
                        i = s
                        while i < b.count, b[i] != q { i += 1 }
                        guard i < b.count else { return b.count }
                        value = String(decoding: b[s..<i], as: UTF8.self)
                        i += 1
                    } else {
                        let s = i
                        while i < b.count, !Self.isSpace(b[i]), b[i] != 0x3E { i += 1 }
                        value = String(decoding: b[s..<i], as: UTF8.self)
                    }
                }
                if !closing, attrs.count < 100, !attrs.contains(where: { $0.0 == key }) { attrs.append((key, HTMLScrub.decodeCharacterReferences(value))) }
            }
            if MailHTML.boxes.contains(name) { name = "div" }
            if closing {
                if let at = open.lastIndex(of: name) {
                    while open.count > at { out += Array("</\(open.removeLast())>".utf8) }
                }
                return i
            }
            if MailHTML.dropped.contains(name) {
                if let end = afterClosing(name, i) { return end }
                // Never closed: a browser takes the rest as the script's or style's text.
                return ["svg", "math", "object", "applet", "audio", "video", "canvas", "select"].contains(name) ? i : b.count
            }
            if name == "img" || name == "image" { picture(attrs); return i }
            // WebKit nests no deeper than 512 either.
            guard MailHTML.tags.contains(name), open.count < 400 else { return i }
            write(name, attrs)
            if !MailHTML.void.contains(name) { open.append(name) }
            return i
        }

        private mutating func write(_ name: String, _ attrs: [(String, String)], source: String? = nil) {
            var s = "<" + name, style = "", table = ""
            func add(_ k: String, _ v: String) { s += " \(k)=\"\(Markdown.escape(v))\"" }
            for (k, v) in attrs {
                if k == "style" { style = MailHTML.css(v, blocked: &result.blocked) }
                else if k == "background", HTMLScrub.isRemoteURL(v) { result.blocked += 1 }
                else if k == "href", name == "a", let l = MailHTML.link(v) { add("href", l); add("title", l) }
                else if MailHTML.attributes.contains(k), v.utf8.count < 2_000 { add(k, v) }
                // The page's own table style would win over these two attributes: they go on as numbers it uses.
                if name == "table", k == "cellpadding" || k == "border", let n = Int(v.trimmingCharacters(in: .whitespaces)), n >= 0 {
                    table += (table.isEmpty ? "" : "; ") + (k == "border" ? "--eml-line: \(n > 0 ? 1 : 0)px" : "--eml-pad: \(min(n, 100))px")
                }
            }
            if let source { add("src", source) }
            style = [table, style].filter { !$0.isEmpty }.joined(separator: "; ")
            if !style.isEmpty { add("style", style) }
            out += Array((s + ">").utf8)
        }

        /// Only a picture that is in the message. For one that isn't, its description.
        private mutating func picture(_ attrs: [(String, String)]) {
            func value(_ k: String) -> String { attrs.first { $0.0 == k }?.1 ?? "" }
            let src = MailHTML.url(value("src")), low = src.lowercased()
            if low.hasPrefix("cid:") {
                let written = String(src.dropFirst(4)), id = String(decoding: MailText.percentDecoded(written[...]), as: UTF8.self)
                if let k = pictures[id] != nil ? id : pictures[written] != nil ? written : nil, let data = pictures[k] {
                    result.shown.insert(k)
                    write("img", attrs, source: data)
                    return
                }
            } else if low.hasPrefix("data:"), let comma = src.firstIndex(of: ","), low[..<comma].hasSuffix(";base64"), src.utf8.count <= EmailReader.maxPicture {
                let data = Data(MailText.base64(Array(src[src.index(after: comma)...].utf8)[...]))
                if let format = EmailReader.pictureFormat(data) { write("img", attrs, source: "data:image/\(format);base64," + data.base64EncodedString()); return }
            } else if HTMLScrub.isRemoteURL(src) || attrs.contains(where: { $0.0 == "srcset" }) { result.blocked += 1 }
            let alt = MailText.clean(value("alt"))
            if !alt.isEmpty { out += Array("<span>\(Markdown.escape(alt))</span>".utf8) }
        }
    }
}
