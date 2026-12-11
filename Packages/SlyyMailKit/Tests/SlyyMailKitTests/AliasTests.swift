import XCTest
@testable import SlyyMailKit

final class AliasTests: XCTestCase {
    var account: AccountSettings {
        var a = AccountSettings(email: "anna@slyy.ai", displayName: "Anna Weber",
                                imap: ServerEndpoint(host: "h", port: 993, security: .tls), smtp: ServerEndpoint(host: "h", port: 587, security: .startTLS))
        a.aliases = [SenderIdentity(name: "Slyy Info", email: "info@slyy.ai", signature: "Slyy Team"), SenderIdentity(email: "rechnung@slyy.ai"), SenderIdentity(email: "")]
        return a
    }

    func testDefaultSender() {
        var a = account
        XCTAssertEqual(a.defaultIdentity.email, "anna@slyy.ai", "no default: the account address")
        a.defaultSender = "INFO@slyy.ai"
        XCTAssertEqual(a.defaultIdentity.email, "info@slyy.ai")
        XCTAssertEqual(a.defaultIdentity.signature, "Slyy Team")
        a.defaultSender = "gone@slyy.ai"
        XCTAssertEqual(a.defaultIdentity.email, "anna@slyy.ai", "a removed alias falls back to the account address")

        a.defaultSender = "info@slyy.ai"
        let direct = ParsedMessage(data: Data("From: k@x.de\r\nTo: anna@slyy.ai\r\nSubject: R\r\n\r\nx\r\n".utf8))
        XCTAssertEqual(a.identity(forReplyTo: direct).email, "anna@slyy.ai", "mail to the account address is answered from it")
        let toRechnung = ParsedMessage(data: Data("From: k@x.de\r\nTo: rechnung@slyy.ai\r\nSubject: R\r\n\r\nx\r\n".utf8))
        XCTAssertEqual(a.identity(forReplyTo: toRechnung).email, "rechnung@slyy.ai", "the addressed alias beats the default")
        let list = ParsedMessage(data: Data("From: k@x.de\r\nTo: team@lists.x.de\r\nDelivered-To: anna@slyy.ai\r\nSubject: R\r\n\r\nx\r\n".utf8))
        XCTAssertEqual(a.identity(forReplyTo: list).email, "info@slyy.ai", "list mail that names none of my addresses: the default")
        let toSales = ParsedMessage(data: Data("From: k@x.de\r\nTo: sales@SLYY.ai\r\nSubject: R\r\n\r\nx\r\n".utf8))
        XCTAssertEqual(a.identity(forReplyTo: toSales).email, "anna@slyy.ai", "another address of my domain: the first sender address of that domain")
        var b = a
        b.email = "ach@mc1.simplify-erp.de"
        let toOther = ParsedMessage(data: Data("From: k@x.de\r\nTo: team@slyy.ai\r\nDelivered-To: ach@mc1.simplify-erp.de\r\nSubject: R\r\n\r\nx\r\n".utf8))
        XCTAssertEqual(b.identity(forReplyTo: toOther).email, "info@slyy.ai", "login on another domain: the first alias of the domain written to")

        // Settings saved before 0.3.1 have no defaultSender.
        let old = try! JSONDecoder().decode(AccountSettings.self, from: JSONEncoder().encode(account))
        XCTAssertNil(old.defaultSender)
    }

    func testIdentitiesAndMine() {
        XCTAssertEqual(account.identities.map(\.email), ["anna@slyy.ai", "info@slyy.ai", "rechnung@slyy.ai"], "blank aliases are ignored")
        XCTAssertTrue(account.isMine("INFO@slyy.ai"))
        XCTAssertFalse(account.isMine("heiko@slyy.ai"))
    }

    func testReplyComesFromTheAddressTheMailWasSentTo() {
        let bcc = ParsedMessage(data: Data("From: k@x.de\r\nTo: list@x.de\r\nDelivered-To: rechnung@slyy.ai\r\nSubject: R\r\n\r\nx\r\n".utf8))
        XCTAssertEqual(account.identity(forReplyTo: bcc).email, "rechnung@slyy.ai", "Delivered-To catches Bcc/list mail")
    }

