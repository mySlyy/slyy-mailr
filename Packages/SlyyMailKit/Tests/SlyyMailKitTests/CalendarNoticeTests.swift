import XCTest
@testable import SlyyMailKit

/// CRIE-CG-005: mails to attendees go out after the calendar is saved; when one fails, the change stays saved and
/// only the unsent mails are reported, to be sent again.
final class CalendarNoticeTests: XCTestCase {
    override func tearDown() { Transport.factory = nil }

    func testOnlyTheUnsentNoticesAreReported() async throws {
        // SMTP that accepts the first message and refuses every later one (552 at the end of DATA).
        let server = ScriptedServer.smtp(endOfData: { $0 == 1 ? "250 queued" : "552 mailbox full" })
        Transport.factory = { _ in server }
        let account = AccountSettings.test("org@example.com", name: "Org")
        let mail = MailService(account: account, password: "secret")
        let cal = CalendarService(account: account, password: "secret", mail: mail)
        let notices = ["REQUEST", "CANCEL"].map {
            CalendarService.Notice(to: [EmailAddress(address: "a@example.com")], subject: $0, text: "", method: $0, ics: "BEGIN:VCALENDAR\r\nEND:VCALENDAR")
        }
        let e = await assertThrows("the second mail is refused") { try await cal.send(notices, about: "Review") } as? CalendarService.NoticesNotSent
        XCTAssertEqual(e?.unsent.map(\.method), ["CANCEL"], "the invitation went out; only the cancellation is left")
        XCTAssertEqual(e?.localizedDescription.contains("Review"), true)
        await mail.disconnect()
    }
}
