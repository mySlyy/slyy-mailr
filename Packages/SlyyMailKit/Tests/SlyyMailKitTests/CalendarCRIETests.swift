import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import SlyyMailKit

/// Recurring series are expanded from the visible range, not from their start (CRIE CR9).
final class RecurrenceRangeTests: XCTestCase {
    let berlin = TimeZone(identifier: "Europe/Berlin")!

    func date(_ s: String) -> Date { ICalTime.parse(s, tzid: berlin.identifier)!.date }

    func series(_ rrule: String, start: String) -> CalendarEvent {
        let s = date(start)
        return CalendarEvent(uid: "r-\(rrule)", summary: "x", start: s, end: s.addingTimeInterval(3600), timeZoneID: berlin.identifier,
                             recurrence: RecurrenceRule(rrule, defaultZone: berlin))
    }

    func testOldDailySeriesStillShowsInARecentWeek() {
        let daily = series("FREQ=DAILY", start: "20050103T090000")
        let week = ICalendarReader.expand([daily], from: date("20261123T000000"), to: date("20261130T000000"), defaultZone: berlin)
        XCTAssertEqual(week.map(\.start), (23...29).map { date("202611\($0)T090000") })
        // An occurrence that began before the range but still runs is included.
        let late = ICalendarReader.expand([daily], from: date("20261123T093000"), to: date("20261123T120000"), defaultZone: berlin)
        XCTAssertEqual(late.map(\.start), [date("20261123T090000")])
    }

    /// With a range start, the result equals the full expansion cut to the range.
    func testRangeStartMatchesFullExpansion() {
        let rangeEnd = date("20270301T000000")
        for (rule, start) in [("FREQ=WEEKLY;BYDAY=MO,WE,FR", "20190107T080000"), ("FREQ=WEEKLY;INTERVAL=2;BYDAY=TU,TH", "20200102T080000"),
                              ("FREQ=MONTHLY;BYMONTHDAY=31", "20180131T100000"), ("FREQ=MONTHLY;BYDAY=-1FR", "20170127T100000"),
                              ("FREQ=MONTHLY;INTERVAL=3", "20160215T100000"), ("FREQ=YEARLY", "20000229T100000"),
                              ("FREQ=DAILY;INTERVAL=3", "20240101T070000"), ("FREQ=WEEKLY;BYDAY=MO;COUNT=400", "20220103T080000")] {
            let r = RecurrenceRule(rule, defaultZone: berlin)!
            let s = date(start)
            for from in [date("20261001T000000"), date("20261117T080000"), s, s.addingTimeInterval(-86400)] {
                let full = r.occurrences(start: s, zone: berlin, rangeEnd: rangeEnd, limit: 100_000).filter { $0 >= from }
                XCTAssertEqual(r.occurrences(start: s, zone: berlin, rangeStart: from, rangeEnd: rangeEnd), full, "\(rule) from \(from)")
            }
        }
    }

    func testCountIsStillCountedFromTheSeriesStart() {
        let r = RecurrenceRule("FREQ=DAILY;COUNT=10", defaultZone: berlin)!
        let s = date("20261101T090000")
        XCTAssertEqual(r.occurrences(start: s, zone: berlin, rangeStart: date("20261108T000000"), rangeEnd: date("20261201T000000")),
                       (8...10).map { date("202611\(String(format: "%02d", $0))T090000") })
        XCTAssertEqual(r.occurrences(start: s, zone: berlin, rangeStart: date("20261111T000000"), rangeEnd: date("20261201T000000")), [])
    }

    func testOnlyOccurrencesInTheRangeCountTowardTheLimit() {
        let r = RecurrenceRule("FREQ=DAILY;COUNT=9000", defaultZone: berlin)!
        let hits = r.occurrences(start: date("20050103T090000"), zone: berlin, rangeStart: date("20261123T000000"), rangeEnd: date("20261130T000000"))
        XCTAssertEqual(hits.count, 7)
    }
}

