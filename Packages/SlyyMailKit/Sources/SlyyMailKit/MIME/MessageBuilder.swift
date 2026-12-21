import Foundation

public struct OutgoingAttachment: Sendable, Hashable, Codable {
    public var filename: String
    public var mimeType: String
    public var data: Data

    public init(filename: String, mimeType: String, data: Data) {
        self.filename = filename
        self.mimeType = mimeType
        self.data = data
    }
}

/// An iMIP calendar part: sent both as text/calendar alternative and as invite.ics attachment (Outlook + Gmail + Apple read either).
public struct CalendarAttachment: Sendable, Hashable {
    public var method: String
    public var ics: String

    public init(method: String, ics: String) {
        self.method = method
        self.ics = ics
    }
}

public struct OutgoingMessage: Sendable {
    public var from: EmailAddress
    public var to: [EmailAddress]
    public var cc: [EmailAddress]
    public var bcc: [EmailAddress]
    public var subject: String
    public var text: String

    /// A subject is one line: line breaks and tabs become one space, runs collapse. Used by the Subject field and the sent header.
    public static func oneLine(_ s: String) -> String {
        guard s.unicodeScalars.contains(where: { CharacterSet.newlines.contains($0) || $0 == "\t" }) else { return s }
        return s.components(separatedBy: CharacterSet.newlines.union(CharacterSet(charactersIn: "\t")))
            .filter { !$0.isEmpty }.joined(separator: " ")
    }
    public var html: String?
    public var attachments: [OutgoingAttachment]
    public var calendar: CalendarAttachment?
    public var inReplyTo: String?
    public var references: [String]
    public var messageID: String
    public var date: Date
    /// Extra header fields (name → value), e.g. what a saved draft needs to reopen as it was; plain ASCII values.
    public var extraHeaders: [String: String] = [:]

    public init(from: EmailAddress, to: [EmailAddress], cc: [EmailAddress] = [], bcc: [EmailAddress] = [], subject: String, text: String, html: String? = nil, attachments: [OutgoingAttachment] = [], calendar: CalendarAttachment? = nil, inReplyTo: String? = nil, references: [String] = [], messageID: String? = nil, date: Date = Date()) {
        self.from = from
        self.to = to
        self.cc = cc
        self.bcc = bcc
        self.subject = subject
        self.text = text
        self.html = html
        self.attachments = attachments
        self.calendar = calendar
        self.inReplyTo = inReplyTo
        self.references = references
        self.messageID = messageID ?? OutgoingMessage.newMessageID(domain: from.domain)
        self.date = date
    }

    /// "<uuid@domain>"; pass a fixed `id` (e.g. a draft's) for a Message-ID that stays the same.
    public static func newMessageID(domain: String, id: UUID = UUID()) -> String {
        "<\(id.uuidString.lowercased())@\(domain.isEmpty ? "slyy.mail" : domain)>"
    }

    /// Everyone the SMTP server must deliver to (To + Cc + Bcc), de-duplicated.
    public var envelopeRecipients: [String] {
        var seen = Set<String>()
        return (to + cc + bcc).map(\.address).filter { seen.insert($0.lowercased()).inserted }
    }

    /// RFC 5322 bytes with CRLF line endings. Bcc only with `bcc` (the Drafts copy), never in what is sent.
    public func render(bcc withBcc: Bool = false) -> Data {
        var h = ["Date: \(RFC822Date.format(date))", "From: \(from.headerValue)"]
        for (name, list) in [("To", to), ("Cc", cc), ("Bcc", withBcc ? bcc : [])] where !list.isEmpty {
            h.append("\(name): \(list.map(\.headerValue).joined(separator: ",\r\n "))")
        }
        h.append("Subject: \(EncodedWord.encodeIfNeeded(Self.oneLine(subject)))")
        h.append("Message-ID: \(messageID)")
        if let inReplyTo { h.append("In-Reply-To: \(inReplyTo)") }
        if !references.isEmpty { h.append("References: \(references.joined(separator: "\r\n "))") }
        h.append("MIME-Version: 1.0")
        h.append("User-Agent: Slyy Mailr")
        for (name, value) in extraHeaders.sorted(by: { $0.key < $1.key }) where !value.contains("\r") && !value.contains("\n") {
            h.append("\(name): \(value)")
        }

        return Data((h.joined(separator: "\r\n") + "\r\n" + renderBody()).utf8)
    }

