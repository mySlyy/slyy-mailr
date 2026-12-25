import XCTest
@testable import SlyyMailKit

/// "Not Junk" swaps $Junk for $NotJunk: one call per folder, both STOREs after a single SELECT.
final class SetFlagsTests: TransportTestCase {
    func testSetFlagsAddsAndRemovesInOneSelectPerFolder() async throws {
        let (store, mail) = FakeIMAPStore.service(uidplus: true, .test("r9@example.com"))
        try await mail.setFlags(add: ["$NotJunk"], remove: ["$Junk"], for: [3, 5].map { .test($0, folder: "Junk", flags: ["$Junk"]) })
        let sent = store.log.map { String($0.drop { $0 != " " }.dropFirst()) } // without the tag
        XCTAssertEqual(sent.filter { $0.uppercased().hasPrefix("SELECT") }.count, 1, sent.joined(separator: "\n"))
        let stores = sent.filter { $0.uppercased().hasPrefix("UID STORE") }
        XCTAssertEqual(stores.count, 2, sent.joined(separator: "\n"))
        XCTAssertTrue(stores.contains { $0.contains("+FLAGS.SILENT ($NotJunk)") && $0.contains("3") && $0.contains("5") }, stores.joined(separator: "\n"))
        XCTAssertTrue(stores.contains { $0.contains("-FLAGS.SILENT ($Junk)") }, stores.joined(separator: "\n"))
    }
}
