import XCTest
@testable import SlyyMailKit
#if canImport(Glibc)
import Glibc
#endif

/// CR71-CR78 (check 2, low): shared search/identity/connect helpers, one Subject decode, calendar methods, a copy-free socket stream.
final class LibraryLowCRIETests: TransportTestCase {
    private let account = AccountSettings.test("l1@example.com", smtpPort: 587)

    // MARK: CR71

    /// unread, search, correspondence and conversation each SELECT, SEARCH and fetch the hits' summaries.
    func testSearchesSelectSearchAndFetch() async throws {
        let server = IMAPRetryTests.Server(dropOn: "-")
        Transport.factory = { _ in server.connect() }
        let mail = MailService(account: account, password: "secret")
        let unread = try await mail.unread(in: "INBOX")
        let found = try await mail.search(in: "INBOX", text: "hi")
        let mine = await mail.correspondence(with: ["a@x.de"], in: ["INBOX"])
        for list in [unread, found, mine] { XCTAssertEqual(list.map(\.uid), [7]) }
        XCTAssertEqual(server.count("UID SEARCH"), 3)
        XCTAssertEqual(server.count("UID FETCH"), 3)
        XCTAssertEqual(server.count("SELECT"), 1, "the folder stays selected")
        let none = try await mail.search(in: "INBOX", text: "  ")
        XCTAssertEqual(none, [])
        XCTAssertEqual(server.count("UID SEARCH"), 3, "an empty query searches nothing")
    }

    // MARK: CR72

    func testIdentityAndUnique() {
        let a = MessageSummary.test(1, id: "<A@x>"), a2 = MessageSummary.test(5, folder: "Sent", id: "<a@x>")
        let b = MessageSummary.test(2), c = MessageSummary.test(2, folder: "Sent")
        XCTAssertEqual(a.identity, a2.identity, "same Message-ID, any case, any folder")
        XCTAssertNotEqual(b.identity, c.identity, "no Message-ID: folder and UID")
        XCTAssertEqual(MessageThreads.unique([a, b, a2, c, b]).map(\.id), [a.id, b.id, c.id])
        // Two messages without Message-ID but with different subjects stay separate conversations.
        var d = c
        d.subject = "other"
        XCTAssertEqual(MessageThreads.group([b, d]).count, 2)
    }

    // MARK: CR73

    func testConnectIMAPUsesTokenSourceElsePassword() async throws {
        let logins = Locked<[String]>([])
        Transport.factory = { _ in
            DroppingIMAPConnection { line in
                guard case let (tag, cmd, _)? = imapCommand(line) else { return [] }
                if cmd == "LOGIN" { logins.value.append(line) }
                return imapOK(tag, cmd, caps: "IMAP4rev1")
            }
        }
        _ = try await MailService.connectIMAP(account, password: "pw", tokenSource: nil)
        _ = try await MailService.connectIMAP(account, password: "pw", tokenSource: { "fresh" })
        XCTAssertEqual(logins.value.map { $0.split(separator: " ").last.map(String.init) }, ["\"pw\"", "\"fresh\""])
    }

    /// The watcher (now on the shared connect) still stops for good when the server refuses the login.
    func testWatcherStopsWhenLoginIsRejected() async throws {
        let connections = Locked(0)
        Transport.factory = { _ in
            connections.value += 1
            return DroppingIMAPConnection { line in
                guard case let (tag, cmd, _)? = imapCommand(line) else { return [] }
                return cmd == "LOGIN" ? ["\(tag) NO [AUTHENTICATIONFAILED] wrong"] : ["\(tag) OK"]
            }
        }
        let rejected = Locked(0)
        let watcher = MailWatcher(account: account, password: "wrong")
        await watcher.setBackoffUnit(1_000_000)
        await watcher.start(onChange: { _ in }, onLoginRejected: { rejected.value += 1 })
        try await waitUntil("the refused login") { rejected.value > 0 }
        try await Task.sleep(nanoseconds: 50_000_000)
        await watcher.stop()
        XCTAssertEqual(rejected.value, 1)
        XCTAssertEqual(connections.value, 1, "no retry with a password that can't work")
    }

    // MARK: CR76

    func testSummaryDecodesSubject() throws {
        let header = "Subject: =?UTF-8?Q?Einladung:_Gr=C3=BC=C3=9Fe?=\r\nContent-Type: text/plain\r\n\r\n"
        let line: [IMAPValue] = [.atom("1"), .atom("FETCH"), .list([.atom("UID"), .atom("3"), .atom("BODY[HEADER.FIELDS (SUBJECT)]"), .string(Data(header.utf8))])]
        let s = try XCTUnwrap(IMAPClient.summary(from: line, folder: "INBOX"))
        XCTAssertEqual(s.subject, "Einladung: Grüße")
        XCTAssertTrue(s.isInvite, "the invite check sees the decoded subject")
    }

    // MARK: CR77

    func testRenderedMessageKeepsCalendarMethods() {
        func ics(_ method: String?) -> String {
            "BEGIN:VCALENDAR\r\nVERSION:2.0\r\n" + (method.map { "METHOD:\($0)\r\n" } ?? "")
                + "BEGIN:VEVENT\r\nUID:u1@x\r\nDTSTART:20261130T090000Z\r\nSUMMARY:Planung\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n"
        }
        let part = { (body: String) in "--b\r\nContent-Type: text/calendar; charset=utf-8\r\n\r\n\(body)" }
        let raw = "From: a@x.de\r\nSubject: s\r\nMIME-Version: 1.0\r\nContent-Type: multipart/mixed; boundary=\"b\"\r\n\r\n"
            + "--b\r\nContent-Type: text/plain\r\n\r\nhi\r\n" + part(ics("REPLY")) + part(ics(nil)) + "--b--\r\n"
        let r = RenderedMessage(ParsedMessage(data: Data(raw.utf8)))
        XCTAssertEqual(r.calendarParts.map(\.method), ["REPLY", nil])
        XCTAssertEqual(r.calendarParts.map { $0.ics.contains("UID:u1@x") }, [true, true])
        XCTAssertEqual(r.invite?.method, "REPLY")
        XCTAssertEqual(r.invite?.event.summary, "Planung")
    }

    // MARK: CR78

    #if canImport(Glibc)
    func testFDByteStreamMovesLargeWritesAndReadsWhatArrived() async throws {
        var fds: [Int32] = [0, 0]
        XCTAssertEqual(socketpair(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0, &fds), 0)
        let a = FDByteStream(fd: fds[0]), b = FDByteStream(fd: fds[1])
        XCTAssertEqual(a.readTimeout, 300)
        let payload = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        let writer = Task { try await a.write(payload); try await a.write(Data()); a.close() }
        var got = Data()
        while true { do { got += try await b.read(maxLength: 64 * 1024) } catch TransportError.closed { break } }
        try await writer.value
        XCTAssertEqual(got, payload)
        await assertThrows("writing to a closed stream fails") { try await a.write(Data("x".utf8)) }
        b.close()
    }

    func testConnectTCPReachesALocalListener() async throws {
        let (listener, port) = try XCTUnwrap(listeningSocket(), "binds and listens")
        defer { close(listener) }
        let client = try await FDByteStream.connectTCP(host: "127.0.0.1", port: port)
        let server = FDByteStream(fd: accept(listener, nil, nil))
        try await server.write(Data("* OK\r\n".utf8))
        let got = try await client.read(maxLength: 100)
        XCTAssertEqual(String(decoding: got, as: UTF8.self), "* OK\r\n")
        client.close()
        server.close()
    }
    #endif
}
