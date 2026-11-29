import XCTest
@testable import SlyyMailKit

/// A contact's correspondence: mail from, to or copied to them, across folders, newest first.
final class CorrespondenceTests: XCTestCase {
    func testFindsMailWithTheContactInAnyFolder() async throws {
        let me = try TestAccount.local("r4@example.com")
        let mail = me.mail()
        let imap = try await me.imap()
        let nick = EmailAddress(name: "Nick Willer", address: "nick.\(me.token.lowercased())@bvmw.example")
        let other = EmailAddress(address: "someone@else.example")
        let fromHim = OutgoingMessage(from: nick, to: [me.address], subject: me.tagged("from Nick"), text: "a")
        let toHim = OutgoingMessage(from: me.address, to: [other], cc: [nick], subject: me.tagged("cc Nick"), text: "b")
        let unrelated = OutgoingMessage(from: other, to: [me.address], subject: me.tagged("not Nick"), text: "c")
        _ = try await imap.append(folder: "INBOX", message: fromHim.render())
        _ = try await imap.append(folder: "INBOX", message: unrelated.render())
        let sent = try await mail.folders().first { $0.specialUse == .sent }?.serverPath ?? "Sent"
        _ = try await imap.append(folder: sent, message: toHim.render())

        let hits = await mail.correspondence(with: [nick.address.uppercased()], in: ["INBOX", sent])
        let subjects = Set(hits.map(\.subject))
        XCTAssertTrue(subjects.contains(me.tagged("from Nick")))
        XCTAssertTrue(subjects.contains(me.tagged("cc Nick")), "Cc in Sent counts too")
        XCTAssertFalse(subjects.contains(me.tagged("not Nick")))
        XCTAssertEqual(hits.map(\.date), hits.map(\.date).sorted(by: >), "newest first")
        let none = await mail.correspondence(with: [], in: ["INBOX"])
        XCTAssertTrue(none.isEmpty)
        await me.cleanUp(mail)
        await mail.disconnect()
    }
}
