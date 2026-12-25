import XCTest
@testable import SlyyMailKit

final class CalendarTests: XCTestCase {
    /// Invite as Outlook sends it: Windows TZID, folded lines, escaped text.
    let outlookInvite = """
    BEGIN:VCALENDAR\r
    METHOD:REQUEST\r
    VERSION:2.0\r
    BEGIN:VEVENT\r
    ORGANIZER;CN="Heiko M.":mailto:heiko@slyy.ai\r
    ATTENDEE;ROLE=REQ-PARTICIPANT;PARTSTAT=NEEDS-ACTION;RSVP=TRUE;CN=Alice:mailto:alice@example.com\r
    DESCRIPTION;LANGUAGE=de-DE:Agenda:\\n- Angebot\\, Termine\\n\r
     - Lager\r
    UID:040000008200E00074C5B7101A82E008000000001\r
    SUMMARY;LANGUAGE=de-DE:Wochenfazit\r
    DTSTART;TZID=W. Europe Standard Time:20261127T100000\r
    DTEND;TZID=W. Europe Standard Time:20261127T103000\r
    RRULE:FREQ=WEEKLY;BYDAY=FR\r
    EXDATE;TZID=W. Europe Standard Time:20261225T100000\r
    LOCATION;LANGUAGE=de-DE:https://vid.rocket.re-cloud.io/slyy-abcdefghijkmnpqrstu\r
    SEQUENCE:2\r
    BEGIN:VALARM\r
    TRIGGER:-PT15M\r
    ACTION:DISPLAY\r
    END:VALARM\r
    END:VEVENT\r
    END:VCALENDAR\r
    """

    func testParseOutlookInvite() throws {
        let r = ICalendarReader.read(outlookInvite)
        XCTAssertEqual(r.method, "REQUEST")
        let e = try XCTUnwrap(r.events.first)
        XCTAssertEqual(e.summary, "Wochenfazit")
        XCTAssertEqual(e.notes, "Agenda:\n- Angebot, Termine\n- Lager")
        XCTAssertEqual(e.timeZoneID, "Europe/Berlin")
        XCTAssertEqual(e.start, ISO8601DateFormatter().date(from: "2026-11-27T09:00:00Z"))
        XCTAssertEqual(e.duration, 1800)
        XCTAssertEqual(e.organizer?.name, "Heiko M.")
        XCTAssertEqual(e.attendees.first?.email, "alice@example.com")
        XCTAssertEqual(e.status(of: "ALICE@example.com"), .needsAction)
        XCTAssertEqual(e.recurrence?.frequency, .weekly)
        XCTAssertEqual(e.videoURL?.host, "vid.rocket.re-cloud.io")
        XCTAssertEqual(e.alarmMinutes, 15)
        XCTAssertEqual(e.sequence, 2)
    }

    func testWeeklyExpansionAcrossDSTAndExdate() {
        let e = ICalendarReader.read(outlookInvite).events[0]
        let from = date("20261201T000000")
        let to = date("20270501T000000")
        let occ = ICalendarReader.expand([e], from: from, to: to)
        let cal = Calendar.gregorian(berlin)
        // Every Friday 10:00 Berlin time, both in winter (CET) and after the March DST switch (CEST).
        XCTAssertTrue(occ.allSatisfy { cal.component(.hour, from: $0.start) == 10 && cal.component(.weekday, from: $0.start) == 6 })
        XCTAssertFalse(occ.contains { cal.dateComponents([.month, .day], from: $0.start) == DateComponents(month: 12, day: 25) })
        XCTAssertTrue(occ.contains { cal.dateComponents([.month, .day], from: $0.start) == DateComponents(month: 4, day: 2) })
        XCTAssertEqual(occ.count, 22 - 1) // 22 Fridays Dec 4 – Apr 30, minus Christmas
    }

