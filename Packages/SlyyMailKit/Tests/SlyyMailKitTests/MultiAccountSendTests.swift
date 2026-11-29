import XCTest
@testable import SlyyMailKit

/// The writer's From picker across accounts: a mail from the address of an account that is not shown goes out
/// through that account's own MailService (its SMTP server, its Sent, its Drafts), while the shown account's
/// connection stays open and untouched. Run with SLYY_IT=1 (local Dovecot + SMTP sink).
final class MultiAccountSendTests: XCTestCase {
    func path(_ mail: MailService, _ use: SpecialUse) async throws -> String {
        let f = try await mail.folder(use)
        return try XCTUnwrap(f, "no \(use) folder").serverPath
    }

    func testMailFromSecondAccountGoesOutThroughItsOwnServerSentAndDrafts() async throws {
        let shownAccount = try TestAccount.local("r6@example.com", name: "R Six")
        let other = try TestAccount.local("r7@example.com", name: "R Seven")
        let shown = shownAccount.mail()
        let second = other.mail() // the short-lived connection the app opens for the other account
        _ = try await shown.folders() // the shown account is connected meanwhile

        let subject = other.tagged("From picker")
        var msg = OutgoingMessage(from: other.address, to: [shownAccount.address], subject: subject, text: "Hallo aus dem zweiten Konto")
        msg.messageID = OutgoingMessage.newMessageID(domain: other.settings.domain, id: UUID())
        // Autosave stored the mail in the second account's Drafts (after From moved it there).
        let draftUID = try await second.saveDraft(msg, replacing: nil)
        let drafts = try await path(second, .drafts)
        let draftsBefore = try await second.search(in: drafts, text: other.token).filter { $0.subject == subject }
        XCTAssertEqual(draftsBefore.count, 1)

        try await second.send(msg, replacingDraft: draftUID)
        await second.disconnect()

        // Delivered (to r6) from r7's address.
        let arrived = try await TestAccount.waitForMail(shown, subjectContains: subject)
        XCTAssertEqual(arrived.first?.from.first?.address, "r7@example.com")

        // The Sent copy is in r7's Sent, none in r6's; the draft left r7's Drafts.
        let sentOther = try await path(second, .sent)
        let copies = try await second.search(in: sentOther, text: other.token).filter { $0.subject == subject }
        XCTAssertEqual(copies.count, 1, "one copy in the sending account's Sent")
        let sentShown = try await path(shown, .sent)
        let wrong = try await shown.search(in: sentShown, text: other.token).filter { $0.subject == subject }
        XCTAssertTrue(wrong.isEmpty, "nothing in the shown account's Sent")
        let draftsAfter = try await second.search(in: drafts, text: other.token).filter { $0.subject == subject }
        XCTAssertTrue(draftsAfter.isEmpty, "the draft was removed from the sending account's Drafts")
        await shownAccount.cleanUp(shown)
        await other.cleanUp(second)
        await shown.disconnect()
        await second.disconnect()
    }
}