    private func boundary() -> String { "=_slyy_\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))" }

    /// Returns "Content-Type...\r\n\r\nbody" for the whole MIME body.
    private func renderBody() -> String {
        let textPart = leaf(type: "text/plain; charset=utf-8", encoding: "quoted-printable", body: QuotedPrintable.encode(text))
        var alternatives = [textPart]
        if let html {
            alternatives.append(leaf(type: "text/html; charset=utf-8", encoding: "quoted-printable", body: QuotedPrintable.encode(html)))
        }
        if let calendar {
            alternatives.append(leaf(type: "text/calendar; charset=utf-8; method=\(calendar.method)", encoding: "base64", body: Base64Lines.encode(Data(calendar.ics.utf8))))
        }
        let core = alternatives.count == 1 ? textPart : multipart("alternative", alternatives)

        var mixed: [String] = []
        if let calendar {
            mixed.append(leaf(
                type: "application/ics; name=\"invite.ics\"", encoding: "base64", body: Base64Lines.encode(Data(calendar.ics.utf8)),
                disposition: "attachment; filename=\"invite.ics\""
            ))
        }
        for a in attachments {
            let name = parameterValue(a.filename)
            mixed.append(leaf(
                type: "\(a.mimeType); name=\(name)", encoding: "base64", body: Base64Lines.encode(a.data),
                disposition: "attachment; filename=\(name)"
            ))
        }
        if mixed.isEmpty { return core }
        return multipart("mixed", [core] + mixed)
    }

    private func leaf(type: String, encoding: String, body: String, disposition: String? = nil) -> String {
        var s = "Content-Type: \(type)\r\nContent-Transfer-Encoding: \(encoding)\r\n"
        if let disposition { s += "Content-Disposition: \(disposition)\r\n" }
        return s + "\r\n" + body
    }

    private func multipart(_ sub: String, _ parts: [String]) -> String {
        let b = boundary()
        var s = "Content-Type: multipart/\(sub); boundary=\"\(b)\"\r\n\r\n"
        for p in parts { s += "--\(b)\r\n\(p)\r\n" }
        return s + "--\(b)--\r\n"
    }

    /// Quoted ASCII filename, or an RFC 2047 encoded word for non-ASCII names (widely supported by mail clients).
    private func parameterValue(_ name: String) -> String {
        let safe = name.replacingOccurrences(of: "\"", with: "'").replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
        if safe.unicodeScalars.allSatisfy(\.isASCII) { return "\"\(safe)\"" }
        return "\"=?UTF-8?B?\(Data(safe.utf8).base64EncodedString())?=\""
    }
}

public enum ReplyKind {
    case reply, replyAll, forward
}

public extension ParsedMessage {
    /// "On <date>, <sender> wrote:" for a reply; the forwarded-message header block for a forward.
    func quoteIntro(_ kind: ReplyKind) -> String {
        let when = date.map { DateFormatter.localizedString(from: $0, dateStyle: .medium, timeStyle: .short) } ?? ""
        let who = from.first?.displayValue ?? ""
        if kind == .forward {
            return "---------- Forwarded message ----------\nFrom: \(who)\nDate: \(when)\nSubject: \(subject)\nTo: \(to.map(\.displayValue).joined(separator: ", "))"
        }
        return "On \(when), \(who) wrote:"
    }

    /// The original as HTML for the reply's or forward's HTML part (nil for a text-only mail or a quoted selection).
    func htmlQuote(_ kind: ReplyKind) -> String? {
        guard let htmlBody, !htmlBody.isEmpty else { return nil }
        return HTMLText.fromPlain("\n" + quoteIntro(kind)) + HTMLText.quoteBlock(htmlBody)
    }

