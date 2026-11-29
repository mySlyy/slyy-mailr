import XCTest
@testable import SlyyMailKit

/// CR53-CR56: quote intro names, one attachment rule, clean ⌘K links, shared vCard/iCalendar writing.
final class LibraryCRIE2Tests: XCTestCase {
    private func mail(_ body: String, from: String = "x@y.de") -> ParsedMessage {
        ParsedMessage(data: Data("From: \(from)\r\nTo: me@x.de\r\nSubject: s\r\nMessage-ID: <1@x>\r\nMIME-Version: 1.0\r\n\(body)".utf8))
    }

    // MARK: CR53

    func testQuoteIntroShowsReadableNames() {
        let m = mail("Content-Type: text/plain\r\n\r\nhi\r\n", from: "=?UTF-8?Q?J=C3=B6rg?= <j@x.de>")
        let me = EmailAddress(address: "me@x.de")
        XCTAssertTrue(m.quoteIntro(.reply).hasSuffix(", Jörg <j@x.de> wrote:"), m.quoteIntro(.reply))
        let fwd = m.draft(.forward, me: me, myAddresses: []).text
        XCTAssertTrue(fwd.contains("From: Jörg <j@x.de>"), fwd)
        XCTAssertFalse(fwd.contains("=?UTF-8?"), fwd)
    }

    // MARK: CR54

    func testReaderAndForwardAgreeOnAttachments() {
        let part = { (headers: String, name: String) in
            "--b\r\nContent-Type: image/png; name=\"\(name)\"\r\n\(headers)Content-Transfer-Encoding: base64\r\n\r\niVBORw0K\r\n"
        }
        let body = "Content-Type: multipart/related; boundary=\"b\"\r\n\r\n"
            + "--b\r\nContent-Type: text/html\r\n\r\n<p><img src=\"cid:used@x\"></p>\r\n"
            + part("Content-ID: <used@x>\r\nContent-Disposition: inline\r\n", "used.png")
            + part("Content-ID: <unused@x>\r\nContent-Disposition: inline\r\n", "unused.png")
            + part("Content-Disposition: inline; filename=\"plain.png\"\r\n", "plain.png")
            + part("Content-Disposition: attachment\r\n", "file.png")
            + "--b--\r\n"
        let m = mail(body)
        XCTAssertEqual(m.attachments.count, 4)
        let expected = ["unused.png", "plain.png", "file.png"]
        XCTAssertEqual(RenderedMessage(m).files.map(\.filename), expected)
        let fwd = m.draft(.forward, me: EmailAddress(address: "me@x.de"), myAddresses: [])
        XCTAssertEqual(fwd.attachments.map(\.filename), expected)
        XCTAssertEqual(fwd.attachments.first, m.attachments[1].outgoing)
        // Text-only: no HTML references any CID, so every part is a file.
        var text = m
        text.htmlBody = nil
        XCTAssertEqual(text.files.count, 4)
    }

    // MARK: CR55

    func testWrapCleansTheLabel() {
        let w = LinkMarkup.wrap("Offer ]final[\r\nnext line", address: "https://x.de")
        XCTAssertEqual(w.text, "[Offer  final[ next line](https://x.de)")
        XCTAssertNotNil(LinkMarkup.parse(w.text))
        let long = LinkMarkup.wrap(String(repeating: "ab ", count: 100), address: "https://x.de").text
        XCTAssertNotNil(LinkMarkup.parse(long), "at most 200 characters")
        XCTAssertEqual(LinkMarkup.toPlain(long), String(repeating: "ab ", count: 67).dropLast(1) + " (https://x.de)")
        let flags = LinkMarkup.wrap(String(repeating: "🇩🇪", count: 150), address: "https://x.de").text
        XCTAssertNotNil(LinkMarkup.parse(flags), "200 code points, whole characters")
    }

    // MARK: CR56

    func testVCardEscapesCRLFAndFolds() {
        let name = "Dr. Maximiliane Theodora Würzburger-Hohenstein von und zu Altenkirchen; GmbH\r\nZweite"
        let vcf = VCard.make(name: name, email: "m@x.de", uid: "u1")
        for line in vcf.components(separatedBy: "\r\n") {
            XCTAssertLessThanOrEqual(line.utf8.count, 75, line)
            XCTAssertFalse(line.contains("\r") || line.contains("\n"), line)
        }
        XCTAssertTrue(vcf.hasSuffix("END:VCARD\r\n"))
        XCTAssertEqual(VCard.parseOne(vcf)?.fullName, name.replacingOccurrences(of: "\r\n", with: "\n"))
        XCTAssertEqual(ContentLine.escape("a\rb\r\nc,d;e\\"), #"a\nb\nc\,d\;e\\"#)
    }
}
