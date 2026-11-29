import XCTest
@testable import SlyyMailKit

/// Several accounts on one device: stored settings, names, colours and which account is active.
final class AccountListTests: XCTestCase {
    func account(_ email: String, name: String = "", label: String? = nil, color: String? = nil) -> AccountSettings {
        var a = AccountSettings(email: email, displayName: name,
                                imap: ServerEndpoint(host: "imap.example.com", port: 993, security: .tls),
                                smtp: ServerEndpoint(host: "smtp.example.com", port: 587, security: .startTLS))
        a.label = label
        a.colorHex = color
        return a
    }

    /// Accounts stored by versions before multiple accounts (no label, no colour) still load.
    func testOldStoredAccountsDecode() throws {
        let json = """
        [{"id":"6F1C1C9E-2B67-4B8E-9C35-0D1A1F2E3A4B","email":"anna@slyy.ai","displayName":"Anna Weber","username":"anna@slyy.ai",
          "imap":{"host":"mail.slyy.ai","port":993,"security":"tls"},"smtp":{"host":"mail.slyy.ai","port":587,"security":"startTLS"},
          "caldavURL":"","jitsiURL":"https://vid.rocket.re-cloud.io","signature":"","bookingURL":"https://meetly.example/anna"}]
        """
        let list = try JSONDecoder().decode([AccountSettings].self, from: Data(json.utf8))
        XCTAssertEqual(list.count, 1)
        XCTAssertNil(list[0].label)
        XCTAssertNil(list[0].colorHex)
        XCTAssertEqual(list[0].shownLabel, "slyy.ai")
        XCTAssertEqual(AccountList.colorHex(of: list[0], in: list), "#2B3BFF")
        // And round-trips with the new fields.
        var a = list[0]
        a.label = "Slyy"
        a.colorHex = "#1F9D55"
        let back = try JSONDecoder().decode(AccountSettings.self, from: JSONEncoder().encode(a))
        XCTAssertEqual(back.label, "Slyy")
        XCTAssertEqual(back.colorHex, "#1F9D55")
    }

    func testLabelFallbacks() {
        let work = account("anna@slyy.ai", name: "Anna Weber", label: "  Slyy ")
        XCTAssertEqual(work.shownLabel, "Slyy")
        let blank = account("anna@posteo.de", name: "Anna", label: " ")
        XCTAssertEqual(blank.shownLabel, "posteo.de", "an empty label falls back to the domain")
        XCTAssertEqual(AccountList.label(of: blank, among: [work, blank]), "posteo.de")
        // Two accounts of one domain: the display name tells them apart, else the address.
        let r2 = account("r2@example.com", name: "Rita")
        let r3 = account("r3@example.com")
        XCTAssertEqual(AccountList.label(of: r2, among: [r2, r3]), "Rita")
        XCTAssertEqual(AccountList.label(of: r3, among: [r2, r3]), "r3@example.com")
        XCTAssertEqual(AccountList.label(of: r3, among: [r3]), "example.com")
    }

    func testColoursByPlaceUnlessChosen() {
        let a = account("a@one.de"), b = account("b@two.de"), c = account("c@three.de", color: "#8e44ad"), d = account("d@four.de", color: "nope")
        let list = [a, b, c, d]
        XCTAssertEqual(AccountList.colorHex(of: a, in: list), "#2B3BFF")
        XCTAssertEqual(AccountList.colorHex(of: b, in: list), "#1F9D55")
        XCTAssertEqual(AccountList.colorHex(of: c, in: list), "#8E44AD", "a chosen colour wins")
        XCTAssertEqual(AccountList.colorHex(of: d, in: list), "#8E44AD", "an invalid one falls back to the palette (4th)")
        // A new account gets the first colour nobody shows.
        XCTAssertEqual(AccountList.freeColor(in: [a, b]), "#E67E22")
        XCTAssertEqual(AccountList.freeColor(in: [b]), "#1F9D55", "b alone shows the first palette colour, so the next is green")
        XCTAssertEqual(AccountList.freeColor(in: []), "#2B3BFF")
    }

    func testAddReplaceRemoveAndLaunchOrder() {
        let a = account("a@one.de"), b = account("b@two.de"), c = account("c@three.de")
        var list = AccountList.upsert(a, into: [])
        list = AccountList.upsert(b, into: list)
        list = AccountList.upsert(c, into: list)
        XCTAssertEqual(list.map(\.email), ["a@one.de", "b@two.de", "c@three.de"], "added at the end")
        var b2 = b
        b2.label = "Privat"
        list = AccountList.upsert(b2, into: list)
        XCTAssertEqual(list.map(\.email), ["a@one.de", "b@two.de", "c@three.de"], "an update keeps its place")
        XCTAssertEqual(list[1].label, "Privat")

        // Removing another account keeps the active one; removing the active one activates the next, else the one before.
        XCTAssertEqual(AccountList.nextActive(afterRemoving: c.id, from: list, active: a.id), a.id)
        XCTAssertEqual(AccountList.nextActive(afterRemoving: b.id, from: list, active: b.id), c.id)
        XCTAssertEqual(AccountList.nextActive(afterRemoving: c.id, from: list, active: c.id), b.id)
        XCTAssertNil(AccountList.nextActive(afterRemoving: a.id, from: [a], active: a.id))
        XCTAssertEqual(AccountList.nextActive(afterRemoving: a.id, from: list, active: nil), b.id)

        XCTAssertEqual(AccountList.launchOrder(list, preferred: c.id).map(\.id), [c.id, a.id, b.id])
        XCTAssertEqual(AccountList.launchOrder(list, preferred: UUID()).map(\.id), list.map(\.id), "unknown id: stored order")
        XCTAssertEqual(AccountList.launchOrder(list, preferred: nil).map(\.id), list.map(\.id))
    }

    /// On Dovecot as r2: the Inbox's unread count from STATUS, as the switcher shows it for an account not shown.
    func testInboxUnreadLive() async throws {
        let me = try TestAccount.local("r2@example.com")
        let mail = me.mail()
        let before = try await mail.inboxUnread()
        let subject = me.tagged("unread count")
        // Filed straight into the Inbox (unread), so the test needs only Dovecot.
        let raw = "From: \(me.address.address)\r\nTo: \(me.address.address)\r\nSubject: \(subject)\r\nMessage-ID: <\(UUID().uuidString)@example.com>\r\n\r\nx\r\n"
        let imap = try await me.imap()
        _ = try await imap.append(folder: "INBOX", message: Data(raw.utf8))
        await imap.logout()
        let arrived = try await TestAccount.waitForMail(mail, subjectContains: subject)
        let after = try await mail.inboxUnread()
        XCTAssertEqual(after, before + 1)
        try await mail.setFlag("\\Seen", on: true, for: arrived)
        let read = try await mail.inboxUnread()
        XCTAssertEqual(read, before)
        // A short-lived service, as the app uses for other accounts, gets the same number.
        let other = me.mail()
        let fresh = try await other.inboxUnread()
        XCTAssertEqual(fresh, before)
        await other.disconnect()
        await me.cleanUp(mail)
        await mail.disconnect()
    }
}
