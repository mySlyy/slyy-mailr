import XCTest
@testable import SlyyMailKit

/// Mails attached to mails (Outlook "attach as item", forwards as attachment): the reader shows them as a chip that
/// Mailr opens itself; parsing them, and loading such a mail from the server, never hangs or loses the body.
final class AttachedMailTests: XCTestCase {
    override func tearDown() { Transport.factory = nil }

    // MARK: Realistic Outlook mails

    static func wordHTML(_ text: String, image: Bool = false) -> String {
        """
        <html xmlns:v="urn:schemas-microsoft-com:vml" xmlns:o="urn:schemas-microsoft-com:office:office"><head>\
        <meta http-equiv="Content-Type" content="text/html; charset=utf-8"><style><!-- p.MsoNormal {margin:0cm;} --></style>\
        <!--[if gte mso 9]><xml><o:shapedefaults v:ext="edit" spidmax="1026" /></xml><![endif]--></head>\
        <body lang="DE" link="#0563C1"><div class="WordSection1"><p class="MsoNormal"><span style="font-family:&quot;Calibri&quot;">\
        \(text)\(image ? "<img width=\"10\" src=\"cid:image001.png@01D9C0DE.12345670\">" : "")<o:p></o:p></span></p></div></body></html>
        """
    }

    /// The old mail: related HTML with an inline logo, a PDF, text in Latin-1 quoted-printable.
    static func oldMail(subject: String = "Test - diverses", extra: String = "") -> String {
        let latin1QP = Data("Hallo, Gr\u{FC}\u{DF}e".data(using: .isoLatin1)!).map { b -> String in
            b < 128 ? String(UnicodeScalar(b)) : String(format: "=%02X", b)
        }.joined()
        return """
        From: "Chalasani, Ashant" <ashant@example.com>\r
        To: "Weber, Anna" <anna@example.com>\r
        Subject: \(subject)\r
        Date: Mon, 30 Nov 2026 10:00:00 +0100\r
        Message-ID: <DB9PR10MB0001@example.com>\r
        Content-Type: multipart/mixed; boundary="_004_DB9PR10MB0001_"\r
        MIME-Version: 1.0\r
        \r
        --_004_DB9PR10MB0001_\r
        Content-Type: multipart/related; boundary="_005_DB9PR10MB0001_"; type="multipart/alternative"\r
        \r
        --_005_DB9PR10MB0001_\r
        Content-Type: multipart/alternative; boundary="_000_DB9PR10MB0001_"\r
        \r
        --_000_DB9PR10MB0001_\r
        Content-Type: text/plain; charset="iso-8859-1"\r
        Content-Transfer-Encoding: quoted-printable\r
        \r
        \(latin1QP)\r
        --_000_DB9PR10MB0001_\r
        Content-Type: text/html; charset="utf-8"\r
        Content-Transfer-Encoding: quoted-printable\r
        \r
        \(QuotedPrintable.encode(wordHTML("Hallo, Grüße", image: true)))\r
        --_000_DB9PR10MB0001_--\r
        \r
        --_005_DB9PR10MB0001_\r
        Content-Type: image/png; name="image001.png"\r
        Content-Description: image001.png\r
        Content-Disposition: inline; filename="image001.png"; size=8;\r
        \tcreation-date="Mon, 30 Nov 2026 09:00:00 GMT"\r
        Content-ID: <image001.png@01D9C0DE.12345670>\r
        Content-Transfer-Encoding: base64\r
        \r
        iVBORw0KGgo=\r
        \r
        --_005_DB9PR10MB0001_--\r
        \r
        --_004_DB9PR10MB0001_\r
        Content-Type: application/pdf; name="Angebot.pdf"\r
        Content-Disposition: attachment; filename="Angebot.pdf"; size=3\r
        Content-Transfer-Encoding: base64\r
        \r
        UERG\r
        \r
        \(extra)--_004_DB9PR10MB0001_--\r

        """
    }

