import XCTest
@testable import SlyyMailKit

final class MIMETests: XCTestCase {
    func testEncodedWords() {
        XCTAssertEqual(EncodedWord.decode("=?utf-8?Q?Gr=C3=BC=C3=9Fe_aus_Bayreuth?="), "Grüße aus Bayreuth")
        XCTAssertEqual(EncodedWord.decode("=?ISO-8859-1?Q?M=FCller?= <m@x.de>"), "Müller <m@x.de>")
        XCTAssertEqual(EncodedWord.decode("=?UTF-8?B?SGFsbG8=?= =?UTF-8?B?IFdlbHQ=?="), "Hallo Welt")
        XCTAssertEqual(EncodedWord.decode("plain text"), "plain text")
        let enc = EncodedWord.encodeIfNeeded("Angebot für Öffis – Wärmepumpe")
        XCTAssertTrue(enc.hasPrefix("=?UTF-8?B?"))
        XCTAssertEqual(EncodedWord.decode(enc.replacingOccurrences(of: "\r\n", with: "")), "Angebot für Öffis – Wärmepumpe")
    }

    func testQuotedPrintableRoundTrip() {
        let text = "Grüße,\nLine with = sign and a very long line that definitely exceeds the seventy-six character limit of QP.\nEnd. "
        let enc = QuotedPrintable.encode(text)
        XCTAssertTrue(enc.split(separator: "\r\n").allSatisfy { $0.count <= 76 })
        let dec = String(decoding: QuotedPrintable.decode(Data(enc.utf8)), as: UTF8.self)
        XCTAssertEqual(dec, text.replacingOccurrences(of: "\n", with: "\r\n"))
    }

    func testAddressList() {
        let list = EmailAddress.parseList("\"Müller, Hans\" <hans@slyy.ai>, bob@example.com, =?utf-8?Q?J=C3=BCrgen?= <j@x.de>, Team <team@x.de>")
        XCTAssertEqual(list.count, 4)
        XCTAssertEqual(list[0].name, "Müller, Hans")
        XCTAssertEqual(list[0].address, "hans@slyy.ai")
        XCTAssertEqual(list[1].address, "bob@example.com")
        XCTAssertEqual(list[2].name, "Jürgen")
        XCTAssertEqual(EmailAddress(name: "Müller, Hans", address: "h@x.de").headerValue.hasPrefix("=?UTF-8?B?"), true)
        XCTAssertEqual(EmailAddress(name: "Doe, John", address: "j@x.de").headerValue, "\"Doe, John\" <j@x.de>")
    }

    func testDates() {
        let d = RFC822Date.parse("Thu, 26 Nov 2026 16:40:00 +0100")
        XCTAssertEqual(d, ISO8601DateFormatter().date(from: "2026-11-26T15:40:00Z"))
        XCTAssertNotNil(RFC822Date.parse("26 Nov 2026 16:40:00 +0100 (CET)"))
        XCTAssertNotNil(RFC822Date.parse(RFC822Date.format(Date())))
    }

    /// CR10: the formatters are cached now; results must stay exactly as before, also concurrently.
    func testCachedDateFormattersKeepResults() {
        let samples: [(String, TimeInterval?)] = [
            ("Thu, 26 Nov 2026 16:40:00 +0100", 1_795_707_600),
            ("26 Nov 2026 16:40:00 +0100 (CET)", 1_795_707_600),
            ("Thu, 26 Nov 2026 16:40 +0100", 1_795_707_600),
            ("26 Nov 2026 16:40 -0500", 1_795_729_200),
            ("Thu, 26 Nov 26 16:40:00 +0000", -61_318_365_600), // year 26 AD: the 4-digit pattern matches first (existing behaviour)
            ("Thu, 26 Nov 2026 15:40:00 GMT", 1_795_707_600),
            ("  Thu,  26 Nov 2026 16:40:00 +0100\r\n", 1_795_707_600),
            ("not a date", nil),
        ]
        let d = Date(timeIntervalSince1970: 1_795_707_600)
        DispatchQueue.concurrentPerform(iterations: 64) { i in
            for (raw, want) in samples { XCTAssertEqual(RFC822Date.parse(raw)?.timeIntervalSince1970, want, raw) }
            let tz = i % 2 == 0 ? TimeZone(identifier: "Europe/Berlin")! : TimeZone(secondsFromGMT: -18000)!
            XCTAssertEqual(RFC822Date.format(d, timeZone: tz), i % 2 == 0 ? "Thu, 26 Nov 2026 16:40:00 +0100" : "Thu, 26 Nov 2026 10:40:00 -0500")
        }
        XCTAssertEqual(MailAssistant.date("2026-11-26T15:40:00Z", timeZone: berlin)?.0, d)
        XCTAssertEqual(MailAssistant.date("2026-11-26T15:40:00.000Z", timeZone: berlin)?.0, d)
        XCTAssertEqual(MailAssistant.date("2026-11-26T16:40", timeZone: berlin)?.0, d)
        XCTAssertEqual(MailAssistant.iso.string(from: d), "2026-11-26T15:40:00Z")
    }

