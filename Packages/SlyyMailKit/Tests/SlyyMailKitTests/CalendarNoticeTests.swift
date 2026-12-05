import XCTest
@testable import SlyyMailKit

/// CRIE-CG-005: mails to attendees go out after the calendar is saved; when one fails, the change stays saved and
/// only the unsent mails are reported, to be sent again.
final class CalendarNoticeTests: XCTestCase {
    override func tearDown() { Transport.factory = nil }

    /// SMTP that accepts the first message and refuses every later one (552 at the end of DATA).
    func smtp() -> ScriptedServer {
        var inData = false, accepted = 0
        return ScriptedServer(greeting: "220 smtp.test ready") { line in
            if inData {
                guard line == "." else { return [] }
                inData = false
                accepted += 1
                return [accepted == 1 ? "250 queued" : "552 mailbox full"]
            }
            switch line.split(separator: " ").first.map({ String($0).uppercased() }) ?? "" {
            case "EHLO": return ["250-smtp.test", "250 AUTH PLAIN"]
            case "AUTH": return ["235 ok"]
            case "DATA": inData = true; return ["354 go ahead"]
            case "QUIT": return ["221 bye"]
            default: return ["250 ok"]
            }
        }
    }

    func testOnlyTheUnsentNoticesAreReported() async throws {
        let server = smtp()
        Transport.factory = { _ in server }
        let account = AccountSettings(email: "org@example.com", displayName: "Org", imap: ServerEndpoint(host: "imap.test", port: 143, security: .plain),
                                      smtp: ServerEndpoint(host: "smtp.test", port: 25, security: .plain), caldavURL: "")
        let mail = MailService(account: account, password: "secret")
        let cal = CalendarService(account: account, password: "secret", mail: mail)
        let notices = ["REQUEST", "CANCEL"].map {
            CalendarService.Notice(to: [EmailAddress(address: "a@example.com")], subject: $0, text: "", method: $0, ics: "BEGIN:VCALENDAR\r\nEND:VCALENDAR")
        }
        do {
            try await cal.send(notices, about: "Review")
            XCTFail("the second mail is refused")
        } catch let e as CalendarService.NoticesNotSent {
            XCTAssertEqual(e.unsent.map(\.method), ["CANCEL"], "the invitation went out; only the cancellation is left")
            XCTAssertTrue(e.localizedDescription.contains("Review"))
        }
        await mail.disconnect()
    }
}