    /// The reply with the old mail attached as an item: Outlook sends message/rfc822 without a file name.
    static func reply(attaching inner: String, encoding: String? = nil, partHeaders: String = "Content-Type: message/rfc822\r\nContent-Disposition: attachment\r\n") -> String {
        let body = encoding == "base64" ? Base64Lines.encode(Data(inner.utf8)) : inner
        return """
        From: "Chalasani, Ashant" <ashant@example.com>\r
        To: "Weber, Anna" <anna@example.com>\r
        Subject: Re: Test - diverses\r
        Date: Tue, 1 Dec 2026 10:00:00 +0100\r
        Message-ID: <DB9PR10MB0002@example.com>\r
        In-Reply-To: <DB9PR10MB0001@example.com>\r
        Content-Type: multipart/mixed; boundary="_006_DB9PR10MB0002_"\r
        MIME-Version: 1.0\r
        \r
        --_006_DB9PR10MB0002_\r
        Content-Type: multipart/alternative; boundary="_000_DB9PR10MB0002_"\r
        \r
        --_000_DB9PR10MB0002_\r
        Content-Type: text/plain; charset="utf-8"\r
        Content-Transfer-Encoding: base64\r
        \r
        \(Base64Lines.encode(Data("Siehe Anhang".utf8)))\r
        --_000_DB9PR10MB0002_\r
        Content-Type: text/html; charset="utf-8"\r
        Content-Transfer-Encoding: quoted-printable\r
        \r
        \(QuotedPrintable.encode(wordHTML("Siehe Anhang")))\r
        --_000_DB9PR10MB0002_--\r
        \r
        --_006_DB9PR10MB0002_\r
        \(partHeaders)\(encoding.map { "Content-Transfer-Encoding: \($0)\r\n" } ?? "")\r
        \(body)\r
        \r
        --_006_DB9PR10MB0002_--\r

        """
    }

    /// What the reader shows of the attached old mail, opened in Mailr.
    private func assertOldMail(_ a: Attachment?, file: StaticString = #filePath, line: UInt = #line) {
        guard let a else { return XCTFail("no attached mail", file: file, line: line) }
        XCTAssertTrue(a.isMessage, file: file, line: line)
        let inner = ParsedMessage(data: a.data)
        XCTAssertEqual(inner.subject, "Test - diverses", file: file, line: line)
        XCTAssertEqual(inner.from.first?.name, "Chalasani, Ashant", file: file, line: line)
        XCTAssertEqual(inner.textBody?.trimmingCharacters(in: .whitespacesAndNewlines), "Hallo, Grüße", file: file, line: line)
        let r = RenderedMessage(inner)
        XCTAssertTrue(r.html.contains("Hallo, Grüße"), file: file, line: line)
        XCTAssertTrue(r.html.contains("data:image/png;base64,iVBORw0KGgo="), "its inline logo is resolved", file: file, line: line)
        XCTAssertEqual(r.files.map(\.filename), ["Angebot.pdf"], "its own attachments are chips", file: file, line: line)
        XCTAssertEqual(r.files.first?.data, Data("PDF".utf8), file: file, line: line)
    }

    func testOutlookReplyWithAttachedMail() {
        let reply = ParsedMessage(data: Data(Self.reply(attaching: Self.oldMail()).utf8))
        XCTAssertEqual(reply.textBody, "Siehe Anhang")
        XCTAssertTrue(reply.htmlBody?.contains("Siehe Anhang") == true)
        let r = RenderedMessage(reply)
        XCTAssertEqual(r.files.map(\.filename), ["Test - diverses.eml"], "named after its subject, not message.eml")
        XCTAssertEqual(r.files.map(\.mimeType), ["message/rfc822"])
        assertOldMail(r.files.first)
    }

    func testAttachedMailInBase64And7Bit() {
        for encoding in ["base64", "7bit", "8bit", "binary"] {
            let reply = ParsedMessage(data: Data(Self.reply(attaching: Self.oldMail(), encoding: encoding).utf8))
            XCTAssertEqual(reply.textBody, "Siehe Anhang", encoding)
            assertOldMail(RenderedMessage(reply).files.first)
        }
    }