    func testInlineImagesResolveWholeCIDsOnly() {
        // image1 must not match inside image10 (regression: substring replacement).
        let raw = """
        Content-Type: multipart/related; boundary="RR"\r
        \r
        --RR\r
        Content-Type: text/html; charset=utf-8\r
        \r
        <img src="cid:image1"><img src='cid:image10'><div style="background:url(CID:image10)"></div><img src=cid:image1 alt=x><img src="cid:missing">\r
        --RR\r
        Content-Type: image/png\r
        Content-ID: <image1>\r
        Content-Transfer-Encoding: base64\r
        \r
        AQID\r
        --RR\r
        Content-Type: image/gif\r
        Content-ID: <image10>\r
        Content-Transfer-Encoding: base64\r
        \r
        CgsM\r
        --RR--\r
        """
        let m = ParsedMessage(data: Data(raw.utf8))
        let html = InlineImages.resolve(m.htmlBody ?? "", attachments: m.attachments)
        let one = "data:image/png;base64,AQID"
        let ten = "data:image/gif;base64,CgsM"
        XCTAssertEqual(html, "<img src=\"\(one)\"><img src='\(ten)'><div style=\"background:url(\(ten))\"></div><img src=\(one) alt=x><img src=\"cid:missing\">")

        // Content-ID with brackets, percent-encoded reference, and no false match on "acid:".
        let a = Attachment(id: 0, filename: "a b", mimeType: "image/png", data: Data([1]), contentID: "<a b@x>")
        XCTAssertEqual(InlineImages.resolve("<img src=\"cid:a%20b@x\"> acid:a b@x", attachments: [a]),
                       "<img src=\"data:image/png;base64,AQ==\"> acid:a b@x")
    }

    func testMultipartParsing() {
        let raw = """
        From: =?utf-8?Q?J=C3=BCrgen?= <j@example.com>\r
        Message-ID: <abc@example.com>\r
        Content-Type: multipart/mixed; boundary="XX"\r
        \r
        preamble\r
        --XX\r
        Content-Type: multipart/alternative; boundary="YY"\r
        \r
        --YY\r
        Content-Type: text/plain; charset=iso-8859-1\r
        Content-Transfer-Encoding: quoted-printable\r
        \r
        Gr=FC=DFe\r
        --YY\r
        Content-Type: text/html; charset=utf-8\r
        \r
        <p>Grüße</p>\r
        --YY--\r
        --XX\r
        Content-Type: application/pdf; name*=UTF-8''Rechnung%20M%C3%A4rz.pdf\r
        Content-Disposition: attachment\r
        Content-Transfer-Encoding: base64\r
        \r
        JVBERi0xLjQK\r
        --XX--\r
        """
        let m = ParsedMessage(data: Data(raw.utf8))
        XCTAssertEqual(m.from.first?.name, "Jürgen")
        XCTAssertEqual(m.textBody, "Grüße")
        XCTAssertEqual(m.htmlBody, "<p>Grüße</p>")
        XCTAssertEqual(m.attachments.count, 1)
        XCTAssertEqual(m.attachments.first?.filename, "Rechnung März.pdf")
        XCTAssertEqual(String(decoding: m.attachments.first!.data, as: UTF8.self), "%PDF-1.4\n")
        XCTAssertEqual(m.messageID, "<abc@example.com>")
    }

    func testTextBodyHasLineFeedsOnly() { // a CR left from CRLF was a second line break in HTML and hid the signature
        let m = ParsedMessage(data: Data("Content-Type: text/plain\r\n\r\nHi,\r\n\r\nA\rB\r\n-- \r\nAshant\r\n".utf8))
        XCTAssertEqual(m.textBody, "Hi,\n\nA\nB\n-- \nAshant\n")
        XCTAssertEqual(HTMLText.splitSignature(m.plainText).signature, "-- \nAshant\n")
    }