    func testReplyAllLeavesOutAllMyAddresses() {
        let m = ParsedMessage(data: Data("From: Heiko <heiko@slyy.ai>\r\nTo: info@slyy.ai, anna@slyy.ai, bob@x.de\r\nCc: rechnung@slyy.ai, carol@x.de\r\nSubject: Plan\r\nMessage-ID: <p@x>\r\n\r\nx\r\n".utf8))
        let id = account.identity(forReplyTo: m)
        let r = m.draft(.replyAll, me: id.address, myAddresses: account.myAddresses)
        XCTAssertEqual(r.from.address, "info@slyy.ai")
        XCTAssertEqual(r.to.map(\.address), ["heiko@slyy.ai", "bob@x.de"])
        XCTAssertEqual(r.cc.map(\.address), ["carol@x.de"])
    }

    func testReplyAllToMyOwnSentMessageKeepsRecipients() {
        let mine = ParsedMessage(data: Data("From: info@slyy.ai\r\nTo: k@x.de\r\nSubject: Angebot\r\n\r\nx\r\n".utf8))
        let r = mine.draft(.replyAll, me: EmailAddress(address: "info@slyy.ai"), myAddresses: account.myAddresses)
        XCTAssertEqual(r.to.map(\.address), ["k@x.de"], "replying to my own mail goes to its recipients")
    }

    func testSettingsFromOlderVersionsStillLoad() throws {
        var old = account
        old.aliases = nil
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as! [String: Any]
        json.removeValue(forKey: "aliases")
        let decoded = try JSONDecoder().decode(AccountSettings.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(decoded.identities.count, 1)
    }

    func testParticipantsTreatAliasesAsMe() {
        let s1 = MessageSummary(uid: 1, folder: "INBOX", date: Date(), size: 1, from: [EmailAddress(name: "Kunde K", address: "k@x.de")], subject: "a", messageID: "<1@x>")
        let s2 = MessageSummary(uid: 2, folder: "Sent", date: Date().addingTimeInterval(5), size: 1, from: [EmailAddress(address: "info@slyy.ai")], subject: "Re: a", messageID: "<2@x>", inReplyTo: "<1@x>", references: ["<1@x>"])
        let s3 = MessageSummary(uid: 3, folder: "Sent", date: Date().addingTimeInterval(9), size: 1, from: [EmailAddress(address: "anna@slyy.ai")], subject: "Re: a", messageID: "<3@x>", inReplyTo: "<2@x>", references: ["<1@x>", "<2@x>"])
        let t = MessageThreads.group([s1, s2, s3])[0]
        XCTAssertEqual(t.participants(mine: account.myAddresses), ["Kunde", "Me"])
    }
}

final class AliasIntegrationTests: XCTestCase {
    func testSendFromAliasUsesAliasAsSenderAndEnvelope() async throws {
        var bob = try TestAccount.local("bob@example.com", name: "Bob")
        bob.settings.aliases = [SenderIdentity(name: "Example Sales", email: "sales@example.com")]
        let alice = try TestAccount.local()
        let mail = bob.mail(), aliceMail = alice.mail()
        let subject = bob.tagged("Alias")
        try await mail.send(OutgoingMessage(from: bob.settings.identities[1].address, to: [alice.address], subject: subject, text: "hi"))
        let m = try await TestAccount.waitForMail(aliceMail) { $0.subject == subject }[0]
        XCTAssertEqual(m.from.first?.address, "sales@example.com")
        XCTAssertEqual(m.from.first?.name, "Example Sales")
        let raw = String(decoding: try await aliceMail.rawMessage(m), as: UTF8.self)
        XCTAssertTrue(raw.contains("Return-Path: <sales@example.com>"), "envelope sender is the alias")
        await alice.cleanUp(aliceMail)
        await bob.cleanUp(mail)
        await mail.disconnect()
        await aliceMail.disconnect()
    }
}

extension MailService {
    /// The message as the server stores it (headers included), from the cache or IMAP.
    func rawMessage(_ s: MessageSummary) async throws -> Data {
        if let cached = cache?.body(uid: s.uid, folder: s.folder, account: account.id) { return cached }
        return try await withIMAP { try await $0.fetchMessage(folder: s.folder, uid: s.uid) }
    }
}

final class AddressEntryTests: XCTestCase {
    func testPrefilledAndPastedListsBecomeEntries() {
        XCTAssertEqual(AddressEntry.entries("sam@cloudfest.com"), ["sam@cloudfest.com"], "a reply's prefilled To is a chip")
        let pasted = AddressEntry.typing("a@x.de; b@y.de, \"Weber, Anna\" <anna@z.de>\nc@w.de", chips: [])
        XCTAssertEqual(AddressEntry.chips(pasted), ["a@x.de", "b@y.de", "\"Weber, Anna\" <anna@z.de>"])
        XCTAssertEqual(AddressEntry.tokens(pasted).last, "c@w.de", "the last one stays editable")
        XCTAssertEqual(EmailAddress.parseList(pasted).map(\.address), ["a@x.de", "b@y.de", "anna@z.de", "c@w.de"])
    }