    func testAttachedMailKeepsItsFileNameAndEncodedSubject() {
        let named = Self.reply(attaching: Self.oldMail(), partHeaders: "Content-Type: message/rfc822; name=\"Alt.eml\"\r\nContent-Disposition: attachment; filename=\"Alt.eml\"\r\n")
        XCTAssertEqual(RenderedMessage(ParsedMessage(data: Data(named.utf8))).files.map(\.filename), ["Alt.eml"])
        let encoded = Self.reply(attaching: Self.oldMail(subject: "=?utf-8?Q?AW:_Pr=C3=BCfung_1/2?="))
        XCTAssertEqual(RenderedMessage(ParsedMessage(data: Data(encoded.utf8))).files.map(\.filename), ["AW- Prüfung 1-2.eml"],
                       "no path separators or colons in the file name")
        // Shown inline (no Content-Disposition) it is a chip all the same.
        let inline = Self.reply(attaching: Self.oldMail(), partHeaders: "Content-Type: message/rfc822\r\n")
        assertOldMail(RenderedMessage(ParsedMessage(data: Data(inline.utf8))).files.first)
        // An .eml sent as a plain file.
        let file = Self.reply(attaching: Self.oldMail(), encoding: "base64",
                              partHeaders: "Content-Type: application/octet-stream; name=\"Test.eml\"\r\nContent-Disposition: attachment; filename=\"Test.eml\"\r\n")
        let chip = RenderedMessage(ParsedMessage(data: Data(file.utf8))).files.first
        XCTAssertEqual(chip?.mimeType, "application/octet-stream")
        assertOldMail(chip)
    }

    /// A mail attached to the attached mail: one more chip, opened the same way.
    func testMailAttachedToTheAttachedMail() {
        // Its boundaries differ from the middle mail's, as real clients make them.
        let oldest = Self.oldMail().replacingOccurrences(of: "DB9PR10MB0001_", with: "DB9PR10MB0009_")
        let middle = Self.oldMail(subject: "Mitte", extra: "--_004_DB9PR10MB0001_\r\nContent-Type: message/rfc822\r\n\r\n\(oldest)\r\n")
        let reply = ParsedMessage(data: Data(Self.reply(attaching: middle).utf8))
        let chip = RenderedMessage(reply).files.first
        XCTAssertEqual(chip?.filename, "Mitte.eml")
        let inner = RenderedMessage(ParsedMessage(data: chip?.data ?? Data()))
        XCTAssertEqual(inner.files.map(\.filename), ["Angebot.pdf", "Test - diverses.eml"])
        assertOldMail(inner.files.last)
    }

    /// Outlook's rich text: the body is the text part, winmail.dat a chip (not a mail).
    func testTNEFIsAChipAndTheTextStays() {
        let raw = """
        From: "Chalasani, Ashant" <ashant@example.com>\r
        Subject: Re: Test - diverses\r
        Content-Type: multipart/mixed; boundary="b"\r
        \r
        --b\r
        Content-Type: text/plain; charset="iso-8859-1"\r
        Content-Transfer-Encoding: quoted-printable\r
        \r
        Gr=FC=DFe\r
        --b\r
        Content-Type: application/ms-tnef; name="winmail.dat"\r
        Content-Disposition: attachment; filename="winmail.dat"\r
        Content-Transfer-Encoding: base64\r
        \r
        eJ8+IgAAAQaQCAAEAAAAAAABAAEAAQeQBgAIAAAA5AQAAAAAAADoAAEIgAcAGAAAAElQTS5NaWNy\r
        --b--\r

        """
        let p = ParsedMessage(data: Data(raw.utf8))
        XCTAssertEqual(p.textBody, "Grüße")
        XCTAssertEqual(RenderedMessage(p).files.map(\.filename), ["winmail.dat"])
        XCTAssertEqual(RenderedMessage(p).files.first?.isMessage, false)
    }

