import XCTest
@testable import SlyyMailKit

/// Moving mail to another account's folder: each message is appended there (source, flags, date) and deleted here only after that.
final class CrossAccountMoveTests: TransportTestCase {
    let mails = [1, 2].map { MessageSummary(uid: $0, folder: "INBOX", date: Date(), subject: "") }

    /// Services of two accounts on two fake servers ("imap.test", "other.test"); the source has UIDs 1 and 2 in its INBOX.
    func accounts(_ source: FakeIMAPStore, _ target: FakeIMAPStore) -> (MailService, MailService) {
        source.folders["INBOX"] = [.init(uid: 1, messageID: "<a@x>", flags: "\\Seen \\Flagged $Junk \\Recent"),
                                   .init(uid: 2, messageID: "<b@x>", flags: "\\Answered")]
        source.nextUID = 3
        target.folders["Projekte"] = []
        Transport.factory = { ($0.host == "other.test" ? target : source).server() }
        var other = AccountSettings.test("b@example.com")
        other.imap.host = "other.test"
        return (MailService(account: .test("a@example.com"), password: "pw"), MailService(account: other, password: "pw"))
    }

    func testAppendsWithFlagsAndDateThenDeletesTheOriginals() async throws {
        let source = FakeIMAPStore(uidplus: true), target = FakeIMAPStore(uidplus: false)
        let (here, there) = accounts(source, target)
        try await here.move(mails, to: "Projekte", in: there)
        XCTAssertEqual(target.folders["Projekte"]?.map(\.messageID), ["<a@x>", "<b@x>"])
        let appends = target.log.filter { $0.contains(" APPEND ") }
        XCTAssertTrue(appends[0].contains(#"(\Seen \Flagged) "01-Feb-2026 09:30:00 +0100" {"#), appends[0])
        XCTAssertTrue(appends[1].contains(#"(\Answered) "01-Feb-2026 09:30:00 +0100" {"#), appends[1])
        XCTAssertEqual(source.uids("INBOX"), [], "both appended, so both deleted here")
        XCTAssertTrue(source.log.contains { $0.hasSuffix("UID EXPUNGE 1:2") }, "only these two are expunged")
    }

    func testNothingIsDeletedWhereTheAppendFailed() async throws {
        let source = FakeIMAPStore(uidplus: true), target = FakeIMAPStore(uidplus: true)
        target.refuseAppend = "[OVERQUOTA] Quota exceeded"
        let (here, there) = accounts(source, target)
        await assertThrows { try await here.move(mails, to: "Projekte", in: there) }
        XCTAssertEqual(source.uids("INBOX"), [1, 2])
        XCTAssertFalse(source.log.contains { $0.contains("STORE") || $0.contains("EXPUNGE") })

        // The second message can't be read (gone meanwhile): the first, appended, leaves the source; the error still shows.
        target.refuseAppend = nil
        await assertThrows { try await here.move([mails[0], MessageSummary(uid: 9, folder: "INBOX", date: Date(), subject: "")],
                                                  to: "Projekte", in: there) }
        XCTAssertEqual(target.folders["Projekte"]?.map(\.messageID), ["<a@x>"])
        XCTAssertEqual(source.uids("INBOX"), [2])

        // Without UIDPLUS here nothing is copied (a plain EXPUNGE could take along other clients' deleted mail).
        let plain = FakeIMAPStore(uidplus: false), other = FakeIMAPStore(uidplus: true)
        let (here2, there2) = accounts(plain, other)
        let e = await assertThrows { try await here2.move(mails, to: "Projekte", in: there2) }
        XCTAssertEqual(e as? IMAPError, .unsupported("UID EXPUNGE"))
        XCTAssertEqual(other.folders["Projekte"]?.count, 0)
        XCTAssertEqual(plain.uids("INBOX"), [1, 2])
    }
}