    func testBuildAndReparse() {
        var msg = OutgoingMessage(
            from: EmailAddress(name: "Alice Ä", address: "alice@example.com"), to: [EmailAddress(address: "bob@example.com")],
            bcc: [EmailAddress(address: "secret@example.com")], subject: "Einladung: Planung", text: "Hallo Bob,\n.\nbis morgen",
            html: "<p>Hallo Bob</p>",
            attachments: [OutgoingAttachment(filename: "Ängebot.pdf", mimeType: "application/pdf", data: Data("PDF".utf8))]
        )
        msg.calendar = CalendarAttachment(method: "REQUEST", ics: "BEGIN:VCALENDAR\r\nEND:VCALENDAR\r\n")
        let data = msg.render()
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("secret@example.com"), "Bcc must not be in headers")
        XCTAssertEqual(msg.envelopeRecipients, ["bob@example.com", "secret@example.com"])
        let parsed = ParsedMessage(data: data)
        XCTAssertEqual(parsed.subject, "Einladung: Planung")
        XCTAssertEqual(parsed.from.first?.name, "Alice Ä")
        XCTAssertEqual(parsed.textBody, "Hallo Bob,\n.\nbis morgen")
        XCTAssertEqual(parsed.htmlBody, "<p>Hallo Bob</p>")
        XCTAssertEqual(parsed.calendarParts.count, 2) // inline alternative + invite.ics attachment
        XCTAssertTrue(parsed.attachments.contains { $0.filename == "Ängebot.pdf" })
    }

    func testDraftCopyKeepsBccSentMailDoesNot() {
        let msg = OutgoingMessage(from: EmailAddress(address: "a@x.de"), to: [EmailAddress(address: "b@x.de")],
                                  bcc: [EmailAddress(name: "Geheim Ö", address: "s@x.de")], subject: "Entwurf", text: "Hi")
        XCTAssertFalse(String(decoding: msg.render(), as: UTF8.self).contains("Bcc:"), "sent mail: no Bcc header")
        let draft = msg.render(bcc: true)
        XCTAssertTrue(String(decoding: draft, as: UTF8.self).contains("\r\nBcc: "))
        let parsed = ParsedMessage(data: draft)
        XCTAssertEqual(parsed.bcc.map(\.address), ["s@x.de"])
        XCTAssertEqual(parsed.bcc.first?.name, "Geheim Ö")
        XCTAssertEqual(ParsedMessage(data: msg.render()).bcc, [])
        XCTAssertEqual(msg.envelopeRecipients, ["b@x.de", "s@x.de"])
    }

    func testReplyDraft() {
        let raw = "From: Bob <bob@example.com>\r\nTo: alice@example.com, carol@example.com\r\nCc: dave@example.com\r\nSubject: Plan\r\nMessage-ID: <m1@x>\r\n\r\nHi\r\n"
        let m = ParsedMessage(data: Data(raw.utf8))
        let me = EmailAddress(address: "alice@example.com")
        let r = m.draft(.replyAll, me: me, myAddresses: [])
        XCTAssertEqual(r.subject, "Re: Plan")
        XCTAssertEqual(r.to.map(\.address), ["bob@example.com", "carol@example.com"])
        XCTAssertEqual(r.cc.map(\.address), ["dave@example.com"])
        XCTAssertEqual(r.inReplyTo, "<m1@x>")
        XCTAssertTrue(r.text.contains("> Hi"))
        XCTAssertEqual(m.draft(.forward, me: me, myAddresses: []).subject, "Fwd: Plan")
    }

    /// CR30: replying and threading strip the same prefixes, so "SV: x" is answered with "Re: x".
    func testReplySubjectUsesThreadingPrefixes() {
        func draft(_ subject: String, _ kind: ReplyKind) -> String {
            let m = ParsedMessage(data: Data("From: bob@example.com\r\nSubject: \(subject)\r\n\r\nHi\r\n".utf8))
            return m.draft(kind, me: EmailAddress(address: "me@example.com"), myAddresses: []).subject
        }
        for s in ["SV: x", "Antw: x", "VS: x", "AW: x", "Re: x", "Re[2]: x", "re: AW: x"] {
            XCTAssertEqual(draft(s, .reply), "Re: x", s)
            XCTAssertEqual(MessageThreads.baseSubject(s), "x", s)
        }
        XCTAssertEqual(draft("Fwd: x", .reply), "Re: Fwd: x")
        for s in ["WG: x", "Fw: x", "Fwd: x"] { XCTAssertEqual(draft(s, .forward), "Fwd: x", s) }
        XCTAssertEqual(draft("Re: x", .forward), "Fwd: Re: x")
    }

    func testQuotingSelection() {
        var out = OutgoingMessage(from: EmailAddress(address: "bob@example.com"), to: [EmailAddress(address: "alice@example.com")],
                                  subject: "Plan", text: "First line\nSecond line\nThird line", html: "<p>First line</p><p>Second line</p>",
                                  attachments: [OutgoingAttachment(filename: "plan.pdf", mimeType: "application/pdf", data: Data("PDF".utf8))])
        out.messageID = "<m2@x>"
        out.calendar = CalendarAttachment(method: "REQUEST", ics: "BEGIN:VCALENDAR\r\nEND:VCALENDAR\r\n")
        let m = ParsedMessage(data: out.render())
        let me = EmailAddress(address: "alice@example.com")
        XCTAssertFalse(m.attachments.isEmpty)
        XCTAssertFalse(m.calendarParts.isEmpty)

        // Empty / whitespace selection: the whole message.
        let whole = m.quoting("  \n ")
        XCTAssertEqual(whole.textBody, m.textBody)
        XCTAssertEqual(whole.htmlBody, m.htmlBody)
        XCTAssertTrue(whole.draft(.forward, me: me, myAddresses: []).attachments.contains { $0.filename == "plan.pdf" })

        // A selection: only that text is quoted, threading kept.
        let part = m.quoting("  Second line\n")
        XCTAssertNil(part.htmlBody)
        XCTAssertTrue(part.attachments.isEmpty)
        XCTAssertTrue(part.calendarParts.isEmpty)
        let reply = part.draft(.reply, me: me, myAddresses: [])
        XCTAssertTrue(reply.text.contains("> Second line"))
        XCTAssertFalse(reply.text.contains("First line"))
        XCTAssertFalse(reply.text.contains("Third line"))
        XCTAssertEqual(reply.inReplyTo, "<m2@x>")
        XCTAssertEqual(reply.subject, "Re: Plan")

        // Forward of a selection: just the text, no attachments.
        let fwd = part.draft(.forward, me: me, myAddresses: [])
        XCTAssertTrue(fwd.text.contains("Second line"))
        XCTAssertFalse(fwd.text.contains("First line"))
        XCTAssertTrue(fwd.attachments.isEmpty)
        XCTAssertEqual(fwd.subject, "Fwd: Plan")
    }

    func testDotStuffing() {
        let out = SMTPClient.dotStuff(Data("a\n.b\r\n..c".utf8))
        XCTAssertEqual(String(decoding: out, as: UTF8.self), "a\r\n..b\r\n...c\r\n")
    }
}

