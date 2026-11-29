import Foundation

/// Reads vCards (2.1, 3.0, 4.0) into `Contact`s: folded lines, quoted-printable and escaped values,
/// parameters like TYPE=work,pref (or the old bare "WORK"), and grouped properties ("item1.EMAIL").
public enum VCard {
    /// One content line: NAME;PARAM=a,b:value (group prefix removed, name and parameter names upper-cased).
    struct Line {
        var name: String
        var params: [String: [String]]
        var value: String

        /// Lower-cased TYPE values (bare 2.1 parameters and PREF=n included as types).
        var types: [String] {
            var out: [String] = []
            for t in params["TYPE"] ?? [] {
                for part in t.split(separator: ",") {
                    let v = part.trimmingCharacters(in: .whitespaces).lowercased()
                    if !v.isEmpty && !out.contains(v) { out.append(v) }
                }
            }
            if params["PREF"] != nil && !out.contains("pref") { out.append("pref") }
            return out
        }

        var encoding: String? { params["ENCODING"]?.first?.uppercased() }
    }

    /// All vCards in the text (a server answer has one, a .vcf export may have many).
    /// A new vCard 3.0 for a mail address ("Add to address book"): FN, N (last word as family name), EMAIL.
    public static func make(name: String, email: String, uid: String) -> String {
        func esc(_ v: String) -> String {
            v.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: ",", with: "\\,")
             .replacingOccurrences(of: ";", with: "\\;").replacingOccurrences(of: "\n", with: "\\n")
        }
        let full = name.trimmingCharacters(in: .whitespaces).isEmpty ? email : name.trimmingCharacters(in: .whitespaces)
        var words = full == email ? [] : full.split(separator: " ").map(String.init)
        let family = words.popLast() ?? ""
        return ["BEGIN:VCARD", "VERSION:3.0", "UID:\(uid)", "FN:\(esc(full))",
                "N:\(esc(family));\(esc(words.joined(separator: " ")));;;", "EMAIL;TYPE=INTERNET:\(esc(email))",
                "REV:\(revisionFormats[0].string(from: Date()).replacingOccurrences(of: "+0000", with: "Z"))", "END:VCARD", ""]
            .joined(separator: "\r\n")
    }

    public static func parse(_ text: String) -> [Contact] {
        var out: [Contact] = []
        var current: Contact?
        for line in contentLines(text) {
            guard let l = parseLine(line) else { continue }
            switch l.name {
            case "BEGIN" where l.value.uppercased() == "VCARD":
                current = Contact()
            case "END" where l.value.uppercased() == "VCARD":
                if var c = current {
                    if let uid = c.uid, !uid.isEmpty { c.id = uid }
                    out.append(c)
                }
                current = nil
            default:
                if current != nil { apply(l, to: &current!) }
            }
        }
        return out
    }

    /// The first vCard in the text.
    public static func parseOne(_ text: String) -> Contact? { parse(text).first }

    // MARK: Lines

    /// Logical lines, with quoted-printable soft line breaks ("=" at the end) joined with the following line.
    static func contentLines(_ text: String) -> [String] {
        ContentLine.unfold(text) { line in
            line.hasSuffix("=") && (ContentLine(line)?.params.contains {
                $0.key == "QUOTED-PRINTABLE" || $0.values?.contains { $0.uppercased() == "QUOTED-PRINTABLE" } == true
            } ?? false)
        }
    }

    static func parseLine(_ line: String) -> Line? {
        guard let l = ContentLine(line) else { return nil }
        var name = l.name.uppercased()
        if let dot = name.lastIndex(of: ".") { name = String(name[name.index(after: dot)...]) }
        var value = l.value
        var params: [String: [String]] = [:]
        for (key, values) in l.params {
            switch (key, values) {
            case (_, let values?): params[key, default: []] += values
            // vCard 2.1: bare parameters ("WORK", "QUOTED-PRINTABLE", "BASE64").
            case ("QUOTED-PRINTABLE", nil), ("BASE64", nil), ("B", nil), ("8BIT", nil), ("7BIT", nil): params["ENCODING", default: []].append(key)
            default: params["TYPE", default: []].append(key)
            }
        }
        if params["ENCODING"]?.first?.uppercased() == "QUOTED-PRINTABLE" {
            let decoded = QuotedPrintable.decode(Data(value.utf8))
            value = Charset.decode(decoded, charset: params["CHARSET"]?.first)
        }
        return Line(name: name, params: params, value: value)
    }

    // MARK: Values

    /// Components of a structured value (N, ADR, ORG), split at unescaped ";" and unescaped.
    static func components(_ s: String) -> [String] {
        var parts: [String] = []
        var cur = ""
        var escaped = false
        for c in s {
            if escaped {
                cur.append("\\")
                cur.append(c)
                escaped = false
            } else if c == "\\" {
                escaped = true
            } else if c == ";" {
                parts.append(cur)
                cur = ""
            } else {
                cur.append(c)
            }
        }
        if escaped { cur.append("\\") }
        parts.append(cur)
        return parts.map { ContentLine.unescape($0).trimmingCharacters(in: .whitespaces) }
    }

    private static func text(_ l: Line) -> String {
        ContentLine.unescape(l.value).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Drops a URI scheme some servers put before addresses (vCard 4 "tel:", "mailto:").
    private static func strippingScheme(_ s: String, _ scheme: String) -> String {
        s.lowercased().hasPrefix(scheme) ? String(s.dropFirst(scheme.count)) : s
    }

    static func apply(_ l: Line, to c: inout Contact) {
        switch l.name {
        case "UID":
            let v = strippingScheme(text(l), "urn:uuid:")
            if !v.isEmpty { c.uid = v }
        case "FN":
            c.fullName = text(l)
        case "N":
            let p = components(l.value)
            func at(_ i: Int) -> String { i < p.count ? p[i].replacingOccurrences(of: ",", with: " ") : "" }
            c.familyName = at(0)
            c.givenName = at(1)
            c.additionalNames = at(2)
            c.prefix = at(3)
            c.suffix = at(4)
        case "NICKNAME":
            c.nickname = text(l)
        case "ORG":
            let p = components(l.value).filter { !$0.isEmpty }
            c.organization = p.first ?? ""
            c.department = p.dropFirst().joined(separator: ", ")
        case "TITLE":
            c.title = text(l)
        case "EMAIL":
            let v = strippingScheme(text(l), "mailto:")
            if !v.isEmpty { c.emails.append(.init(value: v, types: l.types)) }
        case "TEL":
            let v = strippingScheme(text(l), "tel:")
            if !v.isEmpty { c.phones.append(.init(value: v, types: l.types)) }
        case "URL":
            let v = text(l)
            if !v.isEmpty { c.urls.append(.init(value: v, types: l.types)) }
        case "ADR":
            let p = components(l.value)
            func at(_ i: Int) -> String { i < p.count ? p[i] : "" }
            let a = Contact.PostalAddress(poBox: at(0), extended: at(1), street: at(2), locality: at(3), region: at(4),
                                          postalCode: at(5), country: at(6), types: l.types)
            if !a.isEmpty { c.addresses.append(a) }
        case "NOTE":
            let v = text(l)
            c.note = c.note.isEmpty ? v : c.note + "\n" + v
        case "BDAY":
            c.birthday = text(l)
        case "REV":
            c.revision = revisionDate(text(l))
        case "PHOTO":
            c.photo = photoData(l) ?? c.photo
        default:
            break
        }
    }

    /// REV as written by servers and clients: 20261129T183000Z, 2026-11-29T18:30:00Z (with or without seconds,
    /// fractions or an offset) or a plain date.
    static func revisionDate(_ raw: String) -> Date? {
        let v = raw.trimmingCharacters(in: .whitespaces)
        for f in revisionFormats { if let d = f.date(from: v) { return d } }
        return nil
    }
    private static let revisionFormats: [DateFormatter] = ["yyyyMMdd'T'HHmmssX", "yyyyMMdd'T'HHmmss", "yyyy-MM-dd'T'HH:mm:ssXXXXX",
                                                          "yyyy-MM-dd'T'HH:mm:ss.SSSXXXXX", "yyyy-MM-dd'T'HH:mm:ss", "yyyyMMdd", "yyyy-MM-dd"].map {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = $0
        return f
    }

    /// Inline photo bytes: ENCODING=b/BASE64 (3.0/2.1) or a data: URI (4.0). Linked photos give nil.
    private static func photoData(_ l: Line) -> Data? {
        let v = l.value.trimmingCharacters(in: .whitespaces)
        if let enc = l.encoding, enc == "B" || enc == "BASE64" {
            return Data(base64Encoded: v, options: .ignoreUnknownCharacters)
        }
        if v.lowercased().hasPrefix("data:"), let comma = v.firstIndex(of: ","), v[..<comma].lowercased().hasSuffix(";base64") {
            return Data(base64Encoded: String(v[v.index(after: comma)...]), options: .ignoreUnknownCharacters)
        }
        return nil
    }
}