    /// Prepares a reply/forward draft: recipients, subject prefix, threading headers, quote; my addresses (aliases) stay out of Reply all.
    func draft(_ kind: ReplyKind, me: EmailAddress, myAddresses: Set<String>) -> OutgoingMessage {
        let sender = replyTo.isEmpty ? from : replyTo
        var to: [EmailAddress] = []
        var cc: [EmailAddress] = []
        switch kind {
        case .reply:
            to = sender
        case .replyAll:
            let mine = myAddresses.union([me.address.lowercased()])
            to = sender.filter { !mine.contains($0.address.lowercased()) }
            var seen = Set(to.map { $0.address.lowercased() })
            to += self.to.filter { a in !mine.contains(a.address.lowercased()) && seen.insert(a.address.lowercased()).inserted }
            cc = self.cc.filter { a in !mine.contains(a.address.lowercased()) && seen.insert(a.address.lowercased()).inserted }
            if to.isEmpty && cc.isEmpty { to = sender } // only I was involved: reply to the sender
        case .forward:
            break
        }
        // "SV: x" / "Antw: x" → "Re: x", "WG: x" → "Fwd: x"
        let newSubject = kind == .forward ? "Fwd: " + MessageThreads.stripPrefixes(subject, MessageThreads.forwardPrefixes)
                                          : "Re: " + MessageThreads.stripPrefixes(subject, MessageThreads.replyPrefixes)
        // Below the intro: a forward's text after an empty line, a reply's quoted line by line.
        let lines = plainText.split(separator: "\n", omittingEmptySubsequences: false)
        let quote = kind == .forward ? "\n" + plainText : lines.map { "> \($0)" }.joined(separator: "\n")
        var msg = OutgoingMessage(from: me, to: to, cc: cc, subject: newSubject,
                                  text: "\n\n" + quoteIntro(kind) + "\n" + quote)
        if kind == .forward {
            msg.attachments = files.map(\.outgoing)
        } else {
            msg.inReplyTo = messageID
            msg.references = references + [messageID].compactMap { $0 }
        }
        return msg
    }
}

public extension ParsedMessage {
    /// The message reduced to a text selection, for a reply or forward of just that part: the selection becomes the whole text, with no
    /// HTML, attachments or invitations. An empty (or whitespace-only) selection leaves the message as it is.
    func quoting(_ selection: String) -> ParsedMessage {
        let trimmed = selection.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return self }
        var copy = self
        copy.textBody = trimmed
        copy.htmlBody = nil
        copy.attachments = []
        copy.pendingAttachments = [] // nothing of the rest goes out: no full fetch needed
        copy.calendarParts = []
        return copy
    }
}

/// "[text](https://…)" links written in plain text (⌘K in the writer).
public enum LinkMarkup {
    static let pattern = "\\[([^\\]\\n]{1,200})\\]\\((https?://[^\\s)]+)\\)"
    static let regex = NSRegularExpression(constant: pattern)
    private static let whole = NSRegularExpression(constant: "^" + pattern + "$")

    static func parse(_ s: String) -> (text: String, url: String)? {
        guard let m = whole.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              let t = Range(m.range(at: 1), in: s), let u = Range(m.range(at: 2), in: s) else { return nil }
        return (String(s[t]), String(s[u]))
    }

    /// For the plain-text part: "text (https://…)".
    public static func toPlain(_ text: String) -> String { regex.replacing(in: text, with: "$1 ($2)") }

    /// ⌘K in the writer: the selected words as a Markdown link, and where the cursor goes (UTF-16 offset from the start of the insert). No
    /// address: the cursor waits between the round brackets to type it; an address but no words: between the square brackets; both: right
    /// after the link. The words are cleaned so the link stays a link: "]" and line breaks become spaces, at most 200 code points.
    public static func wrap(_ words: String, address: String?) -> (text: String, cursor: Int) {
        var label = "", scalars = 0 // the link pattern counts code points
        for c in words.map({ $0 == "]" || $0.isNewline ? " " : $0 }) {
            scalars += c.unicodeScalars.count
            if scalars > 200 { break }
            label.append(c)
        }
        let text = "[\(label)](\(address ?? ""))"
        let n = text.utf16.count
        guard let address, !address.isEmpty else { return (text, n - 1) }
        return (text, label.isEmpty ? 1 : n)
    }