final class IMAPParserTests: XCTestCase {
    func testFetchResponseWithLiteral() {
        let raw = Data("* 3 FETCH (UID 42 FLAGS (\\Seen \\Flagged) RFC822.SIZE 1234 BODY[HEADER.FIELDS (FROM SUBJECT)] {26}\r\nFrom: a@b\r\nSubject: Hi\r\n\r\n)".utf8)
        guard case .untagged(let v) = IMAPParser.parse(raw) else { return XCTFail() }
        XCTAssertEqual(v[0], .atom("3"))
        let map = IMAPClient.fetchMap(v[2].list ?? [])
        XCTAssertEqual(map["UID"]?.int, 42)
        XCTAssertEqual(map["FLAGS"]?.list, [.atom("\\Seen"), .atom("\\Flagged")])
        XCTAssertEqual(map["BODY[HEADER.FIELDS]"]?.text, "From: a@b\r\nSubject: Hi\r\n\r\n")
    }

    func testTaggedWithCode() {
        guard case .tagged(let tag, let status, let code, let text) = IMAPParser.parse(Data("S5 OK [APPENDUID 1700 12] Append completed.".utf8)) else { return XCTFail() }
        XCTAssertEqual(tag, "S5")
        XCTAssertEqual(status, "OK")
        XCTAssertEqual(code, [.atom("APPENDUID"), .atom("1700"), .atom("12")])
        XCTAssertEqual(text, "Append completed.")
    }

