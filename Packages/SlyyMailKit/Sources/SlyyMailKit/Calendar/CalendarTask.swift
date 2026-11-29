import Foundation

/// A task (VTODO) in a CalDAV calendar, e.g. a follow-up on a mail ("chase this on Monday").
/// SOGo keeps tasks in the same calendar collections as events; so do Radicale, Nextcloud and Apple.
public struct CalendarTask: Codable, Hashable, Sendable, Identifiable {
    public var uid: String
    public var summary: String
    /// When it is due: a day (all-day, start of that day in the local zone) or a moment.
    public var due: Date
    public var isAllDay: Bool
    /// IANA zone of a timed due date; nil = UTC (and always nil for all-day tasks).
    public var timeZoneID: String?
    /// The user's note (DESCRIPTION without the mail line).
    public var notes: String
    public var isDone: Bool
    public var completedAt: Date?
    /// The mail this task follows up on: its Message-ID ("<…>"), sender ("Name <address>") and subject.
    public var messageID: String?
    public var mailSender: String
    public var mailSubject: String

    // Where it is stored.
    public var calendarURL: String?
    public var objectURL: String?
    public var etag: String?
    /// The account it was loaded from (merged calendars); set when loaded, never written into iCalendar.
    public var accountID: UUID?

    public var id: String { AccountScope.prefix(accountID) + uid }

    /// Its calendar's `CalDAVCalendar.id` (account and URL).
    public var calendarKey: String { AccountScope.key(accountID, calendarURL ?? "") }

    public init(uid: String = UUID().uuidString.lowercased(), summary: String, due: Date, isAllDay: Bool = false,
                timeZoneID: String? = TimeZone.current.identifier, notes: String = "", isDone: Bool = false, completedAt: Date? = nil,
                messageID: String? = nil, mailSender: String = "", mailSubject: String = "") {
        self.uid = uid
        self.summary = summary
        self.due = due
        self.isAllDay = isAllDay
        self.timeZoneID = isAllDay ? nil : timeZoneID
        self.notes = notes
        self.isDone = isDone
        self.completedAt = completedAt
        self.messageID = messageID
        self.mailSender = mailSender
        self.mailSubject = mailSubject
    }

    /// A follow-up on a mail: linked to it by Message-ID, with "From <sender>: <subject>" in its description.
    public static func followUp(on mail: MessageSummary, title: String, due: Date, allDay: Bool, note: String = "") -> CalendarTask {
        CalendarTask(summary: title, due: due, isAllDay: allDay, notes: note, messageID: MessageID.normalize(mail.messageID),
                     mailSender: mail.from.first.map { $0.name.isEmpty ? $0.address : "\($0.name) <\($0.address)>" } ?? "", mailSubject: mail.subject)
    }

    /// "From <sender>: <subject>", the human-readable mail link other clients (SOGo) show in the description.
    public var mailLine: String? {
        guard messageID != nil || !mailSender.isEmpty || !mailSubject.isEmpty else { return nil }
        return "From \(mailSender.isEmpty ? "?" : mailSender): \(mailSubject)"
    }

    // MARK: Placing tasks on days

    /// Not done and due before `today` began (a timed task due earlier today still shows at its time, not as overdue).
    public func isOverdue(today: Date = Date(), calendar: Calendar = .current) -> Bool {
        !isDone && due < calendar.startOfDay(for: today)
    }

    /// Whether the task goes into the all-day strip of `day` (all-day tasks, and overdue ones moved to today)
    /// rather than at its time.
    public func showsAllDay(on day: Date, calendar: Calendar = .current) -> Bool {
        isAllDay || !calendar.isDate(due, inSameDayAs: day)
    }

    /// The tasks shown on each of `days` (start-of-day dates): every task on its due day, done ones included;
    /// undone tasks due before `today` on today instead (when today is one of `days`). Per day: overdue first,
    /// then all-day, then by due time.
    public static func byDay(_ tasks: [CalendarTask], days: [Date], today: Date = Date(), calendar: Calendar = .current) -> [Date: [CalendarTask]] {
        var result = Dictionary(days.map { ($0, [CalendarTask]()) }, uniquingKeysWith: { a, _ in a })
        let todayStart = calendar.startOfDay(for: today)
        for t in tasks {
            let day = t.isOverdue(today: today, calendar: calendar) ? todayStart : calendar.startOfDay(for: t.due)
            result[day]?.append(t)
        }
        for (day, list) in result where list.count > 1 {
            result[day] = list.sorted { a, b in
                let ka = (a.isOverdue(today: today, calendar: calendar) ? 0 : a.isAllDay ? 1 : 2, a.due)
                let kb = (b.isOverdue(today: today, calendar: calendar) ? 0 : b.isAllDay ? 1 : 2, b.due)
                return ka < kb
            }
        }
        return result
    }
}