    func testSeparatorsAndSpaceFinishAnAddress() {
        XCTAssertEqual(AddressEntry.typing("mats@arctoslabs.com,", chips: ["sam@cloudfest.com"]), "sam@cloudfest.com, mats@arctoslabs.com, ")
        XCTAssertEqual(AddressEntry.typing("mats@arctoslabs.com ", chips: []), "mats@arctoslabs.com, ")
        XCTAssertEqual(AddressEntry.typing("Anna Weber ", chips: []), "Anna Weber ", "a name with spaces keeps typing")
        XCTAssertEqual(AddressEntry.typing("\"Weber, Anna\" <a", chips: []), "\"Weber, Anna\" <a", "no split inside quotes or <…>")
        XCTAssertEqual(AddressEntry.commit("a@x.de, b@y.de"), "a@x.de, b@y.de, ")
        XCTAssertEqual(AddressEntry.commit(" , "), "")
    }

    /// Writer and event editor offer contacts the same way (CRIE CR20).
    func testBackspaceSelectsTheLastChipThenRemovesIt() {
        XCTAssertEqual(AddressEntry.deleteKey(selected: nil, chips: 2, current: ""), .select(1), "1st Backspace selects")
        XCTAssertEqual(AddressEntry.deleteKey(selected: 1, chips: 2, current: ""), .remove(1), "second one removes it")
        XCTAssertEqual(AddressEntry.deleteKey(selected: 0, chips: 2, current: ""), .remove(0), "a clicked chip goes")
        XCTAssertEqual(AddressEntry.deleteKey(selected: nil, chips: 2, current: "an"), .ignore, "edits the typed text")
        XCTAssertEqual(AddressEntry.deleteKey(selected: nil, chips: 0, current: ""), .ignore, "no chip to select")
        XCTAssertEqual(AddressEntry.deleteKey(selected: 5, chips: 2, current: ""), .select(1), "stale selection")
    }

    func testOfferedHidesExactMatchAndTakenContacts() {
        let anna = EmailAddress(name: "Anna Weber", address: "anna@z.de"), annika = EmailAddress(name: "", address: "annika@z.de")
        XCTAssertEqual(AddressEntry.offered([anna, annika], current: "ann"), [anna, annika])
        XCTAssertEqual(AddressEntry.offered([anna, annika], current: "Anna@Z.de"), [], "typed exactly: nothing to pick")
        XCTAssertEqual(AddressEntry.offered([anna, annika], current: "ann", taken: [anna.id]), [annika], "already a guest")
        XCTAssertEqual(AddressEntry.offered([], current: "ann"), [])
    }
}

final class ChipFlowTests: XCTestCase {
    func testChipsWrapInsteadOfDisappearing() {
        // 5 chips of 200 pt + the typing field, in a 700 pt field: 3 per line, then the rest, then the cursor.
        let lines = ChipFlow.lines(widths: [200, 200, 200, 200, 200, 20], available: 700)
        XCTAssertEqual(lines, [0..<3, 3..<6])
        XCTAssertEqual(lines.flatMap { Array($0) }, Array(0..<6), "every chip is on some line")
    }

    func testTypingFieldMovesToTheNextLineWhenThereIsNoRoom() {
        XCTAssertEqual(ChipFlow.lines(widths: [300, 300, 10], available: 700), [0..<2, 2..<3], "needs 140 pt, only ~88 left")
        XCTAssertEqual(ChipFlow.lines(widths: [300, 10], available: 700), [0..<2])
        XCTAssertEqual(ChipFlow.lines(widths: [1000, 10], available: 700), [0..<1, 1..<2], "an over-long chip gets its own line")
        XCTAssertEqual(ChipFlow.lines(widths: [10], available: 700), [0..<1], "only the typing field")
    }
}