    /// Regression R5: a tagged reply with an unfinished "[code" read past the end of the buffer and trapped.
    func testMalformedResponseCodesDoNotCrash() {
        func tagged(_ line: String) -> (String, String, [IMAPValue]?, String)? {
            guard case .tagged(let tag, let status, let code, let text) = IMAPParser.parse(Data(line.utf8)) else { return nil }
            return (tag, status, code, text)
        }
        for line in ["A1 OK [UIDNEXT", "A1 OK [UIDNEXT ", "A1 NO [", "A1 NO [ ", "A1 NO [  ", "A1 BAD [ALERT (a b"] {
            XCTAssertNotNil(tagged(line), line)
        }
        let r1 = tagged("A1 OK [UIDNEXT ")
        XCTAssertEqual(r1?.0, "A1")
        XCTAssertEqual(r1?.1, "OK")
        XCTAssertEqual(r1?.2, [.atom("UIDNEXT")])
        XCTAssertEqual(r1?.3, "")
        let r2 = tagged("A1 NO [ ")
        XCTAssertEqual(r2?.1, "NO")
        XCTAssertEqual(r2?.2, [])
        // Well-formed code is still parsed as before.
        XCTAssertEqual(tagged("A1 OK [UIDNEXT 7] done")?.2, [.atom("UIDNEXT"), .atom("7")])

        for line in ["* OK [PERMANENTFLAGS (\\Seen", "* OK [", "* OK [ ", "* NO [ALERT "] {
            guard case .untagged = IMAPParser.parse(Data(line.utf8)) else { return XCTFail(line) }
        }
        guard case .untagged(let v) = IMAPParser.parse(Data("* OK [PERMANENTFLAGS (\\Seen".utf8)) else { return XCTFail() }
        XCTAssertEqual(v, [.atom("OK"), .list([.atom("["), .atom("PERMANENTFLAGS"), .list([.atom("\\Seen")])])])

        // A bogus literal length must neither overflow nor read past the end.
        guard case .untagged(let lit) = IMAPParser.parse(Data("* 1 FETCH (BODY[] {99999999999999999999999}\r\nabc".utf8)) else { return XCTFail() }
        XCTAssertEqual(lit.last?.list?.last?.text, "abc")
    }

    func testListAndQuoted() {
        guard case .untagged(let v) = IMAPParser.parse(Data("* LIST (\\HasNoChildren \\Drafts) \"/\" \"Entw&APw-rfe\"".utf8)) else { return XCTFail() }
        XCTAssertEqual(v[2].text, "/")
        XCTAssertEqual(ModifiedUTF7.decode(v[3].text ?? ""), "Entwürfe")
        XCTAssertEqual(ModifiedUTF7.encode("Entwürfe"), "Entw&APw-rfe")
        XCTAssertEqual(ModifiedUTF7.encode("A&B"), "A&-B")
        XCTAssertEqual(ModifiedUTF7.decode("A&-B"), "A&B")
        XCTAssertEqual(ModifiedUTF7.decode(ModifiedUTF7.encode("Gelöschte Elemente/日本")), "Gelöschte Elemente/日本")
    }

    func testUIDSet() {
        XCTAssertEqual(IMAPClient.uidSet([5, 1, 2, 3, 9, 10]), "1:3,5,9:10")
        XCTAssertEqual(IMAPParser.trailingLiteralLength(Data("* 1 FETCH (BODY[] {123}".utf8)), 123)
        XCTAssertEqual(IMAPParser.trailingLiteralLength(Data("A1 APPEND x {12+}".utf8)), 12)
        XCTAssertNil(IMAPParser.trailingLiteralLength(Data("* OK done}".utf8)))
    }

    func testSpecialUseNames() {
        XCTAssertEqual(SpecialUse.from(name: "Gesendete Elemente"), .sent)
        XCTAssertEqual(SpecialUse.from(name: "Papierkorb"), .trash)
        XCTAssertEqual(SpecialUse.from(flags: ["\\HasNoChildren", "\\Junk"]), .junk)
    }
}

final class AutoConfigTests: XCTestCase {
    func testParseThunderbirdConfig() {
        let xml = """
        <?xml version="1.0"?>
        <clientConfig version="1.1"><emailProvider id="example.com">
          <incomingServer type="imap"><hostname>mail.%EMAILDOMAIN%</hostname><port>993</port><socketType>SSL</socketType><username>%EMAILADDRESS%</username></incomingServer>
          <outgoingServer type="smtp"><hostname>mail.example.com</hostname><port>587</port><socketType>STARTTLS</socketType><username>%EMAILLOCALPART%</username></outgoingServer>
        </emailProvider></clientConfig>
        """
        let s = AutoConfig.parse(Data(xml.utf8), email: "alice@example.com")
        XCTAssertEqual(s?.imap, ServerEndpoint(host: "mail.example.com", port: 993, security: .tls))
        XCTAssertEqual(s?.smtp, ServerEndpoint(host: "mail.example.com", port: 587, security: .startTLS))
        XCTAssertEqual(s?.username, "alice@example.com")
    }

