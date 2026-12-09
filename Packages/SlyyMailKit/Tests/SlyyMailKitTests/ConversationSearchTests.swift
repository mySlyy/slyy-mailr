import XCTest
@testable import SlyyMailKit

/// CR46: the conversation search keeps the root and the message's own id, and the same 8 ids every time.
final class ConversationSearchTests: TransportTestCase {
    let account = AccountSettings.test("r5@example.com")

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

    /// The store after opening the conversation of `s` (with an Archive folder if `archive`).
    func opened(_ s: MessageSummary, archive: Bool = false) async throws -> FakeIMAPStore {
        let store = FakeIMAPStore(uidplus: true), mail = store.service(account)
        if archive {
            store.list.append(#"* LIST (\HasNoChildren \Archive) "/" "Archive""#)
            store.folders["Archive"] = []
        }
        _ = try await mail.conversation(of: s)
        await mail.disconnect()
        return store
    }

    func testLongThreadAlwaysSearchesRootAndOwnID() async throws {
        let refs = ["<root@x>"] + (1...11).map { "<m\($0)@x>" } + [" <M3@X> ", "<m5@x>"]
        let s = MessageSummary(uid: 1, folder: "INBOX", date: Date(), subject: "Re: Plan", messageID: "<own@x>", inReplyTo: "<m11@x>",
                               references: refs)
        var runs: [[[String]]] = []
        for _ in 0..<3 {
            let searched = searchedIDs(try await opened(s))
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

    /// A conversation opened from a Sent message also searches the Inbox (their replies), not just Sent; and the Archive
    /// (an archived conversation's earlier mails, when a new reply arrives), which is not created when missing.
    func testSentMessageAlsoSearchesInboxAndArchive() async throws {
        let s = MessageSummary(uid: 1, folder: "Sent", flags: ["\\Seen"], date: Date(), subject: "Bug", messageID: "<own@x>")
        let store = try await opened(s)
        let selects = store.log.filter { $0.contains("SELECT") }.joined(separator: "\n")
        XCTAssertTrue(selects.contains("INBOX"), "the Inbox is searched too")
        XCTAssertEqual(searchedIDs(store).count, 2, "Sent and Inbox, each once")
        XCTAssertFalse(store.log.contains { $0.contains("CREATE") }, "a missing archive is not created")
        let archived = try await opened(s, archive: true)
        XCTAssertTrue(archived.log.contains { $0.contains("SELECT") && $0.contains("Archive") })
        XCTAssertEqual(searchedIDs(archived).count, 3, "Sent, Inbox and Archive")
    }
}
