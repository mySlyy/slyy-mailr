import Foundation

/// An iCalendar (RFC 5545) / vCard (RFC 6350) content line: NAME;PARAM=a,"b;c:d":VALUE; raw value (`unescape` for TEXT).
struct ContentLine {
    /// Name as written (trimmed; a vCard group prefix "item1." is kept).
    var name: String
    /// Parameters in order, names upper-cased; values split at unquoted ",", unquoted; nil without "=" (vCard 2.1 "WORK").
    var params: [(key: String, values: [String]?)] = []
    var value: String

    /// Splits at the first ":" outside quotes and at ";" outside quotes before it; nil without ":" or name.
    init?(_ line: String) {
        var head: [Substring] = []
        var quoted = false
        var start = line.startIndex
        var colon: String.Index?
        scan: for i in line.indices {
            switch line[i] {
            case "\"": quoted.toggle()
            case ";" where !quoted: head.append(line[start..<i]); start = line.index(after: i)
            case ":" where !quoted: colon = i; break scan
            default: break
            }
        }
        guard let colon else { return nil }
        head.append(line[start..<colon])
        name = head[0].trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return nil }
        value = String(line[line.index(after: colon)...])
        for p in head.dropFirst() {
            guard let eq = p.firstIndex(of: "=") else {
                let bare = p.trimmingCharacters(in: .whitespaces).uppercased()
                if !bare.isEmpty { params.append((bare, nil)) }
                continue
            }
            var values: [String] = []
            var cur = ""
            quoted = false
            for c in p[p.index(after: eq)...].trimmingCharacters(in: .whitespaces) {
                if c == "\"" { quoted.toggle() } else if c == "," && !quoted { values.append(cur); cur = "" } else { cur.append(c) }
            }
            values.append(cur)
            params.append((p[..<eq].trimmingCharacters(in: .whitespaces).uppercased(), values))
        }
    }

    /// Logical lines: CRLF/CR normalised, folded lines (leading space or tab) joined. A line for which
    /// `softBreak` is true (vCard 2.1 quoted-printable ending in "=") is joined with the next one, without the "=".
    static func unfold(_ text: String, softBreak: (String) -> Bool = { _ in false }) -> [String] {
        let raw = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
        var lines: [String] = []
        var joinNext = false
        for r in raw {
            if joinNext, !lines.isEmpty {
                lines[lines.count - 1].removeLast()
                lines[lines.count - 1] += r
            } else if let first = r.first, first == " " || first == "\t", !lines.isEmpty {
                lines[lines.count - 1] += r.dropFirst()
            } else if !r.isEmpty {
                lines.append(String(r))
            } else {
                joinNext = false
                continue
            }
            joinNext = softBreak(lines[lines.count - 1])
        }
        return lines
    }

    /// TEXT escaping for writing: backslash, ";", "," and line breaks (CRLF, CR or LF → \n).
    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: ";", with: "\\;").replacingOccurrences(of: ",", with: "\\,")
            .replacingOccurrences(of: "\r\n", with: "\\n").replacingOccurrences(of: "\r", with: "\\n")
            .replacingOccurrences(of: "\n", with: "\\n")
    }

    /// The line with its CRLF, folded at 75 octets without splitting UTF-8 sequences.
    static func fold(_ line: String) -> String {
        var out = ""
        var count = 0
        for ch in line {
            let n = String(ch).utf8.count
            if count + n > 75 {
                out += "\r\n "
                count = 1
            }
            out.append(ch)
            count += n
        }
        return out + "\r\n"
    }

    /// Undoes TEXT escaping: \n and \N → newline, any other \x → x; a trailing lone backslash stays.
    static func unescape<S: StringProtocol>(_ s: S) -> String { unescape(s, splitAt: nil).joined() }

    /// The same for a structured value: its parts, split at every `separator` that is not escaped.
    static func unescape<S: StringProtocol>(_ s: S, splitAt separator: Character?) -> [String] {
        var parts: [String] = []
        var part = ""
        var escaped = false
        for c in s {
            if escaped {
                part.append(c == "n" || c == "N" ? "\n" : c)
                escaped = false
            } else if c == "\\" { escaped = true } else if c == separator {
                parts.append(part)
                part = ""
            } else { part.append(c) }
        }
        if escaped { part.append("\\") }
        return parts + [part]
    }
}
