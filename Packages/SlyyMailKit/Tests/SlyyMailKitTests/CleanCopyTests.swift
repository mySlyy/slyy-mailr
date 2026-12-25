import XCTest
@testable import SlyyMailKit

/// The reader's clean copy: only the sender's own words, the quoted history and a repeat of the invitation folded.
final class CleanCopyTests: XCTestCase {
    /// Outlook's "Zugesagt" reply: own words, the invitation echoed, then the divider and the quoted invitation mail.
    func testOutlookAnswerFoldsTheEchoedInvitationAndTheQuote() throws {
        let html = """
        <div>Ok, können wir gerne machen.</div><div>Gruß<br>Heiko</div>\
        <p>Re: Slyy Mailr · Review Thursday, 14. January 2027 at 11:00 – 12:00 Join video call / Videokonferenz beitreten: https://meet.slyy.ai/r-7f3a</p>\
        <hr style="display:inline-block;width:98%"><div id="divRplyFwdMsg" dir="ltr"><b>Von:</b> Ashant &lt;ashant@slyy.ai&gt;<br>\
        <b>Gesendet:</b> Dienstag, 1. Dezember 2026 17:02</div><div>Hi Heiko, lass uns den Stand im Januar durchgehen.</div>
        """
        let c = try XCTUnwrap(CleanCopy.make(html, subject: "Zugesagt: Slyy Mailr · Review", inviteTitle: "Zugesagt: Slyy Mailr · Review"))
        XCTAssertTrue(c.folded.hasPrefix("<div>Ok, können wir gerne machen.</div><div>Gruß<br>Heiko</div><p style="), c.folded)
        XCTAssertFalse(c.folded.contains("Videokonferenz"))
        XCTAssertFalse(c.folded.contains("Gesendet"))
        XCTAssertTrue(c.folded.contains(CleanCopy.toggleURL))
        XCTAssertTrue(c.hidesInviteEcho)
        XCTAssertTrue(c.unfolded.hasPrefix(html))
        XCTAssertTrue(c.unfolded.contains("Hide quoted text"))
    }

    func testWithoutAnInvitationTheEchoStays() throws {
        let html = "<div>Ok.</div><p>Re: Review Thursday 2027</p><hr><div><b>From:</b> A<br><b>Sent:</b> Tuesday</div><div>old</div>"
        let c = try XCTUnwrap(CleanCopy.make(html, subject: "Re: Review"))
        XCTAssertTrue(c.folded.contains("Re: Review Thursday"))
        XCTAssertFalse(c.folded.contains("old"))
        XCTAssertFalse(c.hidesInviteEcho)
    }

    func testPlainReplyFoldsFromTheIntro() throws {
        let html = HTMLText.fromPlain("Thanks!\n\nOn 1 Dec 2026 at 17:02, Ashant wrote:\n> Hi\n> there")
        let c = try XCTUnwrap(CleanCopy.make(html, subject: "Re: Hi"))
        XCTAssertTrue(c.folded.contains("Thanks!"))
        XCTAssertFalse(c.folded.contains("wrote"))
        XCTAssertFalse(c.folded.contains("there"))
    }

    func testGmailQuoteIsFolded() throws {
        let html = """
        <div dir="ltr">Sure.</div><br><div class="gmail_quote gmail_quote_container"><div dir="ltr" class="gmail_attr">On Thu, Dec 3, 2026 \
        at 4:12 PM Heiko &lt;<a href="mailto:h@x.de">h@x.de</a>&gt; wrote:<br></div><blockquote class="gmail_quote">Old</blockquote></div>
        """
        let c = try XCTUnwrap(CleanCopy.make(html, subject: "Re: Plan"))
        XCTAssertTrue(c.folded.hasPrefix("<div dir=\"ltr\">Sure.</div><p style="), c.folded)
    }

    func testTrailingQuoteWithoutIntroIsFolded() throws {
        let c = try XCTUnwrap(CleanCopy.make(HTMLText.fromPlain("Sure.\n\n> old line\n> more"), subject: "Re: x"))
        XCTAssertTrue(c.folded.contains("Sure."))
        XCTAssertFalse(c.folded.contains("old line"))
    }

    func testInterleavedAnswersAreNotFolded() {
        XCTAssertNil(CleanCopy.make(HTMLText.fromPlain("> Question?\nAnswer.\n> Second?\nSecond answer."), subject: "Re: x"))
    }

    func testNeverEmptiesAMail() {
        XCTAssertNil(CleanCopy.make(HTMLText.fromPlain("On 1 Dec 2026, Ashant wrote:\n> Hi"), subject: "Re: Hi"))
        XCTAssertNil(CleanCopy.make("<div>Just text, no quote.</div>", subject: "Hello"))
    }

    func testForwardsAreLeftAlone() {
        XCTAssertNil(CleanCopy.make(HTMLText.fromPlain("FYI\n\nOn 1 Dec 2026, Ashant wrote:\n> Hi"), subject: "Fwd: Hi"))
    }

    func testStylesAndCommentsAreNotText() throws {
        let html = "<html><head><style>p{color:red}</style></head><body><!-- On x wrote: --><p>Yes &amp; thanks</p><blockquote>old</blockquote></body></html>"
        let c = try XCTUnwrap(CleanCopy.make(html, subject: "Re: x"))
        XCTAssertTrue(c.folded.contains("Yes &amp; thanks</p><p style="), c.folded)
        let r = RenderedMessage(ParsedMessage(data: Data("Subject: Re: x\r\nContent-Type: text/plain\r\n\r\nYes\r\n\r\n> old\r\n".utf8)))
        XCTAssertNotNil(r.clean)
        XCTAssertEqual(r.shown(quoted: false), r.clean?.folded)
        XCTAssertEqual(r.shown(quoted: true), r.clean?.unfolded)
    }

    func testAMetaRefreshCannotReplaceTheReadersPage() throws {
        XCTAssertTrue(RenderedMessage.loadsInPlace(try XCTUnwrap(URL(string: "about:blank"))))
        XCTAssertFalse(RenderedMessage.loadsInPlace(try XCTUnwrap(URL(string: "data:text/html;base64,PGltZyBzcmM9aHR0cHM6Ly90LmV4YW1wbGUvcD4="))))
        XCTAssertFalse(RenderedMessage.loadsInPlace(try XCTUnwrap(URL(string: "https://t.example/opened"))))
    }
}
