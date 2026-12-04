import Foundation

/// The reader's clean copy of a reply: only the sender's own words. Folded away are the quoted history (from
/// "On … wrote:", "Am … schrieb …:", an Outlook "Von:/From: … Gesendet:/Sent:" header or "Original Message" line,
/// Gmail / Thunderbird / Outlook quote markup, or quote blocks that end the mail) and, with an invitation card, a
/// paragraph just above it that repeats the card (Outlook's "Re: <title> <date> Join video call …").
/// Forwards are left alone, and a mail is never emptied: nothing to fold or nothing left → nil.
public struct CleanCopy: Sendable, Equatable {
    /// The pill's words (the app passes them translated).
    public struct Labels: Sendable {
        public var show = "Show quoted text", hide = "Hide quoted text", echo = "A repeat of the invitation is hidden"
        public init() {}
        public init(show: String, hide: String, echo: String) { (self.show, self.hide, self.echo) = (show, hide, echo) }
    }
    /// The link in the pill; the reader switches between `folded` and `unfolded` on it.
    public static let toggleURL = "slyy-mailr:quoted-text"

    /// The mail's own words, then a "••• Show quoted text" pill.
    public let folded: String
    /// The whole mail as received, then "Hide quoted text".
    public let unfolded: String
    /// The fold starts with a repeat of the invitation card.
    public let hidesInviteEcho: Bool

