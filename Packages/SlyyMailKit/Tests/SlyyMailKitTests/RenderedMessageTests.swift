import XCTest
@testable import SlyyMailKit

/// The reader's per-message rendering (CR12) and the shared display subject (CR5).
final class RenderedMessageTests: XCTestCase {
    func testDisplaySubject() {
        XCTAssertEqual(MessageThreads.displaySubject("Re: AW: Angebot", placeholder: "-"), "Angebot")
        XCTAssertEqual(MessageThreads.displaySubject("Lieferavis", placeholder: "(kein Betreff)"), "Lieferavis")
        XCTAssertEqual(MessageThreads.displaySubject("", placeholder: "(kein Betreff)"), "(kein Betreff)")
        XCTAssertEqual(MessageThreads.displaySubject("  Re:  ", placeholder: "(no subject)"), "(no subject)")
    }

    func testHTMLWithInlineImageAndRemoteContent() {
        let raw = """
        From: a@example.com\r
        Subject: Bild\r
        MIME-Version: 1.0\r
        Content-Type: multipart/related; boundary="b"\r
        \r
        --b\r
        Content-Type: text/html; charset=utf-8\r
        \r
        <p><img src="cid:logo@x"><img src="https://tracker.example/p.gif"></p>\r
        --b\r
        Content-Type: image/png\r
        Content-ID: <logo@x>\r
        Content-Disposition: inline; filename="logo.png"\r
        Content-Transfer-Encoding: base64\r
        \r
        iVBORw0KGgo=\r
        --b\r
        Content-Type: application/pdf\r
        Content-Disposition: attachment; filename="angebot.pdf"\r
        \r
        PDF\r
        --b--\r

        """
        let r = RenderedMessage(ParsedMessage(data: Data(raw.utf8)))
        XCTAssertTrue(r.html.contains("data:image/png;base64,"), r.html)
        XCTAssertFalse(r.html.contains("cid:logo@x"))
        XCTAssertTrue(r.hasRemoteContent)
        XCTAssertNil(r.invite)
        // The inline logo is part of the body, not a chip.
        XCTAssertEqual(r.files.map(\.filename), ["angebot.pdf"])
    }

    func testPlainTextAndInvite() {
        var out = OutgoingMessage(from: EmailAddress(address: "bob@example.com"), to: [EmailAddress(address: "r4@example.com")],
                                  subject: "Planung", text: "Morgen <10 Uhr>", html: nil)
        out.calendar = CalendarAttachment(method: "REQUEST", ics: """
        BEGIN:VCALENDAR\r
        VERSION:2.0\r
        METHOD:REQUEST\r
        BEGIN:VEVENT\r
        UID:plan-1@example.com\r
        DTSTART:20261130T090000Z\r
        DTEND:20261130T093000Z\r
        SUMMARY:Planung\r
        END:VEVENT\r
        END:VCALENDAR\r

        """)
        let r = RenderedMessage(ParsedMessage(data: out.render()))
        XCTAssertTrue(r.html.contains("Morgen &lt;10 Uhr&gt;"), r.html)
        XCTAssertFalse(r.hasRemoteContent)
        XCTAssertEqual(r.invite?.event.summary, "Planung")
        XCTAssertEqual(r.invite?.method, "REQUEST")
    }
}