    /// A web address the user typed or pasted, completed with https:// when it has none.
    public static func normalizedURL(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, !s.contains(" ") else { return nil }
        if !s.lowercased().hasPrefix("http://") && !s.lowercased().hasPrefix("https://") { s = "https://" + s }
        guard let u = URL(string: s), let host = u.host, host.contains(".") else { return nil }
        return s
    }
}

/// A saved draft's text is my text plus the quoted original; reopening splits them again, so the quote is shown and sent apart from my text
/// (not in my colour). The split is at the first quote intro: "On … wrote:" (Mailr's own), "Am … schrieb …:" or a "Forwarded message" line.
public enum QuoteSplit {
    /// Paste as Quotation (⇧⌘V): a copied snippet as "> " lines ("> >" nests an already quoted line).
    public static func quoted(_ snippet: String) -> String {
        let text = snippet.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "" : text.components(separatedBy: "\n").map { $0.isEmpty ? ">" : $0.hasPrefix(">") ? ">" + $0 : "> " + $0 }.joined(separator: "\n")
    }

    static let intro = try! NSRegularExpression(
        pattern: #"^(On .+ wrote:|Am .+ schrieb .*:|-{5,} ?Forwarded message ?-{5,})\s*$"#, options: [.anchorsMatchLines, .caseInsensitive])

    public static func split(_ text: String) -> (mine: String, quote: String) {
        let ns = text as NSString
        guard let m = intro.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return (text, "") }
        let mine = ns.substring(to: m.range.location).replacingOccurrences(of: #"\n+$"#, with: "\n", options: .regularExpression)
        return (mine, "\n\n" + ns.substring(from: m.range.location))
    }
}

public enum HTMLText {
    /// HTML → readable text for quotes, plain alternatives and the assistant: no markup, comments, styles or
    /// scripts; the HTML source's own line breaks and indentation are just spaces; <br> is one line break,
    /// a paragraph two; list items get "- "; entities (named and numeric) are decoded; invisible characters go.
    public static func toPlain(_ html: String) -> String {
        var s = bodyContent(plainDropped.replacing(in: comment.replacing(in: html, with: ""), with: ""))
        for (rx, template) in plainLayout { s = rx.replacing(in: s, with: template) }
        s = decodeEntities(s)
        // Zero-width and other invisible characters (common in newsletters), soft hyphens.
        s = s.unicodeScalars.filter { !["\u{200B}", "\u{200C}", "\u{200D}", "\u{2060}", "\u{FEFF}", "\u{034F}", "\u{00AD}"].contains($0) }
            .map(String.init).joined()
        s = s.replacingOccurrences(of: "\u{00A0}", with: " ")
        let lines = s.components(separatedBy: "\n").map { line in
            spaces.replacing(in: line, with: " ").trimmingCharacters(in: .whitespaces)
        }
        s = blankLines.replacing(in: lines.joined(separator: "\n"), with: "\n\n")
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let comment = NSRegularExpression(constant: "(?s)<!--.*?-->")
    private static let body = NSRegularExpression(constant: "(?is)<body\\b[^>]*>(.*)</body\\s*>")
    private static let plainDropped = NSRegularExpression(constant: "(?is)<(script|style|head|title|xml|svg|noscript)\\b[^>]*>.*?</\\1\\s*>")
    private static let plainLayout: [(NSRegularExpression, String)] = [
        ("[ \\t\\r\\n\\f]+", " "),                                  // source whitespace is not layout
        ("(?i)<br\\s*/?>", "\n"),
        ("(?i)</?p\\b[^>]*>", "\n\n"),
        ("(?i)<li\\b[^>]*>", "\n- "),
        ("(?i)</?(div|tr|table|tbody|thead|ul|ol|h[1-6]|blockquote|section|article|header|footer|center|hr)\\b[^>]*>", "\n"),
        ("(?i)</t[dh]\\s*>", " "),
        ("<[^>]+>", ""),
    ].map { (NSRegularExpression(constant: $0.0), $0.1) }
    private static let spaces = NSRegularExpression(constant: " {2,}")
    private static let blankLines = NSRegularExpression(constant: "\n{3,}")
    private static let entity = NSRegularExpression(constant: "&(#[0-9]{1,7}|#[xX][0-9a-fA-F]{1,6}|[A-Za-z][A-Za-z0-9]{1,7});")
    private static let quoteDropped = NSRegularExpression(constant: "(?is)<(script|style|head|title|xml|noscript|form|iframe|object|embed)\\b[^>]*>.*?</\\1\\s*>")
    private static let quoteTags = NSRegularExpression(constant: "(?is)</?(html|body|meta|link|base|input|button|script|style)\\b[^>]*>")
    private static let eventHandlers = NSRegularExpression(constant: "(?i)\\s+on[a-z]+\\s*=\\s*(\"[^\"]*\"|'[^']*'|[^\\s>]+)")
    private static let bareURL = NSRegularExpression(constant: "(https?://[^\\s<>\"\u{2}]+[^\\s<>\"\u{2}.,;:!?)])")

    /// The content of <body>, or the whole text when it has none.
    private static func bodyContent(_ s: String) -> String {
        guard let m = body.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)), let r = Range(m.range(at: 1), in: s) else { return s }
        return String(s[r])
    }