    public static func make(_ html: String, subject: String, inviteTitle: String? = nil, labels: Labels = Labels()) -> CleanCopy? {
        let lower = subject.trimmingCharacters(in: .whitespaces).lowercased()
        guard !MessageThreads.forwardPrefixes.contains(where: { lower.hasPrefix($0) }) else { return nil }
        let map = TextMap(html)
        var cuts: [Int] = []
        for rx in intros {
            if let m = rx.firstMatch(in: map.text, range: NSRange(location: 0, length: map.count)) { cuts.append(map.back(from: map.offset(m.range.location))) }
        }
        if let m = quoteMarkup.firstMatch(in: html, range: NSRange(location: 0, length: map.html.count)) { cuts.append(map.back(from: m.range.location)) }
        if let q = map.trailingQuote() { cuts.append(map.back(from: q)) }
        guard var cut = cuts.min(), map.hasText(0, cut) else { return nil }
        var echo = false
        if let title = inviteTitle?.trimmingCharacters(in: .whitespaces), !title.isEmpty {
            let end = map.index(of: cut)
            // An answer's own title may carry its verb ("Accepted: …", "Zugesagt: …").
            let titles = Set([title, title.replacingOccurrences(of: #"^[^:]{1,24}:\s*"#, with: "", options: .regularExpression)])
                .filter { !$0.isEmpty }.map(NSRegularExpression.escapedPattern(for:))
            let rx = NSRegularExpression(constant: "(?im)^[ \\t]*(re:\\s*)?(" + titles.joined(separator: "|") + ")")
            if let m = rx.matches(in: map.text, range: NSRange(location: 0, length: end)).last {
                let tail = (map.text as NSString).substring(with: NSRange(location: m.range.location, length: end - m.range.location))
                let start = map.back(from: map.offset(m.range.location))
                if tail.count <= 600, tail.range(of: #"https?://|\b20\d\d\b"#, options: .regularExpression) != nil, map.hasText(0, start) {
                    cut = start
                    echo = true
                }
            }
        }
        let pill = "display:inline-block;border:1px solid #e2e2e2;border-radius:10px;padding:1px 9px;color:#3d3d3d;text-decoration:none"
        func row(_ inner: String) -> String {
            "<p style=\"margin:14px 0 0;font:12px -apple-system,system-ui,sans-serif;color:#5c5c5c\">\(inner)</p>"
        }
        let note = echo ? " &nbsp;" + HTMLText.escape(labels.echo) : ""
        return CleanCopy(
            folded: String(decoding: map.html[0..<cut], as: UTF16.self)
                + row("<a href=\"\(toggleURL)\" style=\"\(pill)\">•••&nbsp;\(HTMLText.escape(labels.show))</a>\(note)"),
            unfolded: html + row("<a href=\"\(toggleURL)\" style=\"\(pill)\">\(HTMLText.escape(labels.hide))</a>"),
            hidesInviteEcho: echo)
    }

    /// Quote intros, one per line of the mail's text.
    static let intros = [
        #"^[ \t]*(On\s.{4,300}?\swrote\s?:|Am\s.{4,300}?\sschrieb\b.{0,120}?:|Le\s.{4,300}?\sa écrit\s?:)"#,
        #"^[ \t]*(Von|From)\s*:.{0,300}?(\n.{0,300}?){0,3}?\b(Gesendet|Sent|Datum|Date)\s*:"#,
        #"^[ \t]*-{3,}\s*(Original Message|Ursprüngliche Nachricht)\s*-{3,}"#,
    ].map { NSRegularExpression(constant: "(?im)" + $0) }
    /// Where Gmail, Thunderbird and Outlook on the web put the quoted mail.
    static let quoteMarkup = NSRegularExpression(constant:
        #"(?i)<(div|span)\b[^>]*\b(class="[^"]*\b(gmail_quote|moz-cite-prefix)\b|id="(divRplyFwdMsg|appendonsend)")"#)
}

/// The visible text of an HTML mail (block tags as line breaks, entities decoded, head/style/script left out),
/// each character with the UTF-16 offset in the HTML it came from.
struct TextMap {
    let html: [UInt16]
    let text: String
    private let offsets: [Int]
    var count: Int { offsets.count }

    init(_ source: String) {
        let h = Array(source.utf16)
        var units: [UInt16] = [], offs: [Int] = []
        func find(_ s: String, from i: Int) -> Int? {
            let n = Array(s.utf16)
            guard !n.isEmpty, h.count >= n.count else { return nil }
            var j = i
            while j <= h.count - n.count {
                if (0..<n.count).allSatisfy({ TextMap.lower(h[j + $0]) == n[$0] }) { return j }
                j += 1
            }
            return nil
        }
        /// The first `u` at or after `from`, or the end.
        func next(_ u: UInt16, from: Int) -> Int {
            var j = from
            while j < h.count, h[j] != u { j += 1 }
            return j
        }
        var i = 0
        while i < h.count {
            let c = h[i]
            if c == 0x3C { // <
                if i + 3 < h.count, h[i + 1] == 0x21, h[i + 2] == 0x2D, h[i + 3] == 0x2D { // <!-- … -->
                    i = (find("-->", from: i + 4) ?? h.count) + 3
                    continue
                }
                let end: Int = next(0x3E, from: i)
                let name = TextMap.tagName(h, i)
                if !name.closing, TextMap.skipped.contains(name.name) {
                    let close: Int = find("</" + name.name, from: end).map { next(0x3E, from: $0) } ?? h.count
                    i = close + 1
                    continue
                }
                if TextMap.blocks.contains(name.name) { units.append(0x0A); offs.append(i) }
                i = end + 1
            } else if c == 0x26, let semi = (i + 1..<min(i + 12, h.count)).first(where: { h[$0] == 0x3B }),
                      let decoded = TextMap.entity(String(decoding: h[i + 1..<semi], as: UTF16.self)) {
                for u in decoded.utf16 { units.append(u); offs.append(i) }
                i = semi + 1
            } else {
                units.append(c); offs.append(i)
                i += 1
            }
        }
        html = h
        text = String(decoding: units, as: UTF16.self)
        offsets = offs
    }

    /// HTML offset of a text index (the end of the HTML past the last character).
    func offset(_ index: Int) -> Int { index < offsets.count ? offsets[index] : html.count }

    /// Number of text characters before an HTML offset.
    func index(of offset: Int) -> Int {
        var lo = 0, hi = offsets.count
        while lo < hi { let mid = (lo + hi) / 2; if offsets[mid] < offset { lo = mid + 1 } else { hi = mid } }
        return lo
    }

    /// Visible, non-blank text between two HTML offsets.
    func hasText(_ from: Int, _ to: Int) -> Bool {
        let ns = text as NSString
        return (index(of: from)..<index(of: to)).contains { !CharacterSet.whitespacesAndNewlines.contains(UnicodeScalar(ns.character(at: $0)) ?? " ") }
    }

    /// The start of the top-level quote blocks that end the mail (only blank text after and between them).
    func trailingQuote() -> Int? {
        var blocks: [(start: Int, end: Int)] = [], depth = 0, start = 0, i = 0
        while i < html.count {
            if html[i] == 0x3C {
                let tag = TextMap.tagName(html, i)
                if tag.name == "blockquote" {
                    if !tag.closing { if depth == 0 { start = i }; depth += 1 }
                    else if depth > 0 { depth -= 1; if depth == 0 { blocks.append((start, i)) } }
                }
            }
            i += 1
        }
        var first: Int?, after = html.count
        for b in blocks.reversed() {
            guard !hasText(b.end, after) else { break }
            first = b.start
            after = b.start
        }
        return first
    }

    /// From an offset back over blank space and the inline or block tags that open the line it is on
    /// (Outlook's divider <hr>, a <div>, <b>Von:</b>), so the fold starts with the line.
    func back(from offset: Int) -> Int {
        var o = offset
        while o > 0 {
            if let u = UnicodeScalar(html[o - 1]), CharacterSet.whitespacesAndNewlines.contains(u) { o -= 1; continue }
            if o >= 6, String(decoding: html[(o - 6)..<o], as: UTF16.self).lowercased() == "&nbsp;" { o -= 6; continue }
            guard html[o - 1] == 0x3E, let lt = (0..<(o - 1)).last(where: { html[$0] == 0x3C }) else { break }
            let tag = TextMap.tagName(html, lt)
            guard !tag.closing, TextMap.opensLine.contains(tag.name) else { break }
            o = lt
        }
        return o
    }

    static let skipped: Set<String> = ["head", "style", "script", "title", "xml", "noscript"]
    static let blocks: Set<String> = ["br", "p", "div", "hr", "tr", "li", "blockquote", "table", "h1", "h2", "h3", "h4", "h5", "h6", "pre"]
    static let opensLine: Set<String> = ["div", "p", "span", "font", "b", "strong", "i", "em", "u", "hr", "br", "a"]

    static func lower(_ u: UInt16) -> UInt16 { (0x41...0x5A).contains(u) ? u + 32 : u }

    /// The lower-cased name of the tag starting at `i` ("<div …" or "</div>").
    static func tagName(_ h: [UInt16], _ i: Int) -> (name: String, closing: Bool) {
        var j = i + 1
        let closing = j < h.count && h[j] == 0x2F
        if closing { j += 1 }
        var name: [UInt16] = []
        while j < h.count, let u = UnicodeScalar(h[j]), CharacterSet.alphanumerics.contains(u) { name.append(lower(h[j])); j += 1 }
        return (String(decoding: name, as: UTF16.self), closing)
    }

    static func entity(_ e: String) -> String? {
        switch e.lowercased() {
        case "nbsp": return " "
        case "lt": return "<"
        case "gt": return ">"
        case "amp": return "&"
        case "quot": return "\""
        case "apos": return "'"
        default:
            guard e.hasPrefix("#") else { return nil }
            let digits = e.dropFirst()
            let code = digits.first.map { $0 == "x" || $0 == "X" } == true ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
            return code.flatMap { UnicodeScalar($0) }.map { String(Character($0)) }
        }
    }
}