    func testMonthlyAndYearlyRules() {
        let start = date("20260130T090000")
        let last = RecurrenceRule("FREQ=MONTHLY;BYDAY=-1FR;COUNT=3")!
        let occ = last.occurrences(start: start, zone: berlin, rangeEnd: date("20270101T000000"))
        XCTAssertEqual(occ.map { ICalTime.format($0, zone: berlin) }, ["20260130T090000", "20260227T090000", "20260327T090000"])

        let monthDay = RecurrenceRule("FREQ=MONTHLY;INTERVAL=2;BYMONTHDAY=31;UNTIL=20260930T000000Z")!
        let md = monthDay.occurrences(start: date("20260131T080000"), zone: berlin, rangeEnd: date("20270101T000000"))
        // Every 2nd month from January on the 31st: Jan, Mar, May, Jul (Sep has no 31st), until end of September.
        XCTAssertEqual(md.map { ICalTime.formatDate($0, zone: berlin) }, ["20260131", "20260331", "20260531", "20260731"])
        let yearly = RecurrenceRule("FREQ=YEARLY;COUNT=3")!.occurrences(start: date("20261127T120000"), zone: berlin, rangeEnd: date("20400101T000000"))
        XCTAssertEqual(yearly.map { ICalTime.formatDate($0, zone: berlin) }, ["20261127", "20271127", "20281127"])
        let weekdays = RecurrenceRule("FREQ=WEEKLY;INTERVAL=2;BYDAY=MO,WE;COUNT=4")!.occurrences(start: date("20261130T080000"), zone: berlin, rangeEnd: date("20280101T000000"))
        XCTAssertEqual(weekdays.map { ICalTime.formatDate($0, zone: berlin) }, ["20261130", "20261202", "20261214", "20261216"])
    }

    func testRoundTripWithVideoAndAttendees() throws {
        let url = JitsiRoom.newURL()
        var e = CalendarEvent(summary: "Planung, Q1; Budget", notes: "Line 1\nLine 2", start: date("20261202T140000"), end: date("20261202T150000"), timeZoneID: "Europe/Berlin")
        e.organizer = EmailAddress(name: "Alice", address: "alice@example.com")
        e.attendees = [Attendee(email: "alice@example.com", name: "Alice", status: .accepted), Attendee(email: "bob@example.com", name: "Bob, B.")]
        e.videoURL = url
        e.recurrence = RecurrenceRule(frequency: .weekly, count: 4)
        let ics = ICalendarWriter.request(e)
        for line in ["METHOD:REQUEST", "BEGIN:VTIMEZONE", "TZID:Europe/Berlin"] { XCTAssertTrue(ics.contains(line), line) }
        XCTAssertTrue(ics.split(separator: "\r\n").allSatisfy { $0.utf8.count <= 75 })
        let back = try XCTUnwrap(ICalendarReader.read(ics).events.first)
        XCTAssertEqual(back.summary, e.summary)
        XCTAssertEqual(back.notes, e.notes)
        XCTAssertEqual(back.start, e.start)
        XCTAssertEqual(back.end, e.end)
        XCTAssertEqual(back.videoURL, url)
        XCTAssertEqual(back.location, url.absoluteString)
        XCTAssertEqual(back.attendees.map(\.name), ["Alice", "Bob, B."])
        XCTAssertEqual(back.recurrence?.count, 4)
        XCTAssertEqual(back.alarmMinutes, 10)
    }

    func testReplyAndCancel() throws {
        let invite = ICalendarReader.read(outlookInvite).events[0]
        let reply = ICalendarWriter.reply(to: invite, attendee: EmailAddress(name: "Alice", address: "alice@example.com"), status: .accepted)
        let r = ICalendarReader.read(reply)
        XCTAssertEqual(r.method, "REPLY")
        XCTAssertEqual(r.events.first?.uid, invite.uid)
        XCTAssertEqual(r.events.first?.attendees.map(\.status), [.accepted])
        XCTAssertEqual(r.events.first?.sequence, 2)

        let cancel = ICalendarReader.read(ICalendarWriter.cancel(invite))
        XCTAssertEqual(cancel.method, "CANCEL")
        XCTAssertTrue(cancel.events.first?.isCancelled == true)
        XCTAssertEqual(cancel.events.first?.sequence, 3)
    }

    func testUpdateKeepsUnknownPropertiesAndExceptions() throws {
        let original = """
        BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:x\r\nBEGIN:VEVENT\r\nUID:u1\r\nDTSTART:20261201T090000Z\r\nDTEND:20261201T100000Z\r\nRRULE:FREQ=DAILY;COUNT=5\r\nX-CUSTOM:keep me\r\nSUMMARY:Old\r\nEND:VEVENT\r\nBEGIN:VEVENT\r\nUID:u1\r\nRECURRENCE-ID:20261203T090000Z\r\nDTSTART:20261203T110000Z\r\nDTEND:20261203T120000Z\r\nSUMMARY:Moved\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n
        """
        let root = ICalComponent.parse(original)!
        var e = ICalendarReader.read(original).events.first { $0.recurrenceID == nil }!
        e.summary = "New"
        let updated = ICalendarWriter.object(e, keeping: root)
        for line in ["X-CUSTOM:keep me", "SUMMARY:New", "SUMMARY:Moved"] { XCTAssertTrue(updated.contains(line), line) }
        let all = ICalendarReader.read(updated).events
        let occ = ICalendarReader.expand(all, from: ICalTime.parse("20261201", tzid: nil)!.date, to: ICalTime.parse("20261210", tzid: nil)!.date)
        XCTAssertEqual(occ.count, 5)
        XCTAssertEqual(occ.filter { $0.summary == "Moved" }.count, 1)
    }

