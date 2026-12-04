import XCTest
@testable import SlyyMailKit

/// The writer's Subject is one line (field and sent header).
final class SubjectTests: XCTestCase {
    func testOneLine() {
        XCTAssertEqual(OutgoingMessage.oneLine("WA/2026/12/00012"), "WA/2026/12/00012")
        XCTAssertEqual(OutgoingMessage.oneLine("WA/2026/12/00012\n"), "WA/2026/12/00012")
        XCTAssertEqual(OutgoingMessage.oneLine("Angebot\r\nRechnung\n\nMahnung"), "Angebot Rechnung Mahnung")
        XCTAssertEqual(OutgoingMessage.oneLine("a\tb\u{2028}c"), "a b c")
        XCTAssertEqual(OutgoingMessage.oneLine(""), "")
    }

    func testSentSubjectHasNoLineBreak() {
        let m = OutgoingMessage(from: EmailAddress(address: "a@x.de"), to: [EmailAddress(address: "b@x.de")],
                                subject: "Erste\nZweite", text: "x")
        let raw = String(decoding: m.render(), as: UTF8.self)
        XCTAssertTrue(raw.contains("\r\nSubject: Erste Zweite\r\n"), raw)
    }
}
