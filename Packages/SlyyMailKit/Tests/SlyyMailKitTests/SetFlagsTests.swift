import XCTest
@testable import SlyyMailKit

/// "Not Junk" swaps $Junk for $NotJunk: one call per folder, both STOREs after a single SELECT.
final class SetFlagsTests: XCTestCase {
    override func tearDown() { Transport.factory = nil }

    func testSetFlagsAddsAndRemovesInOneSelectPerFolder() async throws {
        let lock = NSLock()
        var lines: [String] = []
        Transport.factory = { _ in
            DroppingIMAPConnection { line in
                let parts = line.split(separator: " ", maxSplits: 2).map(String.init)
                guard parts.count >= 2 else { return [] }
                let tag = parts[0]
                lock.withLock { lines.append(parts.dropFirst().joined(separator: " ")) }
                switch parts[1].uppercased() {
                case "CAPABILITY": return ["* CAPABILITY IMAP4rev1 LITERAL+ UIDPLUS MOVE", "\(tag) OK"]
                case "SELECT": return ["* 2 EXISTS", "* OK [UIDVALIDITY 1] ok", "\(tag) OK [READ-WRITE] selected"]
                case "LOGOUT": return ["* BYE", "\(tag) OK"]
                default: return ["\(tag) OK"]
                }
            }
        }
        let account = AccountSettings(email: "r9@example.com", imap: ServerEndpoint(host: "imap.test", port: 143, security: .plain), smtp: ServerEndpoint(host: "smtp.test", port: 587, security: .plain))
        let mail = MailService(account: account, password: "secret")
        func summary(_ uid: UInt32) -> MessageSummary {
            MessageSummary(uid: uid, folder: "Junk", flags: ["$Junk"], date: Date(), size: 1, from: [], to: [], cc: [], subject: "x", messageID: nil, hasAttachments: false, isInvite: false)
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