    func testAllDayEvent() throws {
        let ics = "BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\nUID:h\r\nDTSTART;VALUE=DATE:20261224\r\nDTEND;VALUE=DATE:20261227\r\nSUMMARY:Feiertage\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n"
        let e = try XCTUnwrap(ICalendarReader.read(ics, defaultZone: berlin).events.first)
        XCTAssertTrue(e.isAllDay)
        XCTAssertEqual(e.duration, 3 * 86400)
        XCTAssertTrue(ICalendarWriter.object(e).contains("DTSTART;VALUE=DATE:2026122"))
    }

    func testGeneratedVTimezone() {
        let s = ICalTime.vtimezone(for: berlin, referenceYear: 2026).serialize()
        for x in ["BYMONTH=3;BYDAY=-1SU", "BYMONTH=10;BYDAY=-1SU", "TZOFFSETTO:+0200"] { XCTAssertTrue(s.contains(x), x) }
        XCTAssertTrue(s.contains("DTSTART:19700329T020000"), s) // last Sunday of March 1970
        XCTAssertTrue(s.contains("DTSTART:19701025T030000"), s)
        XCTAssertTrue(ICalTime.vtimezone(for: TimeZone(identifier: "Asia/Tokyo")!).serialize().contains("TZOFFSETTO:+0900"))
    }

    func testDurations() {
        XCTAssertEqual(ICalendarReader.parseDuration("-PT15M"), -900)
        XCTAssertEqual(ICalendarReader.parseDuration("P1DT2H"), 93600)
        XCTAssertEqual(ICalendarReader.parseDuration("P1W"), 604800)
    }

    /// A sideways swipe pages the calendar only over it, not over a mail or the writer in another window.
    func testSwipePagesOnlyOverTheCalendar() {
        XCTAssertEqual(Calendar.swipePage(dx: -80, dy: 5, over: true, inverted: true), 1, "natural scrolling: fingers left, the next page")
        XCTAssertEqual(Calendar.swipePage(dx: 80, dy: 5, over: true, inverted: true), -1)
        XCTAssertEqual(Calendar.swipePage(dx: -80, dy: 5, over: true, inverted: false), -1)
        XCTAssertNil(Calendar.swipePage(dx: -40, dy: 0, over: true, inverted: true), "too short")
        XCTAssertNil(Calendar.swipePage(dx: -80, dy: 50, over: true, inverted: true), "mostly up or down")
        XCTAssertNil(Calendar.swipePage(dx: -80, dy: 5, over: false, inverted: true), "over another window or the sidebar")
    }
}

final class MeetingLinkTests: XCTestCase {
    func testPersonalRoomIsUsedAsIs() {
        let url = JitsiRoom.meetingURL(setting: "https://vid.rocket.re-cloud.io/MeetAshant")
        XCTAssertEqual(url.absoluteString, "https://vid.rocket.re-cloud.io/MeetAshant")
        XCTAssertEqual(JitsiRoom.meetingURL(setting: " vid.rocket.re-cloud.io/MeetAshant/ ").host, "vid.rocket.re-cloud.io")
        XCTAssertEqual(JitsiRoom.personalRoom("vid.rocket.re-cloud.io/MeetAshant")?.lastPathComponent, "MeetAshant")
    }

    func testServerOnlyGetsAPrivateRoomEachTime() {
        let a = JitsiRoom.meetingURL(setting: "https://vid.rocket.re-cloud.io")
        XCTAssertNotEqual(a, JitsiRoom.meetingURL(setting: "https://vid.rocket.re-cloud.io/"))
        XCTAssertTrue(a.lastPathComponent.hasPrefix("slyy-"))
        XCTAssertNil(JitsiRoom.personalRoom("https://vid.rocket.re-cloud.io/"))
        XCTAssertTrue(JitsiRoom.meetingURL(setting: "").absoluteString.hasPrefix(JitsiRoom.defaultServer + "/slyy-"))
    }
}
