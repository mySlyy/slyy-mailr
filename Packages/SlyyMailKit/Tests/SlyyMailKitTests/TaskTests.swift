import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import SlyyMailKit

/// Follow-up tasks (VTODO): reading, writing, placing them on calendar days.
final class TaskTests: XCTestCase {
    let berlin = TimeZone(identifier: "Europe/Berlin")!

    var gregorian: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = berlin
        return c
    }

    func day(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0) -> Date {
        gregorian.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    func roundTrip(_ t: CalendarTask, keeping original: String? = nil) throws -> (CalendarTask, String) {
        let ics = ICalendarWriter.object(t, keeping: original.flatMap(ICalComponent.parse))
        let back = try XCTUnwrap(ICalendarReader.tasks(ics).first, ics)
        return (back, ics)
    }

    func testAllDayTaskRoundTrip() throws {
        // All-day dates are days in the local zone.
        let due = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 7))!
        let t = CalendarTask(summary: "Chase the offer", due: due, isAllDay: true)
        let (back, ics) = try roundTrip(t)
        XCTAssertTrue(ics.contains("DUE;VALUE=DATE:\(ICalTime.formatDate(due))\r\n"), ics)
        XCTAssertTrue(ics.contains("BEGIN:VTODO\r\n"), ics)
        XCTAssertTrue(ics.contains("STATUS:NEEDS-ACTION\r\n"), ics)
        XCTAssertFalse(ics.contains("COMPLETED:"), ics)
        XCTAssertTrue(back.isAllDay)
        XCTAssertNil(back.timeZoneID)
        XCTAssertEqual(back.due, due)
        XCTAssertTrue(ics.contains("DUE;VALUE=DATE:20261207\r\n"), ics)
        XCTAssertFalse(back.isDone)
        XCTAssertEqual(back.uid, t.uid)
        XCTAssertEqual(back.summary, "Chase the offer")
        XCTAssertNil(back.messageID)
        XCTAssertEqual(back.notes, "")
        XCTAssertFalse(ics.contains("DESCRIPTION"), ics)
    }

    func testTimedTaskKeepsItsZone() throws {
        let due = day(2026, 12, 7, 9, 30)
        let t = CalendarTask(summary: "Call back", due: due, timeZoneID: "Europe/Berlin")
        let (back, ics) = try roundTrip(t)
        XCTAssertTrue(ics.contains("DUE;TZID=Europe/Berlin:20261207T093000\r\n"), ics)
        XCTAssertTrue(ics.contains("BEGIN:VTIMEZONE\r\nTZID:Europe/Berlin"), ics)
        XCTAssertEqual(back.due, due)
        XCTAssertFalse(back.isAllDay)
        XCTAssertEqual(back.timeZoneID, "Europe/Berlin")
    }

    func testDoneAndUndoneKeepOtherProperties() throws {
        let t = CalendarTask(summary: "x", due: day(2026, 12, 7, 9), timeZoneID: "Europe/Berlin")
        let original = ICalendarWriter.object(t).replacingOccurrences(of: "END:VTODO", with: "PRIORITY:1\r\nCATEGORIES:Work\r\nEND:VTODO")
        var done = t
        done.isDone = true
        done.completedAt = ISO8601DateFormatter().date(from: "2026-12-08T10:00:00Z")
        let (back, ics) = try roundTrip(done, keeping: original)
        XCTAssertTrue(ics.contains("STATUS:COMPLETED\r\n"), ics)
        XCTAssertTrue(ics.contains("PERCENT-COMPLETE:100\r\n"), ics)
        XCTAssertTrue(ics.contains("COMPLETED:20261208T100000Z\r\n"), ics)
        XCTAssertTrue(ics.contains("PRIORITY:1\r\n") && ics.contains("CATEGORIES:Work\r\n"), ics)
        XCTAssertEqual(ics.components(separatedBy: "BEGIN:VTODO").count, 2, "updated in place, not added")
        XCTAssertTrue(back.isDone)
        XCTAssertEqual(back.completedAt, done.completedAt)

        var undone = back
        undone.isDone = false
        undone.completedAt = nil
        let (again, ics2) = try roundTrip(undone, keeping: ics)
        XCTAssertTrue(ics2.contains("STATUS:NEEDS-ACTION\r\n"), ics2)
        XCTAssertFalse(ics2.contains("COMPLETED:"), ics2)
        XCTAssertFalse(ics2.contains("PERCENT-COMPLETE"), ics2)
        XCTAssertTrue(ics2.contains("PRIORITY:1\r\n"), ics2)
        XCTAssertFalse(again.isDone)
        XCTAssertNil(again.completedAt)
    }

    func testMailLinkAndEscaping() throws {
        let mail = MessageSummary(uid: 7, folder: "INBOX", flags: [], date: Date(), size: 1,
                                  from: [EmailAddress(name: "Jürgen, M.", address: "heiko@example.com")], to: [], cc: [],
                                  subject: "Angebot; Termine, \\Lager", messageID: " <abc.123@example.com> ", hasAttachments: false, isInvite: false)
        let t = CalendarTask.followUp(on: mail, title: "Follow up: Angebot; Termine", due: day(2026, 12, 7), allDay: true,
                                      note: "Ask about\nthe price, again")
        XCTAssertEqual(t.messageID, "<abc.123@example.com>")
        let (back, ics) = try roundTrip(t)
        XCTAssertTrue(ics.contains("X-SLYY-MESSAGE-ID:<abc.123@example.com>\r\n"), ics)
        XCTAssertTrue(ics.contains(#"SUMMARY:Follow up: Angebot\; Termine"#), ics)
        let unfolded = ContentLine.unfold(ics)
        let description = try XCTUnwrap(unfolded.first { $0.hasPrefix("DESCRIPTION:") })
        XCTAssertEqual(description, #"DESCRIPTION:Ask about\nthe price\, again\n\nFrom Jürgen\, M. <heiko@example.com>: Angebot\; Termine\, \\Lager"#)
        XCTAssertEqual(back.summary, "Follow up: Angebot; Termine")
        XCTAssertEqual(back.notes, "Ask about\nthe price, again", "the mail line is not part of the note")
        XCTAssertEqual(back.messageID, "<abc.123@example.com>")
        XCTAssertEqual(back.mailSender, "Jürgen, M. <heiko@example.com>", "readable, not a MIME header")
        XCTAssertEqual(back.mailSubject, #"Angebot; Termine, \Lager"#)
        XCTAssertEqual(back, { var x = t; x.due = back.due; return x }())
    }

    /// A task made in SOGo (or another client): no X- properties, the whole description is the note.
    func testForeignTask() throws {
        let ics = """
        BEGIN:VCALENDAR\r
        VERSION:2.0\r
        BEGIN:VTODO\r
        UID:sogo-1\r
        SUMMARY:Steuer\r
        DESCRIPTION:From me: a line\\nsecond\r
        DUE;VALUE=DATE:20261210\r
        COMPLETED:20261209T080000Z\r
        END:VTODO\r
        BEGIN:VTODO\r
        UID:no-date\r
        SUMMARY:Someday\r
        END:VTODO\r
        BEGIN:VTODO\r
        UID:start-only\r
        DTSTART:20261211T080000Z\r
        STATUS:IN-PROCESS\r
        END:VTODO\r
        END:VCALENDAR\r
        """
        let tasks = ICalendarReader.tasks(ics, defaultZone: berlin)
        XCTAssertEqual(tasks.map(\.uid), ["sogo-1", "start-only"], "a task without a date can't be placed")
        XCTAssertEqual(tasks[0].notes, "From me: a line\nsecond")
        XCTAssertTrue(tasks[0].isDone, "COMPLETED without STATUS means done")
        XCTAssertTrue(tasks[0].isAllDay)
        XCTAssertEqual(tasks[0].due, day(2026, 12, 10))
        XCTAssertFalse(tasks[1].isDone)
        XCTAssertEqual(tasks[1].due, ISO8601DateFormatter().date(from: "2026-12-11T08:00:00Z"))
    }

    func testWhichTasksShowOnWhichDay() {
        let cal = gregorian
        let today = day(2026, 12, 9, 11)
        let days = (7...13).map { day(2026, 12, $0) }
        let overdueAllDay = CalendarTask(uid: "a", summary: "a", due: day(2026, 12, 2), isAllDay: true)
        let overdueTimed = CalendarTask(uid: "b", summary: "b", due: day(2026, 12, 8, 15))
        let doneLate = CalendarTask(uid: "c", summary: "c", due: day(2026, 12, 8, 9), isDone: true)
        let earlierToday = CalendarTask(uid: "d", summary: "d", due: day(2026, 12, 9, 8))
        let todayAllDay = CalendarTask(uid: "e", summary: "e", due: day(2026, 12, 9), isAllDay: true)
        let later = CalendarTask(uid: "f", summary: "f", due: day(2026, 12, 12, 10))
        let outside = CalendarTask(uid: "g", summary: "g", due: day(2026, 12, 20), isAllDay: true)
        let all = [later, earlierToday, doneLate, overdueTimed, todayAllDay, overdueAllDay, outside]

        XCTAssertTrue(overdueAllDay.isOverdue(today: today, calendar: cal))
        XCTAssertTrue(overdueTimed.isOverdue(today: today, calendar: cal))
        XCTAssertFalse(doneLate.isOverdue(today: today, calendar: cal), "done is never overdue")
        XCTAssertFalse(earlierToday.isOverdue(today: today, calendar: cal), "due today, still shown at its time")
        XCTAssertFalse(later.isOverdue(today: today, calendar: cal))

        let byDay = CalendarTask.byDay(all, days: days, today: today, calendar: cal)
        XCTAssertEqual(byDay[day(2026, 12, 9)]?.map(\.uid), ["a", "b", "e", "d"], "overdue first, then all-day, then by time")
        XCTAssertEqual(byDay[day(2026, 12, 8)]?.map(\.uid), ["c"], "an overdue task moves to today; a done one stays on its day")
        XCTAssertEqual(byDay[day(2026, 12, 12)]?.map(\.uid), ["f"])
        XCTAssertEqual(byDay[day(2026, 12, 2)], nil)
        XCTAssertEqual(byDay.values.reduce(0) { $0 + $1.count }, 6, "g is outside the days")

        XCTAssertTrue(overdueTimed.showsAllDay(on: day(2026, 12, 9), calendar: cal), "overdue goes into today's all-day strip")
        XCTAssertFalse(earlierToday.showsAllDay(on: day(2026, 12, 9), calendar: cal))
        XCTAssertTrue(todayAllDay.showsAllDay(on: day(2026, 12, 9), calendar: cal))

        // A week without today: overdue tasks don't show at all.
        let lastWeek = (0..<7).map { cal.date(byAdding: .day, value: $0, to: day(2026, 11, 30))! }
        XCTAssertEqual(CalendarTask.byDay([overdueAllDay], days: lastWeek, today: today, calendar: cal).values.flatMap { $0 }.count, 0)
    }

    /// The task query asks for VTODOs (due in range, or not completed); done ones outside the range are dropped.
    func testTaskQueryAndCalendarComponents() async throws {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [CalDAVRecorder.self]
        let client = CalDAVClient(baseURL: URL(string: "https://dav.example.org/")!, username: "u", password: "p", configuration: cfg)
        let open = ICalendarWriter.object(CalendarTask(uid: "open", summary: "o", due: day(2026, 1, 1), isAllDay: true))
        let doneOld = ICalendarWriter.object(CalendarTask(uid: "old", summary: "d", due: day(2026, 1, 1), isAllDay: true, isDone: true))
        let doneNow = ICalendarWriter.object(CalendarTask(uid: "now", summary: "n", due: day(2026, 12, 8, 9), isDone: true))
        func ok(_ href: String, _ ics: String) -> String {
            "<D:response><D:href>\(href)</D:href><D:propstat><D:prop><D:getetag>\"e\"</D:getetag><C:calendar-data>\(HTMLText.escape(ics))</C:calendar-data></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>"
        }
        CalDAVRecorder.answer = (207, #"<D:multistatus xmlns:D="DAV:" xmlns:C="urn:ietf:params:xml:ns:caldav">"#
                                 + ok("/cal/open.ics", open) + ok("/cal/old.ics", doneOld) + ok("/cal/now.ics", doneNow) + "</D:multistatus>")
        CalDAVRecorder.bodies = []
        let cal = CalDAVCalendar(url: "https://dav.example.org/cal/", name: "c", color: nil, ctag: nil, isReadOnly: false)
        let tasks = try await client.tasks(in: cal, from: day(2026, 12, 1), to: day(2026, 12, 31))
        XCTAssertEqual(tasks.map(\.uid), ["open", "now"], "done tasks only when due in the range")
        XCTAssertEqual(tasks.first?.objectURL, "https://dav.example.org/cal/open.ics")
        XCTAssertEqual(tasks.first?.calendarURL, cal.url)
        XCTAssertEqual(tasks.first?.etag, "\"e\"")
        XCTAssertEqual(CalDAVRecorder.bodies.count, 2)
        XCTAssertTrue(CalDAVRecorder.bodies.allSatisfy { $0.contains(#"<c:comp-filter name="VTODO">"#) })
        XCTAssertTrue(CalDAVRecorder.bodies[0].contains(#"<c:time-range start="#), CalDAVRecorder.bodies[0])
        XCTAssertTrue(CalDAVRecorder.bodies[1].contains(#"<c:prop-filter name="COMPLETED"><c:is-not-defined/></c:prop-filter>"#), CalDAVRecorder.bodies[1])

    }

    func testCalendarListReadsTaskSupport() async throws {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [CalDAVRecorder.self]
        let client = CalDAVClient(baseURL: URL(string: "https://dav.example.org/home/")!, username: "u", password: "p", configuration: cfg)
        func cal(_ href: String, _ comps: [String]?) -> String {
            let set = comps.map { "<C:supported-calendar-component-set>" + $0.map { #"<C:comp name="\#($0)"/>"# }.joined() + "</C:supported-calendar-component-set>" } ?? ""
            return "<D:response><D:href>\(href)</D:href><D:propstat><D:prop><D:resourcetype><D:collection/><C:calendar/></D:resourcetype><D:displayname>\(href)</D:displayname>\(set)<D:current-user-privilege-set><D:privilege><D:all/></D:privilege></D:current-user-privilege-set></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>"
        }
        CalDAVRecorder.answer = (207, #"<D:multistatus xmlns:D="DAV:" xmlns:C="urn:ietf:params:xml:ns:caldav">"#
                                 + #"<D:response><D:href>/home/</D:href><D:propstat><D:prop><C:calendar-home-set><D:href>/home/</D:href></C:calendar-home-set></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>"#
                                 + cal("/home/both/", ["VEVENT", "VTODO"]) + cal("/home/events/", ["VEVENT"]) + cal("/home/any/", nil) + cal("/home/todo/", ["VTODO"])
                                 + "</D:multistatus>")
        let list = try await client.calendars()
        XCTAssertEqual(list.map(\.name), ["/home/both/", "/home/events/", "/home/any/"], "a tasks-only list is not an event calendar")
        XCTAssertEqual(list.map(\.supportsTasks), [true, false, true])
    }
}

/// Follow-up tasks live on Radicale as r5 (SLYY_IT=1): add, read back in range, mark done, delete; find the mail.
final class TaskIntegrationTests: XCTestCase {
    func testTaskLifecycleLive() async throws {
        let me = try TestAccount.local("r5@example.com")
        let mail = me.mail()
        let service = me.calendar(mail)
        try await me.withTestCalendar { client, cal in
            XCTAssertTrue(cal.supportsTasks)
            let listed = try await service.calendars().first { $0.url == cal.url }
            XCTAssertEqual(listed?.supportsTasks, true, "Radicale reports VTODO in the new calendar's component set")

            let due = Calendar.current.startOfDay(for: Date().addingTimeInterval(3 * 86400))
            var t = CalendarTask(summary: me.tagged("Follow up: offer; v2"), due: due, isAllDay: true, notes: "Ask, again",
                                 messageID: "<\(me.token)@example.com>", mailSender: "Bob <bob@example.com>", mailSubject: "Offer")
            t.calendarURL = cal.url
            let added = try await service.addTask(t)
            XCTAssertNotNil(added.objectURL)

            let from = Date().addingTimeInterval(-86400), to = Date().addingTimeInterval(14 * 86400)
            let read = try await service.tasks(from: from, to: to)
            let back = try XCTUnwrap(read.first { $0.uid == t.uid })
            XCTAssertEqual(back.summary, t.summary)
            XCTAssertEqual(back.notes, "Ask, again")
            XCTAssertEqual(back.messageID, t.messageID)
            XCTAssertEqual(back.mailSubject, "Offer")
            XCTAssertTrue(back.isAllDay)
            XCTAssertEqual(back.due, due)
            XCTAssertFalse(back.isDone)
            // Undone: listed even when its due date is outside the range.
            let far = try await service.tasks(from: to, to: to.addingTimeInterval(86400))
            XCTAssertTrue(far.contains { $0.uid == t.uid }, "an open task is always listed")

            let done = try await service.setDone(back)
            XCTAssertTrue(done.isDone)
            let reread = try await client.object(at: try XCTUnwrap(back.objectURL))
            XCTAssertTrue(reread.ics.contains("STATUS:COMPLETED"), reread.ics)
            let inRange = try await service.tasks(from: from, to: to)
            XCTAssertEqual(inRange.first { $0.uid == t.uid }?.isDone, true)
            let outOfRange = try await service.tasks(from: to, to: to.addingTimeInterval(86400))
            XCTAssertFalse(outOfRange.contains { $0.uid == t.uid }, "a done task only shows around its due date")

            let reopened = try await service.setDone(done, false)
            XCTAssertFalse(reopened.isDone)
            try await service.deleteTask(reopened)
            let after = try await service.tasks(from: from, to: to)
            XCTAssertFalse(after.contains { $0.uid == t.uid })
        }
    }

    /// The mail a task links to is found by its Message-ID, also outside the Inbox.
    func testFindsTheTaskMailByMessageID() async throws {
        let me = try TestAccount.local("r5@example.com")
        let mail = me.mail()
        let sent = try await mail.folderPath(.sent)
        let id = "<\(UUID().uuidString)@example.com>"
        let raw = "From: Bob <bob@example.com>\r\nTo: r5@example.com\r\nSubject: \(me.tagged("chase me"))\r\nMessage-ID: \(id)\r\nDate: Tue, 1 Dec 2026 10:00:00 +0000\r\n\r\nHello\r\n"
        _ = try await mail.withIMAP { try await $0.append(folder: sent, message: Data(raw.utf8)) }
        let found = try await mail.message(withID: id)
        XCTAssertEqual(found?.folder, sent)
        XCTAssertEqual(found?.subject, me.tagged("chase me"))
        let none = try await mail.message(withID: "<nope-\(UUID().uuidString)@example.com>")
        XCTAssertNil(none)
        await me.cleanUp(mail)
    }
}
