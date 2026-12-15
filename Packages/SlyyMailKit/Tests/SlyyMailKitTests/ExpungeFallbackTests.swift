import XCTest
@testable import SlyyMailKit

/// Permanent deletion only ever removes the targeted messages: UID EXPUNGE with UIDPLUS. Without it a plain EXPUNGE would take along
/// messages another client only marked deleted, so nothing changes (unsupported), except stale drafts, which are only marked \Deleted.
final class ExpungeFallbackTests: TransportTestCase {
    /// A server without MOVE (UIDPLUS only if `uidplus`); its INBOX has UIDs 1...5, 4 and 5 marked \Deleted elsewhere.
    func client(uidplus: Bool) async throws -> (IMAPClient, FakeIMAPStore) {
        let box = FakeIMAPStore(uidplus: uidplus)
        box.folders["INBOX"] = (UInt32(1)...5).map { .init(uid: $0, messageID: "<\($0)@x>", deleted: $0 >= 4) }
        box.nextUID = 6
        Transport.factory = { _ in box.server() }
        let c = IMAPClient(endpoint: ServerEndpoint(host: "imap.test", port: 143, security: .plain))
        try await c.connect(user: "r3@example.com", password: "secret")
        return (c, box)
    }

    func testMoveWithUIDPLUSRemovesOnlyTheTarget() async throws {
        let (c, box) = try await client(uidplus: true)
        try await c.move(folder: "INBOX", uids: [2], to: "Archive")
        XCTAssertEqual(box.folders["Archive"]?.map(\.messageID), ["<2@x>"])
        XCTAssertEqual(box.uids("INBOX"), [1, 3, 4, 5], "the archived message is gone from INBOX")
        XCTAssertEqual(box.folders["INBOX"]?.map(\.deleted), [false, false, true, true], "marked by another client: kept, marked")
        XCTAssertFalse(box.log.contains { $0.hasSuffix(" EXPUNGE") || $0.contains(" MOVE ") }, "no MOVE, no plain EXPUNGE")
    }

    func testWithoutUIDPLUSNothingIsCopiedOrRemoved() async throws {
        let (c, box) = try await client(uidplus: false)
        let moved = await assertThrows { try await c.move(folder: "INBOX", uids: [2], to: "Archive") }
        let expunged = await assertThrows { try await c.expunge(folder: "INBOX", uids: [1, 3]) }
        for e in [moved, expunged] { guard case IMAPError.unsupported? = e else { return XCTFail("expected unsupported: \(String(describing: e))") } }
        XCTAssertNil(box.folders["Archive"], "the destination stays empty")
        XCTAssertEqual(box.uids("INBOX"), [1, 2, 3, 4, 5])
        XCTAssertEqual(box.folders["INBOX"]?.map(\.deleted), [false, false, false, true, true])
        XCTAssertFalse(box.log.contains { $0.contains("STORE") || $0.hasSuffix(" EXPUNGE") })
    }
}
