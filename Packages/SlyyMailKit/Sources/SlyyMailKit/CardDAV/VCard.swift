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

    /// Logical lines: CRLF/CR normalised, folded lines (leading space or tab) joined, and quoted-printable
    /// soft line breaks ("=" at the end) joined with the following line.
    static func contentLines(_ text: String) -> [String] {
        let raw = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
        var lines: [String] = []
        var qpContinues = false
        for r in raw {
            if qpContinues, !lines.isEmpty {
                lines[lines.count - 1].removeLast() // the "="
                lines[lines.count - 1] += r
            } else if let first = r.first, first == " " || first == "\t", !lines.isEmpty {
                lines[lines.count - 1] += r.dropFirst()
            } else if !r.isEmpty {
                lines.append(String(r))
            } else {
                qpContinues = false
                continue
            }
            let last = lines[lines.count - 1]
            qpContinues = last.hasSuffix("=") && isQuotedPrintable(last)
        }
        return lines
    }

    private static func isQuotedPrintable(_ line: String) -> Bool {
        guard let colon = unquotedIndex(of: ":", in: line) else { return false }
        return line[..<colon].uppercased().contains("QUOTED-PRINTABLE")
    }

    /// First index of `ch` outside double quotes.
    private static func unquotedIndex(of ch: Character, in s: String) -> String.Index? {
        var quoted = false
        var i = s.startIndex
        while i < s.endIndex {
            let c = s[i]
            if c == "\"" { quoted.toggle() } else if c == ch && !quoted { return i }
            i = s.index(after: i)
        }
        return nil
    }

    /// Splits at `sep` outside double quotes.
    private static func splitUnquoted(_ s: Substring, _ sep: Character) -> [Substring] {
        var parts: [Substring] = []
        var quoted = false
        var start = s.startIndex
        var i = s.startIndex
        while i < s.endIndex {
            let c = s[i]
            if c == "\"" { quoted.toggle() } else if c == sep && !quoted {
                parts.append(s[start..<i])
                start = s.index(after: i)
            }
            i = s.index(after: i)
        }
        parts.append(s[start..<s.endIndex])
        return parts
    }

    static func parseLine(_ line: String) -> Line? {
        guard let colon = unquotedIndex(of: ":", in: line) else { return nil }
        let head = line[..<colon]
        var value = String(line[line.index(after: colon)...])
        let parts = splitUnquoted(head, ";")
        guard var name = parts.first.map({ String($0).trimmingCharacters(in: .whitespaces).uppercased() }), !name.isEmpty else { return nil }
        if let dot = name.lastIndex(of: ".") { name = String(name[name.index(after: dot)...]) }
        var params: [String: [String]] = [:]
        for p in parts.dropFirst() {
            let kv = String(p)
            if let eq = kv.firstIndex(of: "=") {
                let key = kv[..<eq].trimmingCharacters(in: .whitespaces).uppercased()
                var v = kv[kv.index(after: eq)...].trimmingCharacters(in: .whitespaces)
                if v.hasPrefix("\"") && v.hasSuffix("\"") && v.count >= 2 { v = String(v.dropFirst().dropLast()) }
                params[key, default: []].append(v)
            } else {
                // vCard 2.1: bare parameters ("WORK", "QUOTED-PRINTABLE", "BASE64").
                let bare = kv.trimmingCharacters(in: .whitespaces)
                switch bare.uppercased() {
                case "QUOTED-PRINTABLE", "BASE64", "B", "8BIT", "7BIT": params["ENCODING", default: []].append(bare)
                case "": break
                default: params["TYPE", default: []].append(bare)
                }
            }
        }
        if params["ENCODING"]?.first?.uppercased() == "QUOTED-PRINTABLE" {
            let decoded = QuotedPrintable.decode(Data(value.utf8))
            value = Charset.decode(decoded, charset: params["CHARSET"]?.first)
        }
        return Line(name: name, params: params, value: value)
    }

    // MARK: Values

    /// Undoes vCard text escaping: \n → newline, \, \; \\ \: → the character.
    static func unescape<S: StringProtocol>(_ s: S) -> String {
        var out = ""
        out.reserveCapacity(s.count)
        var escaped = false
        for c in s {
            if escaped {
                switch c {
                case "n", "N": out.append("\n")
                default: out.append(c)
                }
                escaped = false
            } else if c == "\\" {
                escaped = true
            } else {
                out.append(c)
            }
        }
        if escaped { out.append("\\") }
        return out
    }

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
        return parts.map { unescape($0).trimmingCharacters(in: .whitespaces) }
    }

    private static func text(_ l: Line) -> String {
        unescape(l.value).trimmingCharacters(in: .whitespacesAndNewlines)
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
        case "PHOTO":
            c.photo = photoData(l) ?? c.photo
        default:
            break
        }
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
