import XCTest
@testable import SlyyMailKit

/// The Agenda's fixed rules (#195): grouping, highlights, wording parts, dedupe, limits.
final class AgendaTests: XCTestCase {
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return c
    }()
    let me = "anna@slyy.ai"

    /// Tuesday 1 December 2026, `h`:`m` in Berlin (plus `days`).
    func at(_ h: Int, _ m: Int = 0, days: Int = 0) -> Date {
        let d = cal.date(from: DateComponents(year: 2026, month: 12, day: 1 + days, hour: h, minute: m))!
        return d
    }
    var now: Date { at(9, 50) }

    var uid: UInt32 = 0
    func mail(_ subject: String, from: EmailAddress, to: [EmailAddress]? = nil, date: Date, flags: Set<String> = [], folder: String = "INBOX",
              id: String? = nil, inReplyTo: String? = nil, invite: Bool = false) -> MessageSummary {
        uid += 1
        return MessageSummary(uid: uid, folder: folder, flags: flags, date: date, size: 1, from: [from],
                              to: to ?? [EmailAddress(name: "Anna", address: me)], cc: [], subject: subject,
                              messageID: id ?? "<m\(uid)@x>", hasAttachments: false, isInvite: invite,
                              inReplyTo: inReplyTo, references: inReplyTo.map { [$0] })
    }

    func build(_ input: AgendaInput, now: Date? = nil) -> [AgendaItem] {
        var i = input
        i.myAddresses = [me]
        return AgendaBuilder.items(now: now ?? self.now, input: i, calendar: cal)
    }

    let juergen = EmailAddress(name: "Jürgen Schott", address: "j.schott@schott-haustechnik.de")
    let bob = EmailAddress(name: "Bob Krause", address: "bob@krause.de")
    let heiko = EmailAddress(name: "Heiko Meier", address: "heiko@meier.de")
    let andy = EmailAddress(name: "Andy Berg", address: "andy@berg.de")

    // MARK: The wireframe's busy day

    func testBusyDayAsInTheWireframe() {
        var input = AgendaInput()
        // Overdue task (due Monday), with a person: "Finish Montage-Angebot for Jürgen".
        input.tasks = [CalendarTask(summary: "Montage-Angebot", due: cal.startOfDay(for: at(0, days: -1)), isAllDay: true,
                                    mailSender: "Jürgen Schott <j.schott@schott-haustechnik.de>"),
                       // Follow-up on Thursday: next 7 days.
                       CalendarTask(summary: "Follow up: Rechnung 2026-114", due: cal.startOfDay(for: at(0, days: 2)), isAllDay: true,
                                    messageID: "<r114@meier.de>", mailSender: "Heiko Meier <heiko@meier.de>", mailSubject: "AW: Rechnung 2026-114")]
        input.events = [
            // In 10 minutes, with a video link.
            CalendarEvent(summary: "Planung Q1", start: at(10), end: at(10, 30), organizer: EmailAddress(name: "Anna", address: me),
                          attendees: [Attendee(email: me, status: .accepted), Attendee(email: bob.address, name: bob.name)],
                          videoURL: URL(string: "https://vid.example/slyy-abc")),
            // Later today.
            CalendarEvent(summary: "Website-Relaunch", start: at(15, 30), end: at(16, 30), organizer: EmailAddress(name: "Trisha Lang", address: "trisha@lang.de"),
                          attendees: [Attendee(email: me, status: .accepted)]),
            // Friday, not answered: today's work.
            CalendarEvent(summary: "ERP Wochenfazit", start: at(10, days: 3), end: at(10, 20, days: 3), organizer: heiko,
                          attendees: [Attendee(email: me, status: .needsAction)]),
        ]
        input.inbox = [mail("AW: Angebot Wärmepumpe", from: juergen, date: at(9, 12)),
                       mail("Re: Lagerbestand", from: andy, date: at(8, days: -20), flags: ["\\Seen"])]
        input.snoozes = [AgendaInput.Snooze(key: "mid:<l49@brandt.de>", until: at(14), subject: "Lieferavis KW 49", sender: "Brandt Logistik",
                                            address: EmailAddress(name: "Brandt Logistik GmbH", address: "dispo@brandt-logistik.de"), folder: "INBOX", uid: 77)]
        input.sent = [mail("Lagerbestand Dezember", from: EmailAddress(name: "Anna", address: me), to: [andy], date: at(11, days: -8), folder: "Sent")]
        let send = UUID()
        input.pending = [AgendaInput.PendingSend(id: send, due: at(9, days: 6), to: [EmailAddress(address: "team@slyy.ai")], subject: "Wochenbericht KW 49")]

        let items = build(input)
        let lines = items.map { "\($0.group) \($0.action) \($0.person) | \($0.subject)" }
        XCTAssertEqual(lines, [
            "now finish Jürgen | Montage-Angebot",
            "now meet Bob | Planung Q1",
            "today reply Jürgen | Angebot Wärmepumpe",
            "today getBack Brandt Logistik | Lieferavis KW 49",
            "today meet Trisha | Website-Relaunch",
            "today answerInvitation Heiko | ERP Wochenfazit",
            "today call Andy | Lagerbestand Dezember",
            "week followUp Heiko | Rechnung 2026-114",
            "week checkSend Team | Wochenbericht KW 49",
        ])
        XCTAssertEqual(items[0].highlight, .overdue)
        XCTAssertEqual(items[1].highlight, .soon(minutes: 10))
        XCTAssertEqual(items[1].videoURL?.absoluteString, "https://vid.example/slyy-abc")
        XCTAssertEqual(items[3].shortPerson, "Brandt", "the button names the company by its first word")
        XCTAssertEqual(items[3].time, .back(at(14)))
        XCTAssertEqual(items[6].time, .open(days: 8))
        XCTAssertEqual(items[6].source, .contact)
        XCTAssertEqual(items[2].time, .since(at(9, 12)))
        XCTAssertEqual(items[8].time, .sends(at(9, days: 6)))
        XCTAssertNil(items[4].highlight)
    }

    // MARK: Now

    func testNowIsOverdueOrWithinTheHour() {
        var input = AgendaInput()
        input.tasks = [CalendarTask(summary: "Timed, 20 min ago", due: at(9, 30)),
                       CalendarTask(summary: "Timed, in 30 min", due: at(10, 20)),
                       CalendarTask(summary: "Timed, in 2 h", due: at(11, 50)),
                       CalendarTask(summary: "All day today", due: cal.startOfDay(for: now), isAllDay: true),
                       CalendarTask(summary: "Done long ago", due: at(9, days: -3), isDone: true),
                       CalendarTask(summary: "In 9 days", due: at(9, days: 9))]
        input.events = [CalendarEvent(summary: "Running", start: at(9, 30), end: at(10, 30)),
                        CalendarEvent(summary: "Over", start: at(8), end: at(9)),
                        CalendarEvent(summary: "In 61 min", start: at(10, 51), end: at(11, 30)),
                        CalendarEvent(summary: "All day", start: cal.startOfDay(for: now), end: cal.startOfDay(for: at(0, days: 1)), isAllDay: true),
                        CalendarEvent(summary: "Cancelled", start: at(10), end: at(11), status: "CANCELLED")]
        let items = build(input)
        XCTAssertEqual(items.map(\.subject), ["Timed, 20 min ago", "Running", "Timed, in 30 min", "All day today", "Timed, in 2 h", "In 61 min"])
        XCTAssertEqual(items.map(\.group), [.now, .now, .now, .today, .today, .today])
        XCTAssertEqual(items.map(\.highlight), [.overdue, .running, .soon(minutes: 30), nil, nil, nil])
    }

    func testDeclinedEventsAndTasksBeyondTheWeekAreLeftOut() {
        var input = AgendaInput()
        input.events = [CalendarEvent(summary: "Declined", start: at(11), end: at(12), organizer: heiko, attendees: [Attendee(email: me, status: .declined)]),
                        CalendarEvent(summary: "Day 8", start: at(9, days: 8), end: at(10, days: 8)),
                        CalendarEvent(summary: "Day 7", start: at(9, days: 7), end: at(10, days: 7))]
        XCTAssertEqual(build(input).map(\.subject), ["Day 7"])
    }

    func testRepeatingEventOnceAtItsNextOccurrence() {
        var input = AgendaInput()
        let first = CalendarEvent(uid: "standup", summary: "Standup", start: at(11), end: at(11, 15), recurrenceID: at(11))
        var second = first
        second.start = at(11, days: 1); second.end = at(11, 15, days: 1); second.recurrenceID = at(11, days: 1)
        input.events = [second, first]
        let items = build(input)
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items.first?.date, at(11))
    }

    // MARK: Mail

    func testMailWaitingForMyReply() {
        var input = AgendaInput()
        let mine = EmailAddress(name: "Anna", address: me)
        let answeredByMe = mail("Termin", from: bob, date: at(8))
        input.inbox = [
            mail("Unread to me", from: juergen, date: at(9)),
            mail("Read", from: juergen, date: at(9), flags: ["\\Seen"]),
            mail("Answered", from: juergen, date: at(9), flags: ["\\Answered"]),
            mail("Too old", from: juergen, date: at(9, days: -4)),
            mail("Robot", from: EmailAddress(address: "noreply@shop.de"), date: at(9)),
            mail("Only cc", from: juergen, to: [EmailAddress(address: "team@slyy.ai")], date: at(9)),
            mail("Invitation: Meeting", from: heiko, date: at(9), invite: true),
            answeredByMe,
        ]
        // My reply in Sent is newer: that conversation waits for no one.
        input.sent = [mail("Re: Termin", from: mine, to: [bob], date: at(8, 30), folder: "Sent", inReplyTo: answeredByMe.messageID)]
        XCTAssertEqual(build(input).map(\.subject), ["Unread to me"])
    }

    func testOneLinePerConversationAndMail() {
        var input = AgendaInput()
        let first = mail("Angebot", from: juergen, date: at(8), id: "<a1@x>")
        let second = mail("AW: Angebot", from: juergen, date: at(9), id: "<a2@x>", inReplyTo: "<a1@x>")
        var flagged = first
        flagged.flags = ["\\Flagged", "\\Seen"]
        input.inbox = [flagged, second]
        // A follow-up task on the first mail of the same conversation.
        input.tasks = [CalendarTask(summary: "Follow up: Angebot", due: at(12), messageID: "<a1@x>", mailSender: "Jürgen <j.schott@schott-haustechnik.de>", mailSubject: "Angebot")]
        // A snooze of the same mail.
        input.snoozes = [AgendaInput.Snooze(key: "mid:<a2@x>", until: at(15), subject: "AW: Angebot", sender: "Jürgen Schott", folder: "INBOX", uid: 9)]
        let items = build(input)
        XCTAssertEqual(items.count, 1, "\(items.map(\.id))")
    }

    func testFlaggedMailIsGetBackTo() {
        var input = AgendaInput()
        input.inbox = [mail("Lieferavis", from: EmailAddress(address: "info@brandt-logistik.de"), date: at(9, days: -10), flags: ["\\Flagged", "\\Seen"])]
        let items = build(input)
        XCTAssertEqual(items.map(\.action), [.getBack])
        XCTAssertEqual(items.first?.person, "Brandt Logistik")
        XCTAssertEqual(items.first?.shortPerson, "Brandt")
    }

    func testOpenConversationNeedsTheInboxToCoverItAndAContact() {
        var input = AgendaInput()
        let mine = EmailAddress(name: "Anna", address: me)
        input.inbox = [mail("Other", from: bob, date: at(9, days: -10), flags: ["\\Seen"])]
        input.sent = [mail("Lagerbestand", from: mine, to: [andy], date: at(9, days: -8), folder: "Sent"),
                      mail("Too fresh", from: mine, to: [heiko], date: at(9, days: -1), folder: "Sent"),
                      mail("Older than the Inbox", from: mine, to: [juergen], date: at(9, days: -12), folder: "Sent")]
        XCTAssertEqual(build(input).map(\.subject), ["Lagerbestand"])
        input.contactEmails = ["someone@else.de"]
        XCTAssertEqual(build(input).map(\.subject), [], "with an address book, only its contacts")
        input.contactEmails = ["andy@berg.de"]
        XCTAssertEqual(build(input).map(\.subject), ["Lagerbestand"])
    }

    func testLimitsPerGroup() {
        var input = AgendaInput()
        input.tasks = (0..<10).map { CalendarTask(summary: "Overdue \($0)", due: at(9, days: -1 - $0)) }
            + (0..<12).map { CalendarTask(summary: "Today \($0)", due: at(12 + $0 / 2, ($0 % 2) * 30)) }
            + (0..<10).map { CalendarTask(summary: "Week \($0)", due: at(9, days: 1 + $0 % 6)) }
        let items = build(input)
        XCTAssertEqual(items.filter { $0.group == .now }.count, AgendaBuilder.limit(.now))
        XCTAssertEqual(items.filter { $0.group == .today }.count, AgendaBuilder.limit(.today))
        XCTAssertEqual(items.filter { $0.group == .week }.count, AgendaBuilder.limit(.week))
        XCTAssertEqual(items.first?.subject, "Overdue 9", "the oldest overdue first")
    }

    // MARK: Wording parts

    func testShortSubject() {
        XCTAssertEqual(AgendaBuilder.shortSubject("Re: AW: Fwd: Angebot Wärmepumpe"), "Angebot Wärmepumpe")
        XCTAssertEqual(AgendaBuilder.shortSubject("Invitation: ERP Wochenfazit"), "ERP Wochenfazit")
        XCTAssertEqual(AgendaBuilder.shortSubject("Fwd: Einladung: Planung"), "Planung")
        XCTAssertEqual(AgendaBuilder.shortSubject("Updated invitation: Re: Planung Q1"), "Planung Q1")
        let long = AgendaBuilder.shortSubject("Angebot für die Wärmepumpe im Haus Schott, mit Montage und Inbetriebnahme")
        XCTAssertTrue(long.hasSuffix("…"))
        XCTAssertLessThanOrEqual(long.count, AgendaBuilder.subjectLength + 1)
        XCTAssertFalse(long.contains("Inbetriebnahme"))
    }

    func testNames() {
        XCTAssertEqual(AgendaBuilder.names(juergen).sentence, "Jürgen")
        XCTAssertEqual(AgendaBuilder.names(EmailAddress(name: "Schott, Jürgen", address: "j@x.de")).sentence, "Jürgen")
        let company = AgendaBuilder.names(EmailAddress(name: "Brandt Logistik GmbH", address: "kontakt@brandt.de"))
        XCTAssertEqual(company.sentence, "Brandt Logistik")
        XCTAssertEqual(company.button, "Brandt")
        XCTAssertEqual(AgendaBuilder.names(EmailAddress(address: "andy.miller@berg.de")).sentence, "Andy")
        XCTAssertEqual(AgendaBuilder.names(EmailAddress(address: "team@slyy.ai"), ownDomains: ["slyy.ai"]).sentence, "Team")
        XCTAssertEqual(AgendaBuilder.names(display: "Bob Krause").sentence, "Bob")
        XCTAssertEqual(AgendaBuilder.names(display: "").sentence, "")
    }

    func testEmptyInputIsEmpty() {
        XCTAssertTrue(build(AgendaInput()).isEmpty)
    }
}