    /// &amp; &nbsp; &#8217; &#x2019; … → characters (unknown names stay as they are).
    public static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        let named: [String: String] = [
            "nbsp": "\u{00A0}", "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "#39": "'",
            "ndash": "–", "mdash": "—", "hellip": "…", "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”", "sbquo": "‚", "bdquo": "„",
            "laquo": "«", "raquo": "»", "bull": "•", "middot": "·", "copy": "©", "reg": "®", "trade": "™", "euro": "€", "deg": "°",
            "auml": "ä", "ouml": "ö", "uuml": "ü", "Auml": "Ä", "Ouml": "Ö", "Uuml": "Ü", "szlig": "ß", "eacute": "é", "egrave": "è",
            "zwnj": "\u{200C}", "zwj": "\u{200D}", "shy": "\u{00AD}", "times": "×", "para": "¶", "sect": "§",
        ]
        let ns = text as NSString
        var out = ""
        var last = 0
        for m in entity.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let name = ns.substring(with: m.range(at: 1))
            let rep = if name.hasPrefix("#x") || name.hasPrefix("#X") {
                UInt32(name.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
            } else if name.hasPrefix("#") {
                named[name] ?? UInt32(name.dropFirst()).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
            } else { named[name] }
            out += rep ?? ns.substring(with: m.range)
            last = m.range.location + m.range.length
        }
        out += ns.substring(from: last)
        return out
    }

    /// The original HTML for quoting inside a reply or forward: the body's content only, without scripts, styles,
    /// comments, forms or event handlers, in a cite blockquote.
    public static func quoteBlock(_ html: String) -> String {
        var s = bodyContent(quoteDropped.replacing(in: comment.replacing(in: html, with: ""), with: ""))
        s = eventHandlers.replacing(in: quoteTags.replacing(in: s, with: ""), with: "")
        return "<blockquote type=\"cite\" style=\"margin:0 0 0 .8ex;border-left:1px solid #ccc;padding-left:1ex\">\(s)</blockquote>"
    }

    public static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// Plain text → simple HTML with clickable links (used for display of text-only mail).
    /// "[text](https://…)" (inserted with ⌘K in the writer) becomes a link labelled "text".
    /// `quoteColor`: the colour of "> " blocks (a pasted snippet of the original stays in the normal colour
    /// inside a coloured reply). `markdown` (my text in the writer): also **bold**, *italic*, `code`, ``` code blocks, lists and
    /// # headings (see `markdownInline`, `markdownBlocks`); mail received as text is shown as it was written.
    public static func fromPlain(_ text: String, quoteColor: String = "inherit", markdown: Bool = false) -> String {
        var parked: [String] = []
        // Code, links and addresses are parked as placeholders, so later rules (bare URLs, emphasis) don't touch them.
        func park(_ html: String) -> String { parked.append(html); return "\u{2}\(parked.count - 1)\u{2}" }
        var s = escape(text)
        if markdown {
            s = codeFence.replacing(in: s) { park("<pre style=\"margin:0\"><code>\($0[1].dropLast())</code></pre>") }
            s = codeSpan.replacing(in: s) { park("<code>\($0[1])</code>") }
        }
        s = LinkMarkup.regex.replacing(in: s) { park("<a href=\"\($0[2])\">\($0[1])</a>") }
        s = bareURL.replacing(in: s) { park("<a href=\"\($0[1])\">\($0[1])</a>") }
        if markdown { for (rx, tag) in emphasis { s = rx.replacing(in: s) { "<\(tag)>\($0[1])</\(tag)>" } } }
        // Line breaks as <br>, not only through white-space:pre-wrap: Outlook and others drop that style when they
        // quote or forward a mail, and all lines then ran into one paragraph. pre-wrap stays for runs of spaces.
        s = quoteBlocks(s, color: quoteColor, render: markdown ? markdownBlocks : { $0.joined(separator: "\n") })
            .replacingOccurrences(of: "\n", with: "<br>")
        func unpark(_ t: String) -> String { placeholder.replacing(in: t) { unpark(parked[Int($0[1])!]) } }
        return "<div style=\"white-space:pre-wrap\">\(unpark(s))</div>"
    }

    /// Bare http(s) addresses in the text of an HTML mail become links, as in text mail (senders often write them
    /// without <a>). Tags, comments, links and the insides of <head>, <style> and <script> stay as they are.
    public static func linkify(_ html: String) -> String {
        htmlTextURL.replacing(in: html) { $0[1].isEmpty ? "<a href=\"\($0[3])\">\($0[3])</a>" : $0[1] }
    }

    private static let htmlTextURL = NSRegularExpression(
        constant: "(?i)(<(head|style|script|a)\\b[\\s\\S]*?</\\2\\s*>|<!--[\\s\\S]*?-->|<[^>]*>)|" + bareURL.pattern)
    private static let placeholder = NSRegularExpression(constant: "\u{2}([0-9]+)\u{2}")
    private static let codeSpan = NSRegularExpression(constant: "`([^`\n]+)`")
    /// A ``` line, the lines up to the next ``` line (as they are: no Markdown, no links), that line and its break.
    private static let codeFence = NSRegularExpression(constant: "(?m)^[ \t]*```[^`\n]*\n((?:.*\n)*?)[ \t]*```[ \t]*$\n?")
    /// On escaped text, within one line. A marker opens only after a non-letter and closes only before one, so
    /// snake_case, file_name and 2*3*4 stay as they are; "* " (a bullet, or a lone asterisk) is never emphasis.
    private static let emphasis: [(NSRegularExpression, String)] = [
        ("(?<![\\p{L}\\p{N}*])\\*\\*(?![\\s*])([^\\n]*?[^\\s*])\\*\\*(?![\\p{L}\\p{N}*])", "strong"),
        ("(?<![\\p{L}\\p{N}_])__(?![\\s_])([^\\n]*?[^\\s_])__(?![\\p{L}\\p{N}_])", "strong"),
        ("(?<![\\p{L}\\p{N}*])\\*(?![\\s*])([^\\n*]*?[^\\s*])\\*(?![\\p{L}\\p{N}*])", "em"),
        ("(?<![\\p{L}\\p{N}_])_(?![\\s_])([^\\n_]*?[^\\s_])_(?![\\p{L}\\p{N}_])", "em"),
    ].map { (NSRegularExpression(constant: $0.0), $0.1) }
    private static let heading = NSRegularExpression(constant: "^(#{1,4}) +(\\S.*)$")
    private static let listItem = NSRegularExpression(constant: "^(?:([-*+])|([0-9]{1,3})[.)]) +(\\S.*)$")

    /// Lines → HTML: "# " … "#### " headings (small, inline-styled for mail programs; the blank line next to one is
    /// its margin), "- " / "* " / "+ " and "1. " / "1) " lines as lists (consecutive lines; anything else ends one).
    /// Lists have no margins, so the lines around them keep their spacing; other lines stay lines.
    static func markdownBlocks(_ lines: [String]) -> String {
        var out = "", run: [String] = [], list: (tag: String, start: String, items: String)?, afterHeading = false
        func block(_ html: String) {
            if let l = list { list = nil; block("<\(l.tag)\(l.start) style=\"margin:0;padding-left:1.5em\">\(l.items)</\(l.tag)>") }
            if !run.isEmpty { out += run.joined(separator: "\n") + "\n"; run = [] } // the line before ends with a break
            out += html
        }
        for line in lines {
            let g = heading.groups(line), item = listItem.groups(line)
            if let g {
                if run.last == "" { run.removeLast() }
                let n = g[1].count, size = [20, 17, 15, 14][n - 1]
                block("<h\(n) style=\"font-size:\(size)px;margin:0.6em 0 0.3em\">\(g[2])</h\(n)>")
                afterHeading = true
                continue
            }
            defer { afterHeading = false }
            if let item {
                let tag = item[1].isEmpty ? "ol" : "ul", start = Int(item[2]) ?? 1
                if list?.tag != tag { block(""); list = (tag, start > 1 ? " start=\"\(start)\"" : "", "") }
                list!.items += "<li>\(item[3])</li>"
            } else if !(afterHeading && line.isEmpty) {
                if list != nil { block("") }
                run.append(line)
            }
        }
        if list != nil { block("") }
        return out + run.joined(separator: "\n")
    }

    /// "> " lines (escaped "&gt;") as quote blocks with a left line; ">>" nests. Mailers show blocks; plain text keeps "> ".
    static func quoteBlocks(_ escaped: String, color: String = "inherit", render: ([String]) -> String = { $0.joined(separator: "\n") }) -> String {
        let open = "<blockquote style=\"margin:0 0 0 2px;border-left:2px solid #c8c8c8;padding-left:10px;color:\(color)\">"
        var groups: [(depth: Int, lines: [String])] = []
        for raw in escaped.components(separatedBy: "\n") {
            var line = Substring(raw)
            var depth = 0
            while true {
                let trimmed = line.drop(while: { $0 == " " })
                guard trimmed.hasPrefix("&gt;") else { break }
                depth += 1
                line = trimmed.dropFirst(4)
            }
            if depth > 0, line.hasPrefix(" ") { line = line.dropFirst() }
            let text = depth > 0 ? String(line) : raw
            if let last = groups.last, last.depth == depth {
                groups[groups.count - 1].lines.append(text)
            } else { groups.append((depth, [text])) }
        }
        guard groups.contains(where: { $0.depth > 0 }) else { return render(groups.flatMap(\.lines)) }
        var out = ""
        var current = 0
        for g in groups {
            if g.depth > current {
                // A <br> right before a block shows no line: the blank line before a quote needs a second one.
                if out.hasSuffix("\n") { out += "\n" }
                out += String(repeating: open, count: g.depth - current)
            }
            if g.depth < current { out += String(repeating: "</blockquote>", count: current - g.depth) }
            current = g.depth
            out += render(g.lines)
        }
        out += String(repeating: "</blockquote>", count: current)
        return out
    }
}

extension NSRegularExpression {
    /// A pattern written in the code: a typo is a programming error caught by the tests.
    convenience init(constant pattern: String) { try! self.init(pattern: pattern) }

    /// Every match replaced by `template` ($0, $1 … for the groups), like String.replacingOccurrences(options: .regularExpression).
    func replacing(in s: String, with template: String) -> String {
        stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: template)
    }

    /// Every match replaced by what `f` makes of its groups ([0] the whole match; "" for a group that didn't take part).
    func replacing(in s: String, using f: ([String]) -> String) -> String {
        let ns = s as NSString
        var out = "", last = 0
        for m in matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            out += f((0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) })
            last = NSMaxRange(m.range)
        }
        return out + ns.substring(from: last)
    }

    /// The groups of a match of the whole string, or nil.
    func groups(_ s: String) -> [String]? {
        let ns = s as NSString
        guard let m = firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }
    }
}