    func testJitsiRoom() {
        let u = JitsiRoom.newURL()
        XCTAssertEqual(u.host, "vid.rocket.re-cloud.io")
        XCTAssertEqual(u.lastPathComponent.count, "slyy-".count + 20)
        XCTAssertNotEqual(JitsiRoom.newURL(), u)
        XCTAssertEqual(JitsiRoom.findLink(in: "Join here: \(u.absoluteString). Thanks"), u)
        XCTAssertEqual(JitsiRoom.stripDescriptionBlock(JitsiRoom.descriptionBlock(u) + "\nAgenda"), "Agenda")
    }
}

final class HTMLTextTests: XCTestCase {
    let newsletter = """
    <!DOCTYPE html><html><head><title>Hi</title><style>p{color:red}</style>
    <!--[if mso]><xml><o:OfficeDocumentSettings></o:OfficeDocumentSettings></xml><![endif]--></head>
    <body style="margin:0">
      <div>
        <p>Hallo&nbsp;Frau   Scheible,</p>
        <p>wir freuen uns&#8230; Ihr Team&#x2019;s Angebot<br>ist   da.</p>
        <ul><li>Punkt 1</li><li>Punkt&zwnj; 2</li></ul>
        <script>alert(1)</script>
        <table><tr><td>A</td><td>B</td></tr></table>
      </div>
    </body></html>
    """

    func testToPlainDropsCodeAndKeepsParagraphs() {
        let t = HTMLText.toPlain(newsletter)
        XCTAssertEqual(t, "Hallo Frau Scheible,\n\nwir freuen uns… Ihr Team’s Angebot\nist da.\n\n- Punkt 1\n- Punkt 2\n\nA B")
        for junk in ["color:red", "mso", "OfficeDocument", "alert", "<", "&", "Hi\n"] { XCTAssertFalse(t.contains(junk), junk) }
    }

    func testQuoteBlockKeepsHTMLWithoutActiveContent() {
        let q = HTMLText.quoteBlock(newsletter)
        XCTAssertTrue(q.hasPrefix("<blockquote type=\"cite\""))
        XCTAssertTrue(q.contains("<p>Hallo&nbsp;Frau"))
        for bad in ["<script", "alert", "<style", "<head", "<html", "<body", "mso"] { XCTAssertFalse(q.contains(bad), bad) }
        XCTAssertFalse(HTMLText.quoteBlock("<p onclick=\"x()\">a</p>").contains("onclick"))
    }

    func testReplyCarriesHTMLQuoteAndCleanText() {
        let raw = "From: Anna <anna@example.com>\r\nTo: me@example.com\r\nSubject: Hi\r\nDate: Mon, 7 Dec 2026 10:00:00 +0100\r\nMessage-ID: <x@y>\r\nMIME-Version: 1.0\r\nContent-Type: text/html; charset=utf-8\r\n\r\n\(newsletter)"
        let p = ParsedMessage(data: Data(raw.utf8))
        let html = p.htmlQuote(.reply)
        XCTAssertNotNil(html)
        XCTAssertTrue(html!.contains("wrote:"))
        XCTAssertTrue(html!.contains("<blockquote"))
        let d = p.draft(.reply, me: EmailAddress(name: "", address: "me@example.com"), myAddresses: [])
        XCTAssertTrue(d.text.contains("> Hallo Frau Scheible,"))
        XCTAssertFalse(d.text.contains("color:red"))
        XCTAssertNil(p.quoting("Punkt 1").htmlQuote(.reply), "a quoted selection stays plain")
    }
}

