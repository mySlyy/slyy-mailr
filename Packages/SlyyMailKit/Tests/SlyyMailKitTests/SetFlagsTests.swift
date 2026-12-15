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
                return imapOK(tag, cmd, exists: 2)
            }
        }
        let mail = MailService(account: .test("r9@example.com", smtpPort: 587), password: "secret")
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