    /// Broken or hostile nesting ends quickly with what can be shown.
    /// The writer previews its chips with Quick Look, except an attached mail (same rule as the reader).
    func testOutgoingAttachedMailIsNotPreviewed() {
        XCTAssertTrue(OutgoingAttachment(filename: "x.dat", mimeType: "message/rfc822", data: Data()).isMessage)
        XCTAssertTrue(OutgoingAttachment(filename: "Re Angebot.EML", mimeType: "application/octet-stream", data: Data()).isMessage)
        XCTAssertFalse(OutgoingAttachment(filename: "RE_2026_00083.png", mimeType: "image/png", data: Data()).isMessage)
    }

    func testBrokenAndDeepAttachedMails() {
        // Empty, headers only, no closing boundary.
        for part in ["", "Subject: leer\r\n", "garbage without headers"] {
            let raw = "Subject: x\r\nContent-Type: multipart/mixed; boundary=\"b\"\r\n\r\n--b\r\nContent-Type: text/plain\r\n\r\nText\r\n--b\r\nContent-Type: message/rfc822\r\n\r\n\(part)"
            let p = ParsedMessage(data: Data(raw.utf8))
            XCTAssertEqual(p.textBody, "Text")
            let chip = RenderedMessage(p).files.first
            XCTAssertEqual(chip?.isMessage, true)
            _ = RenderedMessage(ParsedMessage(data: chip?.data ?? Data())) // opening it shows an (almost) empty mail
        }
        // 200 mails attached inside each other.
        var raw = "Subject: innen\r\n\r\nganz innen\r\n"
        for i in 0..<200 { raw = "Subject: Ebene \(i)\r\nContent-Type: message/rfc822\r\n\r\n" + raw }
        let start = Date()
        var p = ParsedMessage(data: Data(raw.utf8))
        var levels = 0
        while let chip = p.files.first(where: \.isMessage), levels < 300 {
            p = ParsedMessage(data: chip.data)
            levels += 1
        }
        XCTAssertEqual(p.textBody, "ganz innen\r\n")
        XCTAssertEqual(levels, 200)
        XCTAssertLessThan(Date().timeIntervalSince(start), 20)
    }

    // MARK: Loading such a mail from the server

    /// An IMAP server that answers UID FETCH BODY.PEEK[] with `fetchReply(tag)`.
    private func service(fetchReply: @escaping (String) -> [String], readTimeout: TimeInterval = 5) -> MailService {
        Transport.factory = { _ in
            let c = DroppingIMAPConnection { line in
                let parts = line.split(separator: " ", maxSplits: 2).map(String.init)
                guard parts.count >= 2, parts[0].hasPrefix("S") else { return [] }
                let tag = parts[0]
                switch parts[1].uppercased() {
                case "CAPABILITY": return ["* CAPABILITY IMAP4rev1 LITERAL+ UIDPLUS MOVE", "\(tag) OK"]
                case "SELECT": return ["* 1 EXISTS", "* OK [UIDVALIDITY 1] ok", "\(tag) OK [READ-WRITE] selected"]
                case "UID": return fetchReply(tag)
                case "LOGOUT": return ["* BYE", "\(tag) OK"]
                default: return ["\(tag) OK"]
                }
            }
            c.readTimeout = readTimeout
            return c
        }
        let account = AccountSettings(email: "r9@example.com", imap: ServerEndpoint(host: "imap.test", port: 143, security: .plain),
                                      smtp: ServerEndpoint(host: "smtp.test", port: 587, security: .plain))
        return MailService(account: account, password: "secret")
    }

    private let summary = MessageSummary(uid: 7, folder: "INBOX", flags: ["\\Seen"], date: Date(), size: 1, from: [], to: [], cc: [],
                                         subject: "Re: Test - diverses", messageID: nil, hasAttachments: true, isInvite: false)