final class LinkMarkupTests: XCTestCase {
    func testReopenedDraftSplitsMyTextFromTheQuote() {
        let reply = "Danke!\n\n-- \nAnna\n\nOn 28 Nov 2026 at 22:32, AI Insider <a@x.com> wrote:\n> 16 Evaluations"
        let r = QuoteSplit.split(reply)
        XCTAssertEqual(r.mine, "Danke!\n\n-- \nAnna\n")
        XCTAssertEqual(r.quote, "\n\nOn 28 Nov 2026 at 22:32, AI Insider <a@x.com> wrote:\n> 16 Evaluations")
        let fwd = QuoteSplit.split("Lesen!\n\n---------- Forwarded message ----------\nFrom: x")
        XCTAssertEqual(fwd.mine, "Lesen!\n")
        XCTAssertTrue(fwd.quote.hasPrefix("\n\n---------- Forwarded message"))
        XCTAssertEqual(QuoteSplit.split("Am 3. Mai 2026 um 10:00 schrieb Jan <j@x.de>:\n> hi").mine, "")
        XCTAssertEqual(QuoteSplit.split("Just my text, no quote").quote, "")
    }

    func testWrapPlacesTheCursor() {
        let a = LinkMarkup.wrap("Angebot", address: nil)
        XCTAssertEqual(a.text, "[Angebot]()")
        XCTAssertEqual(a.cursor, 10, "between ( and ) to type the address")
        let b = LinkMarkup.wrap("", address: "https://x.de")
        XCTAssertEqual(b.text, "[](https://x.de)")
        XCTAssertEqual(b.cursor, 1, "between [ and ] to type the words")
        let c = LinkMarkup.wrap("Tür 👋", address: "https://x.de")
        XCTAssertEqual(c.cursor, c.text.utf16.count, "after the link; UTF-16 like NSTextView")
        XCTAssertEqual(LinkMarkup.wrap("", address: nil).cursor, 3, "[]( | )")
    }

    func testNamedLinkInHTMLAndPlain() {
        let text = "See the [CloudFest booklet](https://www.cloudfest.com/CF27.pdf?a=1&b=2) and https://slyy.ai."
        let html = HTMLText.fromPlain(text)
        XCTAssertTrue(html.contains("<a href=\"https://www.cloudfest.com/CF27.pdf?a=1&amp;b=2\">CloudFest booklet</a>"), html)
        XCTAssertTrue(html.contains("<a href=\"https://slyy.ai\">https://slyy.ai</a>."), html)
        XCTAssertFalse(html.contains("[CloudFest"))
        XCTAssertEqual(LinkMarkup.toPlain(text), "See the CloudFest booklet (https://www.cloudfest.com/CF27.pdf?a=1&b=2) and https://slyy.ai.")
    }

    func testBareURLsInHTMLMailBecomeLinks() {
        let html = "<head><style>a{x:url(https://a.de/x.png)}</style></head><p class=\"https://no\">Hier: https://simplify-erp.de/d/E_L.pdf.<br>"
            + "<a href=\"https://b.de\">https://b.de</a></p>"
        XCTAssertEqual(HTMLText.linkify(html), html.replacingOccurrences(of: "Hier: https://simplify-erp.de/d/E_L.pdf.",
            with: "Hier: <a href=\"https://simplify-erp.de/d/E_L.pdf\">https://simplify-erp.de/d/E_L.pdf</a>."))
    }

    func testBareURLInHTMLMailEndsBeforeEscapedBracketQuoteOrSpace() {
        let quoted = "<p>&lt;https://example.com&gt; &quot;https://a.de/?x=1&amp;y=2&quot;&nbsp;https://b.de&nbsp;</p>"
        XCTAssertEqual(HTMLText.linkify(quoted), "<p>&lt;<a href=\"https://example.com\">https://example.com</a>&gt; &quot;"
            + "<a href=\"https://a.de/?x=1&amp;y=2\">https://a.de/?x=1&amp;y=2</a>&quot;&nbsp;<a href=\"https://b.de\">https://b.de</a>&nbsp;</p>")
        // Numeric entities: &#038; (WordPress's "&") stays in the address, the numeric forms of < > end it.
        let numeric = "&#60;https://w.de/?p=1&#038;q=2&#62; &#x3C;https://c.de&#x3e;"
        XCTAssertEqual(HTMLText.linkify(numeric), "&#60;<a href=\"https://w.de/?p=1&#038;q=2\">https://w.de/?p=1&#038;q=2</a>&#62; "
            + "&#x3C;<a href=\"https://c.de\">https://c.de</a>&#x3e;")
    }

    func testNormalizedURL() {
        XCTAssertEqual(LinkMarkup.normalizedURL("cloudfest.com/agenda"), "https://cloudfest.com/agenda")
        XCTAssertNil(LinkMarkup.normalizedURL("not a link"))
        XCTAssertNil(LinkMarkup.normalizedURL("localhost"))
    }
}