/// Records the requests a CalDAVClient sends (with bodies) and answers from `answer`.
final class CalDAVRecorder: URLProtocol {
    nonisolated(unsafe) static var bodies: [String] = []
    nonisolated(unsafe) static var answer = (207, "")

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            var buf = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable { let n = stream.read(&buf, maxLength: buf.count); if n <= 0 { break }; body.append(buf, count: n) }
            stream.close()
        }
        Self.bodies.append("\(request.httpMethod ?? "") \(request.url!.path)\n" + String(decoding: body, as: UTF8.self))
        let resp = HTTPURLResponse(url: request.url!, statusCode: Self.answer.0, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/xml"])!
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(Self.answer.1.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// Finding an event by UID asks the server for that UID instead of downloading ±2 years (CRIE CR8).
final class CalDAVUIDQueryTests: XCTestCase {
    func testObjectByUIDSendsAUIDFilterAndKeepsOnlyTheExactUID() async throws {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [CalDAVRecorder.self]
        let client = CalDAVClient(baseURL: URL(string: "https://dav.example.org/")!, username: "u", password: "p", configuration: cfg)
        func ics(_ uid: String) -> String { "BEGIN:VCALENDAR\nVERSION:2.0\nBEGIN:VEVENT\nUID:\(uid)\nDTSTART:20400101T100000Z\nSUMMARY:x\nEND:VEVENT\nEND:VCALENDAR" }
        func ok(_ href: String, _ uid: String) -> String {
            "<D:response><D:href>\(href)</D:href><D:propstat><D:prop><D:getetag>\"e\"</D:getetag><C:calendar-data>\(ics(uid))</C:calendar-data></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>"
        }
        // text-match is a substring match, so the server may also return a longer UID.
        CalDAVRecorder.answer = (207, #"<D:multistatus xmlns:D="DAV:" xmlns:C="urn:ietf:params:xml:ns:caldav">"# + ok("/cal/a.ics", "abc-1-x") + ok("/cal/b.ics", "abc-1") + "</D:multistatus>")
        CalDAVRecorder.bodies = []
        let cal = CalDAVCalendar(url: "https://dav.example.org/cal/", name: "c", color: nil, ctag: nil, isReadOnly: false)
        let hit = try await client.object(uid: "abc-1", in: cal)
        XCTAssertEqual(hit?.url, "https://dav.example.org/cal/b.ics")
        XCTAssertEqual(CalDAVRecorder.bodies.count, 1)
        let body = try XCTUnwrap(CalDAVRecorder.bodies.first)
        XCTAssertTrue(body.hasPrefix("REPORT /cal"), body)
        XCTAssertTrue(body.contains(#"<c:prop-filter name="UID"><c:text-match collation="i;octet">abc-1</c:text-match></c:prop-filter>"#), body)
        XCTAssertTrue(body.contains(#"<c:comp-filter name="VEVENT">"#), body)
        XCTAssertFalse(body.contains("time-range"), body)
    }

    /// On Radicale as r1: an event years outside ±2 years is found by its UID.
    func testFindObjectFindsAFarEventLive() async throws {
        let me = try TestAccount.local("r1@example.com")
        let mail = me.mail()
        let service = me.calendar(mail)
        try await me.withTestCalendar { client, cal in
            let start = Date().addingTimeInterval(9 * 365 * 86400)
            let far = CalendarEvent(summary: me.tagged("far"), start: start, end: start.addingTimeInterval(3600))
            let stored = try await client.put(ics: ICalendarWriter.object(far), uid: far.uid, calendarURL: cal.url)
            let found = try await service.findObject(uid: far.uid)
            XCTAssertEqual(found?.url, stored.url)
            let none = try await service.findObject(uid: far.uid + "-nope")
            XCTAssertNil(none)
        }
    }
}

#if canImport(Glibc)
import Glibc

/// A local SMTP server that accepts everything and records each message's envelope recipients and subject.
final class RecordingSMTPServer: @unchecked Sendable {
    struct Message { var recipients: [String]; var subject: String }
    private let lock = NSLock()
    private var _messages: [Message] = []
    var messages: [Message] { lock.withLock { _messages } }
    private let fd: Int32
    let port: Int

    init() {
        let fd = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        self.fd = fd
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        _ = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        listen(fd, 8)
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
        port = Int(UInt16(bigEndian: addr.sin_port))
        Thread { [self] in
            while true {
                let c = accept(fd, nil, nil)
                guard c >= 0 else { return }
                Thread { self.serve(c) }.start()
            }
        }.start()
    }

    func stop() { shutdown(fd, Int32(SHUT_RDWR)); close(fd) }

    private func serve(_ c: Int32) {
        defer { close(c) }
        func say(_ s: String) { _ = (s + "\r\n").withCString { write(c, $0, strlen($0)) } }
        var pending = Data()
        func line() -> String? {
            while true {
                if let nl = pending.firstIndex(of: 0x0A) {
                    let l = String(decoding: pending[pending.startIndex..<nl], as: UTF8.self).trimmingCharacters(in: .newlines)
                    pending = Data(pending[(nl + 1)...])
                    return l
                }
                var buf = [UInt8](repeating: 0, count: 4096)
                let n = read(c, &buf, buf.count)
                if n <= 0 { return nil }
                pending.append(buf, count: n)
            }
        }
        say("220 test")
        var rcpts: [String] = []
        while let l = line() {
            let u = l.uppercased()
            if u.hasPrefix("EHLO") { say("250-test"); say("250 AUTH PLAIN") }
            else if u.hasPrefix("AUTH") { say("235 ok") }
            else if u.hasPrefix("MAIL") { rcpts = []; say("250 ok") }
            else if u.hasPrefix("RCPT") { rcpts.append(String(l.drop { $0 != "<" }.dropFirst().prefix { $0 != ">" }).lowercased()); say("250 ok") }
            else if u == "DATA" {
                say("354 go")
                var subject = ""
                while let d = line(), d != "." { if d.hasPrefix("Subject: ") { subject = String(d.dropFirst(9)) } }
                lock.withLock { _messages.append(Message(recipients: rcpts, subject: subject)) }
                say("250 queued")
            } else if u == "QUIT" { say("221 bye"); return }
            else { say("250 ok") }
        }
    }
}

/// Meetings organised from an alias are mine: invitations go to the others, never to my own addresses (CRIE CR1).
final class AliasOrganizerTests: XCTestCase {
    func testIsOrganizedByAnyOfMyAddresses() {
        let s = Date()
        var e = CalendarEvent(summary: "x", start: s, end: s, organizer: EmailAddress(name: "", address: "Info@Example.com"))
        XCTAssertTrue(e.isOrganized(byAnyOf: ["me@example.com", "info@example.com"]))
        XCTAssertFalse(e.isOrganized(byAnyOf: ["me@example.com"]))
        e.organizer = nil
        XCTAssertTrue(e.isOrganized(byAnyOf: []))
    }

    /// Radicale as r1 (alias r1.alias@): mails go to a local recording SMTP server.
    func testAliasOrganisedMeetingSavesAndDeletesLive() async throws {
        var me = try TestAccount.local("r1@example.com")
        let smtp = RecordingSMTPServer()
        defer { smtp.stop() }
        me.settings.smtp = ServerEndpoint(host: "127.0.0.1", port: smtp.port, security: .plain)
        me.settings.aliases = [SenderIdentity(name: "R1 Alias", email: "r1.alias@example.com")]
        let mine: Set<String> = ["r1@example.com", "r1.alias@example.com"]
        let mail = me.mail()
        let service = me.calendar(mail)
        try await me.withTestCalendar { _, cal in
            let start = Date().addingTimeInterval(3 * 86400)
            var e = CalendarEvent(summary: me.tagged("alias meeting"), start: start, end: start.addingTimeInterval(3600),
                                  organizer: EmailAddress(name: "R1 Alias", address: "R1.Alias@example.com"),
                                  attendees: [Attendee(email: "guest@example.org"), Attendee(email: "r1@example.com", status: .accepted)])
            e.calendarURL = cal.url
            let saved = try await service.save(e)
            XCTAssertEqual(smtp.messages.count, 1, "one invitation")
            XCTAssertEqual(smtp.messages.first?.recipients, ["guest@example.org"])
            XCTAssertTrue(smtp.messages.first?.subject.hasPrefix("Invitation:") == true)

            // Moving it resets the guest's answer, not mine.
            var moved = saved
            moved.start = start.addingTimeInterval(3600)
            moved.end = moved.start.addingTimeInterval(3600)
            let updated = try await service.save(moved)
            XCTAssertEqual(updated.status(of: "r1.alias@example.com"), .accepted)
            XCTAssertEqual(updated.status(of: "r1@example.com"), .accepted)
            XCTAssertEqual(updated.status(of: "guest@example.org"), .needsAction)
            XCTAssertEqual(smtp.messages.count, 2)
            XCTAssertEqual(smtp.messages.last?.recipients, ["guest@example.org"])

            try await service.delete(updated)
            XCTAssertEqual(smtp.messages.count, 3)
            XCTAssertEqual(smtp.messages.last?.recipients, ["guest@example.org"])
            XCTAssertTrue(smtp.messages.last?.subject.hasPrefix("Cancelled:") == true)
            XCTAssertFalse(smtp.messages.contains { !mine.isDisjoint(with: $0.recipients) }, "nothing mailed to myself")
        }
    }
}
#endif

/// Calendar grids split events by day once per redraw; each day's slice equals the old per-cell filter (CRIE CR29).
final class EventsByDayTests: XCTestCase {
    let berlin = TimeZone(identifier: "Europe/Berlin")!
    var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = berlin; return c }

    func date(_ s: String) -> Date { ICalTime.parse(s, tzid: berlin.identifier)!.date }

    func event(_ id: String, _ start: String, _ end: String, allDay: Bool = false) -> CalendarEvent {
        CalendarEvent(uid: id, summary: id, start: date(start), end: date(end), isAllDay: allDay, timeZoneID: allDay ? nil : berlin.identifier)
    }

    func testSlicesEqualPerDayFilter() {
        // Six weeks over the DST change (25 Oct 2026), like the month grid.
        let first = date("20261019T000000")
        let days = (0..<42).map { cal.date(byAdding: .day, value: $0, to: first)! }
        let events = [
            event("normal", "20261020T090000", "20261020T100000"),
            event("late", "20261020T230000", "20261021T010000"),
            event("allday", "20261022T000000", "20261023T000000", allDay: true),
            event("allday3", "20261024T000000", "20261027T000000", allDay: true),
            event("multi", "20261025T120000", "20261103T080000"),
            event("zero", "20261028T150000", "20261028T150000"),
            event("zeroMidnight", "20261029T000000", "20261029T000000"),
            event("endsAtMidnight", "20261030T220000", "20261031T000000"),
            event("before", "20261001T090000", "20261002T090000"),
            event("spansAll", "20261001T090000", "20261231T090000"),
            event("after", "20261201T090000", "20261201T100000"),
            event("zeroAtEnd", "20261130T000000", "20261130T000000"),
            event("normal2", "20261020T080000", "20261020T083000"),
        ]
        let byDay = CalendarEvent.byDay(events, days: days, calendar: cal)
        XCTAssertEqual(byDay.count, days.count)
        for d in days {
            let end = cal.date(byAdding: .day, value: 1, to: d)!
            XCTAssertEqual(byDay[d]?.map(\.uid), events.filter { $0.overlaps(d, end) }.map(\.uid), "\(d)")
        }
        XCTAssertEqual(byDay[date("20261020T000000")]?.map(\.uid), ["normal", "late", "spansAll", "normal2"], "input order kept")
        XCTAssertEqual(byDay[date("20261021T000000")]?.map(\.uid), ["late", "spansAll"])
        XCTAssertEqual(byDay[date("20261026T000000")]?.map(\.uid), ["allday3", "multi", "spansAll"])
        XCTAssertEqual(byDay[date("20261027T000000")]?.map(\.uid), ["multi", "spansAll"], "all-day ends at midnight, not on the next day")
        XCTAssertEqual(byDay[date("20261029T000000")]?.map(\.uid), ["multi", "zeroMidnight", "spansAll"])
        XCTAssertEqual(byDay[date("20261031T000000")]?.map(\.uid), ["multi", "spansAll"])
        XCTAssertEqual(CalendarEvent.byDay(events, days: [], calendar: cal), [:])
    }
}
