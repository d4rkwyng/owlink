import Foundation

/// The contacts of a .vcf file: vCard 2.1, 3.0 and 4.0.
struct VCard: Equatable, Sendable {
    /// One labeled value: a phone number, an address, a date…
    struct Field: Equatable, Sendable {
        enum Kind: Sendable { case phone, email, address, url, date, handle, other }
        var kind: Kind
        /// The file's own label or type ("Work", "Mobile"), "" for none.
        var label: String
        var value: String
    }
    struct Photo: Equatable, Sendable {
        /// "jpeg", "png", "gif", "webp" or "heic", from the picture's own bytes.
        var format: String
        var base64: String
    }
    var name = ""
    var nickname = ""
    var organization = ""
    var title = ""
    var isOrganization = false
    var fields: [Field] = []
    var categories: [String] = []
    var notes = ""
    var photo: Photo?

    static let maxCards = 5_000
    static let maxFields = 500
    /// Base64 characters: a photo past it, or past the file's total, isn't drawn.
    static let maxPhoto = 3_000_000
    static let maxPhotos = 12_000_000

    /// The name to show: FN, else N, the company, the first address or number.
    var displayName: String {
        for s in [name, organization, nickname] where !s.isEmpty { return s }
        return fields.first?.value ?? ""
    }

    /// One or two letters for a contact with no photo.
    var initials: String {
        let words = displayName.split(whereSeparator: \.isWhitespace).compactMap { $0.first { $0.isLetter || $0.isNumber } }
        guard let a = words.first else { return "?" }
        return (words.count > 1 && !isOrganization ? String(a) + String(words.last!) : String(a)).uppercased()
    }

    static func parse(_ text: String, maxCards: Int = Self.maxCards) -> (cards: [VCard], truncated: Bool) {
        var cards: [VCard] = [], truncated = false, photos = 0
        var lines: [ContentLine] = [], depth = 0
        func close() {
            guard depth > 0 else { return }
            let c = VCard(lines: lines, photoRoom: maxPhotos - photos)
            photos += c.photo?.base64.utf8.count ?? 0
            cards.append(c)
            lines.removeAll(keepingCapacity: true)
            depth = 0
        }
        ContentLine.forEach(in: text) { l in
            let isCard = l.value.trimmingCharacters(in: .whitespaces).uppercased() == "VCARD"
            if l.name == "BEGIN", isCard {
                // A card with no END before the next one still shows.
                close()
                if cards.count >= maxCards { truncated = true; return false }
                depth = 1
            } else if l.name == "END", isCard {
                close()
            } else if depth > 0, lines.count < 4_000 {
                lines.append(l)
            }
            return true
        }
        close()
        return (cards, truncated)
    }

