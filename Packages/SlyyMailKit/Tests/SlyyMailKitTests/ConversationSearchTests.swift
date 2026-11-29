import XCTest
@testable import SlyyMailKit

/// CR46: the conversation search keeps the root and the message's own id, and the same 8 ids every time.
final class ConversationSearchTests: XCTestCase {
    override func tearDown() { Transport.factory = nil }

    let account = AccountSettings(email: "r5@example.com", displayName: "", imap: ServerEndpoint(host: "imap.test", port: 143, security: .plain),
                                  smtp: ServerEndpoint(host: "smtp.test", port: 25, security: .plain), caldavURL: "")

    func testUniqueKeepsOrderAndCollapsesCaseAndWhitespace() {
        XCTAssertEqual(MessageID.unique(["<r@x>", " <A@X> ", "<a@x>", "", "<b@x>", "<R@x>"]), ["<r@x>", "<A@X>", "<b@x>"])
    }

    /// The Message-IDs each UID SEARCH asked for, in order.
    func searchedIDs(_ store: FakeIMAPStore) -> [[String]] {
        store.log.filter { $0.contains("UID SEARCH") }.map { line in
            var seen = Set<String>()  // each id is asked three times (Message-ID, References, In-Reply-To)
            return line.split(separator: "\"").map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { $0.hasPrefix("<") && $0.hasSuffix(">") && seen.insert($0).inserted }
        }
    }

    func testLongThreadAlwaysSearchesRootAndOwnID() async throws {
        let refs = ["<root@x>"] + (1...11).map { "<m\($0)@x>" } + [" <M3@X> ", "<m5@x>"]
        let s = MessageSummary(uid: 1, folder: "INBOX", flags: [], date: Date(), size: 0, from: [], to: [], cc: [], subject: "Re: Plan",
                               messageID: "<own@x>", hasAttachments: false, isInvite: false, inReplyTo: "<m11@x>", references: refs)
        var runs: [[[String]]] = []
        for _ in 0..<3 {
            let store = FakeIMAPStore(uidplus: true)
            Transport.factory = { _ in store.server() }
            let mail = MailService(account: account, password: "secret")
            _ = try await mail.conversation(of: s)
            await mail.disconnect()
            let searched = searchedIDs(store)
            XCTAssertEqual(searched.count, 2, "Inbox and Sent")
            for ids in searched {
                XCTAssertEqual(ids.count, 8)
                XCTAssertEqual(Array(ids.prefix(3)), ["<root@x>", "<own@x>", "<m11@x>"], "root, own id, parent first")
                XCTAssertEqual(Set(ids.map { $0.lowercased() }).count, ids.count, "no id searched twice")
            }
            runs.append(searched)
        }
        XCTAssertEqual(runs[0], runs[1])
        XCTAssertEqual(runs[1], runs[2], "the same ids every time")
    }
}
