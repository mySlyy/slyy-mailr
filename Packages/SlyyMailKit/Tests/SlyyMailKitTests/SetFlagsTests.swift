import XCTest
@testable import SlyyMailKit

/// "Not Junk" swaps $Junk for $NotJunk: one call per folder, both STOREs after a single SELECT.
final class SetFlagsTests: TransportTestCase {
    func testSetFlagsAddsAndRemovesInOneSelectPerFolder() async throws {
        let lock = NSLock()
        var lines: [String] = []
        Transport.factory = { _ in
            DroppingIMAPConnection { line in
                guard case let (tag, cmd, _)? = imapCommand(line) else { return [] }
                lock.withLock { lines.append(String(line.dropFirst(tag.count + 1))) }
                switch cmd {
                case "CAPABILITY": return ["* CAPABILITY IMAP4rev1 LITERAL+ UIDPLUS MOVE", "\(tag) OK"]
                case "SELECT": return ["* 2 EXISTS", "* OK [UIDVALIDITY 1] ok", "\(tag) OK [READ-WRITE] selected"]
                case "LOGOUT": return ["* BYE", "\(tag) OK"]
                default: return ["\(tag) OK"]
                }
            }
        }
        let account = AccountSettings.test("r9@example.com", smtpPort: 587)
        let mail = MailService(account: account, password: "secret")
        func summary(_ uid: UInt32) -> MessageSummary {
            MessageSummary(uid: uid, folder: "Junk", flags: ["$Junk"], date: Date(), size: 1, subject: "x")
        }
        try await mail.setFlags(add: ["$NotJunk"], remove: ["$Junk"], for: [summary(3), summary(5)])
        let sent = lock.withLock { lines }
        XCTAssertEqual(sent.filter { $0.uppercased().hasPrefix("SELECT") }.count, 1, sent.joined(separator: "\n"))
        let stores = sent.filter { $0.uppercased().hasPrefix("UID STORE") }
        XCTAssertEqual(stores.count, 2, sent.joined(separator: "\n"))
        XCTAssertTrue(stores.contains { $0.contains("+FLAGS.SILENT ($NotJunk)") && $0.contains("3") && $0.contains("5") }, stores.joined(separator: "\n"))
        XCTAssertTrue(stores.contains { $0.contains("-FLAGS.SILENT ($Junk)") }, stores.joined(separator: "\n"))
    }
}