    private init(lines: [ContentLine], photoRoom: Int) {
        // Apple's "item1.X-ABLabel:_$!<HomePage>!$_" names the item1 property.
        var labels: [String: String] = [:]
        for l in lines where l.name == "X-ABLABEL" && !l.group.isEmpty {
            var s = l.decodingQuotedPrintable.text
            if s.hasPrefix("_$!<"), s.hasSuffix(">!$_") { s = String(s.dropFirst(4).dropLast(4)) }
            labels[l.group] = s
        }
        var structured = ""
        for raw in lines {
            let l = raw.decodingQuotedPrintable
            func add(_ kind: Field.Kind, _ value: String, label: String? = nil) {
                let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !v.isEmpty, fields.count < Self.maxFields else { return }
                let named = l.group.isEmpty ? nil : labels[l.group]
                fields.append(Field(kind: kind, label: named ?? label ?? Self.label(for: l.types), value: v))
            }
            switch l.name {
            case "FN": if name.isEmpty { name = l.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            case "N":
                // Family; given; additional; prefixes; suffixes.
                let p = l.parts(";").map { $0.trimmingCharacters(in: .whitespaces) } + Array(repeating: "", count: 5)
                structured = [p[3], p[1], p[2], p[0], p[4]].filter { !$0.isEmpty }.joined(separator: " ")
            case "NICKNAME": nickname = l.text.trimmingCharacters(in: .whitespacesAndNewlines)
            case "ORG":
                organization = l.parts(";").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: ", ")
            case "TITLE": title = l.text.trimmingCharacters(in: .whitespacesAndNewlines)
            case "ROLE": if title.isEmpty { title = l.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            case "X-ABSHOWAS": isOrganization = l.value.uppercased().contains("COMPANY")
            case "KIND", "X-ADDRESSBOOKSERVER-KIND": isOrganization = ["ORG", "GROUP"].contains(l.value.trimmingCharacters(in: .whitespaces).uppercased())
            case "TEL":
                let t = l.text
                add(.phone, t.lowercased().hasPrefix("tel:") ? String(t.dropFirst(4)) : t)
            case "EMAIL": add(.email, l.text)
            case "ADR":
                // PO box; extended; street; city; region; postal code; country.
                let p = l.parts(";").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } + Array(repeating: "", count: 7)
                let city = [p[3], [p[4], p[5]].filter { !$0.isEmpty }.joined(separator: " ")].filter { !$0.isEmpty }.joined(separator: ", ")
                add(.address, [p[0], p[2], p[1], city, p[6]].filter { !$0.isEmpty }.joined(separator: "\n"))
            case "URL": add(.url, l.text)
            case "BDAY": add(.date, Self.date(l.text, omitYear: l.param("X-APPLE-OMIT-YEAR")), label: String(localized: "Birthday"))
            case "ANNIVERSARY", "X-ANNIVERSARY": add(.date, Self.date(l.text), label: String(localized: "Anniversary"))
            case "X-ABDATE": add(.date, Self.date(l.text), label: String(localized: "Date"))
            case "IMPP", "X-SOCIALPROFILE":
                let service = (l.param("X-SERVICE-TYPE") ?? l.types.first { $0 != "PREF" && $0 != "HOME" && $0 != "WORK" }?.capitalized) ?? String(localized: "Profile")
                add(.handle, l.param("X-USER") ?? l.text, label: service)
            case "X-AIM", "X-ICQ", "X-JABBER", "X-MSN", "X-YAHOO", "X-SKYPE", "X-SKYPE-USERNAME", "X-TWITTER":
                add(.handle, l.text, label: l.name.dropFirst(2).split(separator: "-").first.map { $0.count <= 3 ? String($0) : $0.capitalized } ?? "")
            case "X-ABRELATEDNAMES", "RELATED": add(.other, l.text, label: l.types.first { $0 != "PREF" }?.capitalized ?? String(localized: "Related"))
            case "CATEGORIES": categories += l.parts(",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            case "NOTE": notes += (notes.isEmpty ? "" : "\n\n") + l.text.trimmingCharacters(in: .whitespacesAndNewlines)
            case "PHOTO", "LOGO": if photo == nil { photo = Self.photo(l, room: photoRoom) }
            default: break
            }
        }
        if name.isEmpty { name = structured }
    }

    static func label(for types: [String]) -> String {
        let t = Set(types.flatMap { $0.split(separator: ",").map(String.init) })
        let place = t.contains("WORK") ? String(localized: "Work") : t.contains("HOME") ? String(localized: "Home") : ""
        let device = t.contains("CELL") || t.contains("IPHONE") ? String(localized: "Mobile") : t.contains("FAX") ? String(localized: "Fax")
            : t.contains("PAGER") ? String(localized: "Pager") : t.contains("MAIN") ? String(localized: "Main") : ""
        return [place, device].filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// `1985-04-12`, `19850412`, `--0412`, with or without a time: as a
    /// plain date in the reader's own format, else as written.
    static func date(_ s: String, omitYear: String? = nil, locale: Locale = .current) -> String {
        let day = s.prefix { $0 != "T" && $0 != " " }
        let digits = day.filter(\.isASCII).filter(\.isNumber)
        var y: Int?, rest = Substring(digits)
        if day.hasPrefix("--") { guard digits.count == 4 else { return s } } else {
            guard digits.count == 8 else { return s }
            y = Int(digits.prefix(4))
            rest = digits.dropFirst(4)
        }
        guard let m = Int(rest.prefix(2)), let d = Int(rest.suffix(2)), (1...12).contains(m), d >= 1, d <= CivilDay.daysInMonth(y ?? 2000, m) else { return s }
        // Apple writes a birthday with no year as 1604.
        if let year = y, omitYear == String(year) { y = nil }
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = locale
        f.timeZone = TimeZone(identifier: "UTC")
        f.setLocalizedDateFormatFromTemplate(y == nil ? "MMMMd" : "yMMMMd")
        return f.string(from: Date(timeIntervalSince1970: Double(CivilDay.number(y ?? 2000, m, d)) * 86_400))
    }

    /// A picture inside the file. One the card only links to is never
    /// fetched (opening a contact must not tell a server about it).
    private static func photo(_ l: ContentLine, room: Int) -> Photo? {
        var v = Substring(l.value)
        if v.lowercased().hasPrefix("data:") {
            guard let comma = v.firstIndex(of: ","), v[..<comma].lowercased().hasSuffix(";base64") else { return nil }
            v = v[v.index(after: comma)...]
        } else {
            let e = l.param("ENCODING")?.uppercased()
            guard e == "B" || e == "BASE64" || l.types.contains("BASE64") else { return nil }
        }
        guard v.utf8.count <= min(maxPhoto, room) else { return nil }
        let b64 = String(decoding: v.utf8.filter { $0 != 0x20 && $0 != 0x09 && $0 != 0x5C }, as: UTF8.self)
        let ok = b64.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x5A) || ($0 >= 0x61 && $0 <= 0x7A) || $0 == 0x2B || $0 == 0x2F || $0 == 0x3D }
        guard ok, let head = Data(base64Encoded: String(b64.prefix(24))) else { return nil }
        let h = [UInt8](head)
        guard h.count >= 12 else { return nil }
        let format: String
        if h.starts(with: [0xFF, 0xD8, 0xFF]) { format = "jpeg" }
        else if h.starts(with: [0x89, 0x50, 0x4E, 0x47]) { format = "png" }
        else if h.starts(with: Array("GIF8".utf8)) { format = "gif" }
        else if h.starts(with: Array("RIFF".utf8)), Array(h[8..<12]) == Array("WEBP".utf8) { format = "webp" }
        else if Array(h[4..<12]) == Array("ftypheic".utf8) { format = "heic" }
        else { return nil }
        return Photo(format: format, base64: b64)
    }
}