// MARK: - VTODO reading and writing

extension ICalendarReader {
    /// The tasks (VTODOs with a DUE, or else a DTSTART) in iCalendar text.
    public static func tasks(_ text: String, defaultZone: TimeZone = .current) -> [CalendarTask] {
        guard let root = ICalComponent.parse(text) else { return [] }
        // Overrides of single occurrences of a repeating task are left out (the task shows once, as its master).
        return root.children("VTODO").filter { $0.first("RECURRENCE-ID") == nil }.compactMap { task(from: $0, calendar: root, defaultZone: defaultZone) }
    }

    public static func task(from v: ICalComponent, calendar: ICalComponent?, defaultZone: TimeZone = .current) -> CalendarTask? {
        guard let dueProp = v.first("DUE") ?? v.first("DTSTART"),
              let due = ICalTime.parse(dueProp, calendar: calendar, defaultZone: defaultZone) else { return nil }
        let status = v.first("STATUS")?.value.uppercased()
        let completed = v.first("COMPLETED").flatMap { ICalTime.parse($0, calendar: calendar, defaultZone: defaultZone)?.date }
        let done = status == "COMPLETED" || (status == nil && (completed != nil || v.first("PERCENT-COMPLETE")?.value == "100"))
        var t = CalendarTask(
            uid: v.first("UID")?.value ?? UUID().uuidString,
            summary: v.first("SUMMARY")?.text ?? "",
            due: due.date,
            isAllDay: due.isAllDay,
            timeZoneID: due.timeZone?.identifier,
            isDone: done,
            completedAt: done ? completed : nil,
            messageID: v.first("X-SLYY-MESSAGE-ID")?.text.nilIfEmpty,
            mailSender: v.first("X-SLYY-MAIL-FROM")?.text ?? "",
            mailSubject: v.first("X-SLYY-MAIL-SUBJECT")?.text ?? ""
        )
        // The mail line we wrote at the end of the description is not part of the note.
        var description = v.first("DESCRIPTION")?.text ?? ""
        if let line = t.mailLine, description.hasSuffix(line) {
            description.removeLast(line.count)
            while description.last?.isNewline == true { description.removeLast() }
        }
        t.notes = description
        return t
    }
}

extension ICalendarWriter {
    /// Writes `task` into a VTODO, keeping properties we don't manage (alarms, categories, priority, X- props).
    public static func apply(_ t: CalendarTask, to v: ICalComponent, now: Date = Date()) {
        let zone = t.isAllDay ? nil : t.timeZoneID.flatMap(TimeZone.init(identifier:))
        v.set("UID", t.uid)
        v.set("DTSTAMP", ICalTime.formatUTC(now))
        if v.first("CREATED") == nil { v.set("CREATED", ICalTime.formatUTC(now)) }
        v.set("LAST-MODIFIED", ICalTime.formatUTC(now))
        v.setText("SUMMARY", t.summary)
        v.set(ICalTime.property("DUE", date: t.due, allDay: t.isAllDay, zone: zone))
        // A DTSTART after the due date would make the task invalid (RFC 5545 §3.6.2).
        if let start = v.first("DTSTART").flatMap({ ICalTime.parse($0, calendar: nil)?.date }), start > t.due { v.remove("DTSTART") }
        if t.isDone {
            v.set("STATUS", "COMPLETED")
            v.set("PERCENT-COMPLETE", "100")
            v.set("COMPLETED", ICalTime.formatUTC(t.completedAt ?? now))
        } else {
            v.set("STATUS", "NEEDS-ACTION")
            if v.first("PERCENT-COMPLETE")?.value == "100" { v.remove("PERCENT-COMPLETE") }
            v.remove("COMPLETED")
        }
        var description = t.notes
        if let line = t.mailLine { description += (description.isEmpty ? "" : "\n\n") + line }
        v.setText("DESCRIPTION", description)
        v.setText("X-SLYY-MESSAGE-ID", t.messageID)
        v.setText("X-SLYY-MAIL-FROM", t.mailSender)
        v.setText("X-SLYY-MAIL-SUBJECT", t.mailSubject)
    }

    /// A complete calendar object holding the task, updating `original` (the stored object) when given.
    public static func object(_ t: CalendarTask, keeping original: ICalComponent? = nil, now: Date = Date()) -> String {
        let cal: ICalComponent
        if let original {
            cal = original.copy()
            cal.set("PRODID", prodID)
            cal.remove("METHOD")
        } else {
            cal = calendar(method: nil)
        }
        let existing = cal.children("VTODO").first { $0.first("UID")?.value == t.uid && $0.first("RECURRENCE-ID") == nil }
        let v = existing ?? ICalComponent("VTODO")
        if existing == nil { cal.components.append(v) }
        apply(t, to: v, now: now)
        ensureTimeZones(cal)
        return cal.serialize()
    }
}