    func testFetchingTheReplyWithAnAttachedMail() async throws {
        for encoding in [nil, "base64"] {
            // A big attached mail (a 3 MB PDF inside), with lines that look like IMAP inside the literal.
            let pdf = Base64Lines.encode(Data((0..<3_000_000).map { UInt8($0 % 251) }))
            let inner = Self.oldMail(extra: "--_004_DB9PR10MB0001_\r\nContent-Type: application/pdf; name=\"Gross.pdf\"\r\nContent-Transfer-Encoding: base64\r\n\r\n\(pdf)\r\n--_004_DB9PR10MB0001_\r\nContent-Type: text/plain; name=\"log.txt\"\r\nContent-Disposition: attachment\r\n\r\n* 1 FETCH (UID 8 BODY[] {12}\r\nS3 OK done\r\n")
            let raw = Self.reply(attaching: inner, encoding: encoding)
            let mail = service { tag in ["* 1 FETCH (UID 7 BODY[] {\(raw.utf8.count)}\r\n\(raw))", "\(tag) OK done"] }
            let p = try await mail.message(summary, markSeen: false)
            XCTAssertEqual(p.textBody, "Siehe Anhang")
            let chip = RenderedMessage(p).files.first
            XCTAssertEqual(chip?.filename, "Test - diverses.eml")
            let innerFiles = RenderedMessage(ParsedMessage(data: chip?.data ?? Data())).files
            XCTAssertEqual(innerFiles.map(\.filename), ["Angebot.pdf", "Gross.pdf", "log.txt"])
            XCTAssertEqual(innerFiles.dropFirst().first?.data.count, 3_000_000)
        }
    }

    /// Exchange can't convert some mails (often ones with attached items): it answers NIL or NO. The reader gets
    /// an error at once, never a wait without end; a server that stops answering ends in a timeout.
    func testServerThatCannotDeliverTheMailEndsInAnError() async throws {
        let nilBody = service { tag in ["* 1 FETCH (UID 7 BODY[] NIL)", "\(tag) OK done"] }
        do { _ = try await nilBody.message(summary, markSeen: false); XCTFail("NIL is no mail") } catch {}

        let refused = service { tag in ["\(tag) NO The requested message could not be converted to an RFC-822 compatible format."] }
        do { _ = try await refused.message(summary, markSeen: false); XCTFail("NO is an error") } catch let e as IMAPError {
            guard case .commandFailed = e else { return XCTFail("\(e)") }
        }

        let start = Date()
        let silent = service(fetchReply: { _ in [] }, readTimeout: 0.3)
        do { _ = try await silent.message(summary, markSeen: false); XCTFail("no answer is an error") } catch let e as TransportError {
            XCTAssertEqual(e, .timeout)
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }

    // MARK: Deadline

    func testDeadlineReturnsTheResultInTime() async throws {
        let v = try await Deadline.run(seconds: 5) { 42 }
        XCTAssertEqual(v, 42)
        do {
            _ = try await Deadline.run(seconds: 5) { () async throws -> Int in throw IMAPError.protocolError("x") }
            XCTFail()
        } catch let e as IMAPError { XCTAssertEqual(e, .protocolError("x")) }
    }

    func testDeadlineEndsTheWaitButNotTheWork() async throws {
        final class Flag: @unchecked Sendable { var done = false }
        let flag = Flag()
        let start = Date()
        do {
            _ = try await Deadline.run(seconds: 0.2) { () async throws -> Int in
                try? await Task.sleep(nanoseconds: 800_000_000)
                flag.done = true
                return 1
            }
            XCTFail("must time out")
        } catch let e as Deadline.Exceeded {
            XCTAssertEqual(e.seconds, 0.2)
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.7)
        try await Task.sleep(nanoseconds: 1_200_000_000)
        XCTAssertTrue(flag.done, "the operation ran to its end (a late body can still be kept)")
    }

    func testDeadlineWaitIsCancellable() async {
        let waiting = Task { try await Deadline.run(seconds: 30) { () async throws -> Int in try await Task.sleep(nanoseconds: 10_000_000_000); return 1 } }
        try? await Task.sleep(nanoseconds: 100_000_000)
        waiting.cancel()
        let result = await waiting.result
        XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError) }
    }
}