final class QuoteBlockTests: XCTestCase {
    func testQuoteLinesBecomeBlocksWithALine() {
        let text = "Thanks!\n\nOn 24 Nov, Paul wrote:\n> Sehr geehrter Herr Chalasani,\n>\n> > earlier & older\n> back\nAfter"
        let html = HTMLText.fromPlain(text)
        XCTAssertFalse(html.contains("&gt; "), "no > markers left in the HTML")
        XCTAssertEqual(html.components(separatedBy: "<blockquote").count - 1, 2, "one block, one nested")
        let kept = ["border-left:2px solid", "Sehr geehrter Herr Chalasani,", "earlier &amp; older"]
        for part in kept { XCTAssertTrue(html.contains(part), part) }
        XCTAssertTrue(html.contains("</blockquote>After"), "text after the quote is outside it")
        XCTAssertEqual(HTMLText.fromPlain("a > b"), "<div style=\"white-space:pre-wrap\">a &gt; b</div>", "a > inside a line is no quote")
    }

    func testTheSendersControlCharactersAreNoPlaceholders() {
        let div = { (s: String) in "<div style=\"white-space:pre-wrap\">\(s)</div>" }
        XCTAssertEqual(HTMLText.fromPlain("a\u{2}5\u{2}b"), div("a5b"), "no link parked: no crash")
        XCTAssertEqual(HTMLText.fromPlain("\u{2}99999999999999999999\u{2}"), div("99999999999999999999"), "too long for Int")
        let html = HTMLText.fromPlain("[\u{2}0\u{2}](https://x.io) \u{2}0\u{2}")
        XCTAssertEqual(html, div("<a href=\"https://x.io\">0</a> 0"), "no endless recursion, no other link's content")
    }
}

/// Names shown to people are never header-encoded (reader headers, "On … wrote:", forwarded block).
final class DisplayAddressTests: XCTestCase {
    func testDisplayValueStaysReadable() {
        let a = EmailAddress(name: "Simplify-ERP™ | VyVo, Alieh", address: "alieh@vyvo.de")
        XCTAssertEqual(a.displayValue, "Simplify-ERP™ | VyVo, Alieh <alieh@vyvo.de>")
        XCTAssertTrue(a.headerValue.contains("=?UTF-8?"), "headers stay encoded")
        XCTAssertEqual(EmailAddress(name: "", address: "x@y.de").displayValue, "x@y.de")
        let m = ParsedMessage(data: Data("From: =?UTF-8?Q?J=C3=B6rg?= <j@x.de>\r\nTo: a@b.de\r\nSubject: Hi\r\nDate: Thu, 26 Nov 2026 10:00:00 +0100\r\n\r\nText\r\n".utf8))
        let intro = m.draft(.reply, me: EmailAddress(address: "a@b.de"), myAddresses: ["a@b.de"]).text
        XCTAssertTrue(intro.contains("Jörg <j@x.de> wrote:"), intro)
        XCTAssertFalse(intro.contains("=?UTF-8?"))
    }

    /// Paste as Quotation: "> " lines, empty lines as ">", an already quoted line nests; blocks get the given colour.
    func testPasteAsQuotation() {
        XCTAssertEqual(QuoteSplit.quoted("\r\n Point one\r\n\r\n> earlier\r\n"), "> Point one\n>\n>> earlier")
        XCTAssertEqual(QuoteSplit.quoted("  \n "), "")
        let html = HTMLText.fromPlain("> snippet\nmy answer", quoteColor: "#1a1a1a")
        XCTAssertTrue(html.contains("color:#1a1a1a\">snippet</blockquote>my answer"), html)
        XCTAssertTrue(HTMLText.fromPlain("> a").contains("color:inherit"), "default unchanged")
    }

    /// Line breaks survive clients that drop white-space:pre-wrap when quoting (Outlook): each one is a <br>.
    func testPlainTextLinesBecomeBreaks() {
        let html = HTMLText.fromPlain("Viele Grüße\nAshant\n\n> quoted\nafter")
        XCTAssertTrue(html.contains("Viele Grüße<br>Ashant<br>"), html)
        XCTAssertFalse(html.contains("\n"), "no bare newline left to collapse")
        XCTAssertTrue(html.contains("</blockquote>after"), html)
        XCTAssertTrue(html.contains("Ashant<br><br><blockquote"), "the blank line before a quote stays visible")
        XCTAssertTrue(HTMLText.fromPlain("Nice\n> b").contains("Nice<blockquote"), "no blank line, none added")
    }
}
