import Foundation

public enum ParticipationStatus: String, Codable, Sendable, CaseIterable {
    case needsAction = "NEEDS-ACTION"
    case accepted = "ACCEPTED"
    case declined = "DECLINED"
    case tentative = "TENTATIVE"
    case delegated = "DELEGATED"
}

public struct Attendee: Codable, Hashable, Sendable, Identifiable {
    public var email: String
    public var name: String
    public var status: ParticipationStatus
    public var role: String
    public var rsvp: Bool

    public var id: String { email.lowercased() }

    public init(email: String, name: String = "", status: ParticipationStatus = .needsAction, role: String = "REQ-PARTICIPANT", rsvp: Bool = true) {
        (self.email, self.name, self.status, self.role, self.rsvp) = (email, name, status, role, rsvp)
    }

    /// The organizer as attendee: accepted chair, no answer expected (as Outlook and Apple list it).
    public static func chair(_ organizer: EmailAddress) -> Attendee {
        Attendee(email: organizer.address, name: organizer.name, status: .accepted, role: "CHAIR", rsvp: false)
    }

    /// The attendee as a mail recipient.
    public var mailAddress: EmailAddress { EmailAddress(name: name, address: email) }
}

/// One event (or one occurrence of a recurring event).
public struct CalendarEvent: Codable, Hashable, Sendable, Identifiable {
    public var uid: String
    public var summary: String
    public var location: String
    public var notes: String
    public var start: Date
    public var end: Date
    public var isAllDay: Bool
    /// IANA zone of the event's wall-clock time; nil = UTC/floating.
    public var timeZoneID: String?
    public var recurrence: RecurrenceRule?
    public var exceptionDates: [Date]
    public var organizer: EmailAddress?
    public var attendees: [Attendee]
    public var sequence: Int
    public var status: String
    public var videoURL: URL?
    /// Set on expanded occurrences of a recurring event and on exception overrides.
    public var recurrenceID: Date?
    /// Reminder before start, in minutes (from the first VALARM), nil = none.
    public var alarmMinutes: Int?

    // Where it is stored.
    public var calendarURL: String?
    public var objectURL: String?
    public var etag: String?
    /// The account it was loaded from (merged calendars); set when loaded, never written into iCalendar.
    public var accountID: UUID?

    /// Unique across accounts: an invitation between two of my accounts is in both calendars with one UID.
    public var id: String { AccountScope.prefix(accountID) + uid + (recurrenceID.map { "#\(Int($0.timeIntervalSince1970))" } ?? "") }

    /// Its calendar's `CalDAVCalendar.id` (account and URL).
    public var calendarKey: String { AccountScope.key(accountID, calendarURL ?? "") }

    public var duration: TimeInterval { end.timeIntervalSince(start) }
    public var isRecurring: Bool { recurrence != nil }
    public var isCancelled: Bool { status.uppercased() == "CANCELLED" }

    public init(uid: String = UUID().uuidString.lowercased(), summary: String, location: String = "", notes: String = "", start: Date, end: Date, isAllDay: Bool = false, timeZoneID: String? = TimeZone.current.identifier, recurrence: RecurrenceRule? = nil, exceptionDates: [Date] = [], organizer: EmailAddress? = nil, attendees: [Attendee] = [], sequence: Int = 0, status: String = "CONFIRMED", videoURL: URL? = nil, recurrenceID: Date? = nil, alarmMinutes: Int? = 10) {
        (self.uid, self.summary, self.location, self.notes, self.start) = (uid, summary, location, notes, start)
        (self.end, self.isAllDay, self.timeZoneID, self.recurrence) = (end, isAllDay, timeZoneID, recurrence)
        (self.exceptionDates, self.organizer, self.attendees) = (exceptionDates, organizer, attendees)
        (self.sequence, self.status, self.videoURL, self.recurrenceID) = (sequence, status, videoURL, recurrenceID)
        self.alarmMinutes = alarmMinutes
    }

    public func overlaps(_ from: Date, _ to: Date) -> Bool { start < to && (end > from || (end == start && start >= from)) }

    /// The location to show: nil when empty or when it is only the video link (shown as such).
    public var shownLocation: String? { location.isEmpty || location == videoURL?.absoluteString ? nil : location }

    /// The events on each of `days` (start-of-day dates, ascending), in one pass: `result[d]` is exactly
    /// `events.filter { $0.overlaps(d, d + 1 day) }`, input order kept. Lets a calendar grid split once per redraw.
    public static func byDay(_ events: [CalendarEvent], days: [Date], calendar: Calendar = .current) -> [Date: [CalendarEvent]] {
        let ends = days.map { calendar.date(byAdding: .day, value: 1, to: $0)! }
        var result = Dictionary(days.map { ($0, [CalendarEvent]()) }, uniquingKeysWith: { a, _ in a })
        for e in events {
            // First day ending after the start; from there the matching days are one run.
            var lo = 0, hi = ends.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if ends[mid] > e.start { hi = mid } else { lo = mid + 1 }
            }
            for i in lo..<days.count {
                guard e.overlaps(days[i], ends[i]) else { break }
                result[days[i]]?.append(e)
            }
        }
        return result
    }

    /// Upcoming days as a list (the calendar's Agenda): the days in [`start`'s day, `count` days on) with events
    /// or tasks, in order. Events as `byDay` (an expanded occurrence on each day it touches; all-day first, then
    /// by start), tasks as `CalendarTask.byDay` (overdue ones on today).
    public static func agenda(from start: Date, count: Int, events: [CalendarEvent], tasks: [CalendarTask] = [],
                              today: Date = Date(), calendar: Calendar = .current) -> [AgendaDay] {
        let days = calendar.days(from: calendar.startOfDay(for: start), count: count)
        let eventsByDay = byDay(events, days: days, calendar: calendar)
        let tasksByDay = CalendarTask.byDay(tasks, days: days, today: today, calendar: calendar)
        return days.compactMap { d in
            let list = (eventsByDay[d] ?? []).sorted { ($0.isAllDay ? 0 : 1, $0.start) < ($1.isAllDay ? 0 : 1, $1.start) }
            let dayTasks = tasksByDay[d] ?? []
            return list.isEmpty && dayTasks.isEmpty ? nil : AgendaDay(date: d, events: list, tasks: dayTasks)
        }
    }

    /// My participation status if I'm an attendee.
    public func status(of email: String) -> ParticipationStatus? {
        attendees.first { $0.email.caseInsensitiveCompare(email) == .orderedSame }?.status
    }

    /// True without an organizer or when it is one of `addresses` (lower-cased, e.g. `AccountSettings.myAddresses`).
    public func isOrganized(byAnyOf addresses: Set<String>) -> Bool {
        organizer.map { addresses.contains($0.address.lowercased()) } ?? true
    }
}

/// One day of the calendar's Agenda list (`CalendarEvent.agenda`).
public struct AgendaDay: Identifiable, Sendable {
    public var date: Date
    public var events: [CalendarEvent]
    public var tasks: [CalendarTask]
    public var id: Date { date }
}

extension Calendar {
    /// A Gregorian calendar in `zone`.
    public static func gregorian(_ zone: TimeZone) -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        return cal
    }

    /// `count` consecutive days: `start`, then a day later each.
    public func days(from start: Date, count: Int) -> [Date] {
        (0..<count).map { date(byAdding: .day, value: $0, to: start)! }
    }

    /// The page a two-finger trackpad swipe of `dx`, `dy` turns: 1 next, -1 previous, nil none (short, mostly up or down, or not
    /// `over` the calendar: the app's scroll monitor also sees a mail or the writer in another window). `inverted`: natural scrolling.
    public static func swipePage(dx: Double, dy: Double, over: Bool, inverted: Bool) -> Int? {
        over && abs(dx) > 60 && abs(dx) > 2 * abs(dy) ? ((dx < 0) == inverted ? 1 : -1) : nil
    }
}

/// Reading events from iCalendar data.
public enum ICalendarReader {
    public struct Result {
        public var method: String?
        /// Master events and standalone exceptions, unexpanded.
        public var events: [CalendarEvent]
        public var root: ICalComponent?
    }

    public static func read(_ text: String, defaultZone: TimeZone = .current) -> Result {
        guard let root = ICalComponent.parse(text) else { return Result(method: nil, events: [], root: nil) }
        let method = root.first("METHOD")?.value.uppercased()
        let events = root.children("VEVENT").compactMap { event(from: $0, calendar: root, defaultZone: defaultZone) }
        return Result(method: method, events: events, root: root)
    }

    /// Every date of the event's EXDATE properties (comma lists included).
    static func exceptionDates(of v: ICalComponent, calendar: ICalComponent?, defaultZone: TimeZone = .current) -> [Date] {
        v.all("EXDATE").flatMap { ex in
            ex.value.split(separator: ",").compactMap {
                ICalTime.parse(String($0), tzid: ex.param("TZID"), isDate: ex.param("VALUE")?.uppercased() == "DATE", calendar: calendar, defaultZone: defaultZone)?.date
            }
        }
    }

    public static func event(from v: ICalComponent, calendar: ICalComponent?, defaultZone: TimeZone = .current) -> CalendarEvent? {
        guard let dtstart = v.first("DTSTART"), let start = ICalTime.parse(dtstart, calendar: calendar, defaultZone: defaultZone) else { return nil }
        let end = if let dtend = v.first("DTEND"), let e = ICalTime.parse(dtend, calendar: calendar, defaultZone: defaultZone) {
            max(e.date, start.date)
        } else if let dur = v.first("DURATION")?.value, let secs = parseDuration(dur) {
            max(start.date.addingTimeInterval(secs), start.date)
        } else { start.isAllDay ? start.date.addingTimeInterval(86400) : start.date }
        let zone = start.timeZone ?? defaultZone
        let exdates = exceptionDates(of: v, calendar: calendar, defaultZone: defaultZone)
        let organizer = v.first("ORGANIZER").map { p in EmailAddress(name: p.param("CN") ?? "", address: p.value.droppingScheme("mailto:")) }
        let attendees: [Attendee] = v.all("ATTENDEE").map { p in
            Attendee(
                email: p.value.droppingScheme("mailto:"), name: p.param("CN") ?? "",
                status: ParticipationStatus(rawValue: (p.param("PARTSTAT") ?? "NEEDS-ACTION").uppercased()) ?? .needsAction,
                role: p.param("ROLE") ?? "REQ-PARTICIPANT", rsvp: p.param("RSVP")?.uppercased() == "TRUE"
            )
        }
        let description = v.first("DESCRIPTION")?.text ?? ""
        let location = v.first("LOCATION")?.text ?? ""
        let video = v.first("X-SLYY-VIDEO-URL").flatMap { URL(string: $0.value) }
            ?? v.first("X-JITSI-URL").flatMap { URL(string: $0.value) }
            ?? v.first("URL").flatMap { URL(string: $0.value) }.flatMap { JitsiRoom.findLink(in: $0.absoluteString) }
            ?? JitsiRoom.findLink(in: location + "\n" + description)
        let alarm = v.children("VALARM").first?.first("TRIGGER").flatMap { parseDuration($0.value) }.map { Int(-$0 / 60) }
        return CalendarEvent(
            uid: v.first("UID")?.value ?? UUID().uuidString, summary: v.first("SUMMARY")?.text ?? "", location: location,
            notes: JitsiRoom.stripDescriptionBlock(description), start: start.date, end: end, isAllDay: start.isAllDay,
            timeZoneID: start.isAllDay ? nil : start.timeZone?.identifier,
            recurrence: v.first("RRULE").flatMap { RecurrenceRule($0.value, defaultZone: zone) }, exceptionDates: exdates,
            organizer: organizer, attendees: attendees, sequence: Int(v.first("SEQUENCE")?.value ?? "0") ?? 0,
            status: v.first("STATUS")?.value.uppercased() ?? "CONFIRMED", videoURL: video,
            recurrenceID: v.first("RECURRENCE-ID").flatMap { ICalTime.parse($0, calendar: calendar, defaultZone: defaultZone)?.date },
            alarmMinutes: alarm
        )
    }

    /// ISO 8601 duration (P1D, PT15M, -PT10M, P1W) → seconds.
    public static func parseDuration(_ s: String) -> TimeInterval? {
        var str = s.uppercased()
        var sign: Double = 1
        if str.hasPrefix("-") { sign = -1; str.removeFirst() }
        if str.hasPrefix("+") { str.removeFirst() }
        guard str.hasPrefix("P") else { return nil }
        str.removeFirst()
        var total: Double = 0
        var num = ""
        var inTime = false
        for ch in str {
            if ch == "T" { inTime = true; continue }
            if ch.isNumber { num.append(ch); continue }
            let units: [Character: Double] = ["W": 7 * 86400, "D": 86400, "H": 3600, "M": inTime ? 60 : 30 * 86400, "S": 1]
            guard let unit = units[ch] else { return nil }
            total += (Double(num) ?? 0) * unit
            num = ""
        }
        return sign * total
    }

    /// Expands masters (with RRULE) into occurrences in [from, to), applying exceptions and EXDATEs.
    public static func expand(_ events: [CalendarEvent], from: Date, to: Date, defaultZone: TimeZone = .current) -> [CalendarEvent] {
        var out: [CalendarEvent] = []
        for (_, group) in Dictionary(grouping: events, by: \.uid) {
            let masters = group.filter { $0.recurrenceID == nil }
            let exceptions = group.filter { $0.recurrenceID != nil }
            guard let master = masters.first else {
                out += exceptions.filter { $0.overlaps(from, to) && !$0.isCancelled }
                continue
            }
            guard let rule = master.recurrence else {
                if master.overlaps(from, to) { out.append(master) }
                continue
            }
            let zone = master.timeZoneID.flatMap(TimeZone.init(identifier:)) ?? defaultZone
            let overridden = Dictionary(exceptions.compactMap { e in e.recurrenceID.map { ($0, e) } }, uniquingKeysWith: { a, _ in a })
            // Start one event length before `from` so events that began earlier but still run are included.
            let starts = rule.occurrences(start: master.start, zone: zone, rangeStart: from.addingTimeInterval(-master.duration), rangeEnd: to, exdates: Set(master.exceptionDates))
            let startSet = Set(starts)
            for s in starts {
                if let ex = overridden[s] {
                    if !ex.isCancelled, ex.overlaps(from, to) { out.append(ex) }
                    continue
                }
                var occ = master
                occ.start = s
                occ.end = s.addingTimeInterval(master.duration)
                occ.recurrenceID = s
                if occ.overlaps(from, to) { out.append(occ) }
            }
            // Exceptions moved into the range from outside their original slot.
            for ex in exceptions where !ex.isCancelled && ex.overlaps(from, to) && !startSet.contains(ex.recurrenceID!) { out.append(ex) }
        }
        return out.sorted { $0.start < $1.start }
    }
}

/// Writing events and iTIP messages (RFC 5546).
public enum ICalendarWriter {
    public static let prodID = "-//Slyy//Slyy Mail 0.1//EN"

    static func calendar(method: String?) -> ICalComponent {
        let cal = ICalComponent("VCALENDAR")
        cal.set("PRODID", prodID)
        cal.set("VERSION", "2.0")
        cal.set("CALSCALE", "GREGORIAN")
        if let method { cal.set("METHOD", method) }
        return cal
    }

    /// Writes `event` into a VEVENT, keeping properties we don't manage (alarms, X- props, attachments).
    public static func apply(_ e: CalendarEvent, to v: ICalComponent, now: Date = Date()) {
        let zone = e.isAllDay ? nil : e.timeZoneID.flatMap(TimeZone.init(identifier:))
        v.set("UID", e.uid)
        v.set("DTSTAMP", ICalTime.formatUTC(now))
        if v.first("CREATED") == nil { v.set("CREATED", ICalTime.formatUTC(now)) }
        v.set("LAST-MODIFIED", ICalTime.formatUTC(now))
        v.set("SEQUENCE", String(e.sequence))
        v.setText("SUMMARY", e.summary)
        v.set(ICalTime.property("DTSTART", date: e.start, allDay: e.isAllDay, zone: zone))
        v.remove("DURATION")
        v.set(ICalTime.property("DTEND", date: e.isAllDay ? max(e.end, e.start.addingTimeInterval(86400)) : e.end, allDay: e.isAllDay, zone: zone))
        v.set("STATUS", e.status)
        v.set("TRANSP", "OPAQUE")
        if let r = e.recurrence { v.set("RRULE", r.rruleString) } else { v.remove("RRULE") }
        v.remove("EXDATE")
        for ex in e.exceptionDates { v.properties.append(ICalTime.property("EXDATE", date: ex, allDay: e.isAllDay, zone: zone)) }
        if let rid = e.recurrenceID { v.set(ICalTime.property("RECURRENCE-ID", date: rid, allDay: e.isAllDay, zone: zone)) }

        var description = e.notes
        var location = e.location
        v.remove("X-SLYY-VIDEO-URL")
        v.remove("X-JITSI-URL")
        if let url = e.videoURL {
            description = JitsiRoom.descriptionBlock(url) + (e.notes.isEmpty ? "" : "\n" + e.notes)
            if location.isEmpty { location = url.absoluteString }
            v.set("URL", url.absoluteString)
            v.set("X-SLYY-VIDEO-URL", url.absoluteString)
            v.set("X-JITSI-URL", url.absoluteString)
            v.set("X-MICROSOFT-SKYPETEAMSMEETINGURL", url.absoluteString) // Outlook shows a "Join" button for this
        } else if v.first("URL").map({ JitsiRoom.findLink(in: $0.value) != nil }) == true {
            v.remove("URL")
            v.remove("X-MICROSOFT-SKYPETEAMSMEETINGURL")
        }
        v.setText("DESCRIPTION", description)
        v.setText("LOCATION", location)

        v.remove("ORGANIZER")
        v.remove("ATTENDEE")
        if !e.attendees.isEmpty, let org = e.organizer {
            v.properties.append(person("ORGANIZER", org.name, org.address))
            for a in e.attendees {
                var ap: [String: String] = ["PARTSTAT": a.status.rawValue, "ROLE": a.role, "CUTYPE": "INDIVIDUAL"]
                if a.rsvp { ap["RSVP"] = "TRUE" }
                v.properties.append(person("ATTENDEE", a.name, a.email, ap))
            }
        }
        v.components.removeAll { $0.name == "VALARM" }
        if let minutes = e.alarmMinutes {
            let alarm = ICalComponent("VALARM")
            alarm.set("ACTION", "DISPLAY")
            alarm.setText("DESCRIPTION", e.summary.isEmpty ? "Reminder" : e.summary)
            alarm.set("TRIGGER", "-PT\(max(0, minutes))M")
            v.components.append(alarm)
        }
    }

    /// A complete calendar object for storage (no METHOD) or an iTIP message (with METHOD).
    public static func object(_ e: CalendarEvent, method: String? = nil, keeping original: ICalComponent? = nil) -> String {
        let cal = container(original: original, method: method)
        // The master, or for a single occurrence (RECURRENCE-ID) its override, never the master in its place.
        return upsert("VEVENT", in: cal, where: { $0.first("UID")?.value == e.uid && recurrenceID(of: $0, in: cal) == e.recurrenceID }) { apply(e, to: $0) }
    }

    /// A copy of `original` (PRODID refreshed, METHOD set or dropped), or a new calendar.
    static func container(original: ICalComponent?, method: String?) -> ICalComponent {
        guard let cal = original?.copy() else { return calendar(method: method) }
        cal.set("PRODID", prodID)
        if let method { cal.set("METHOD", method) } else { cal.remove("METHOD") }
        return cal
    }

    /// Writes into the first `name` component that `matches` (appended when there is none); the serialized calendar.
    static func upsert(_ name: String, in cal: ICalComponent, where matches: (ICalComponent) -> Bool, _ write: (ICalComponent) -> Void) -> String {
        let existing = cal.children(name).first(where: matches)
        let v = existing ?? ICalComponent(name)
        if existing == nil { cal.components.append(v) }
        write(v)
        return serialized(cal)
    }

    /// An ORGANIZER or ATTENDEE property: `params`, plus CN when there is a name.
    static func person(_ prop: String, _ name: String, _ address: String, _ params: [String: String] = [:]) -> ICalProperty {
        ICalProperty(prop, "mailto:\(address)", params: name.isEmpty ? params : params.merging(["CN": name]) { _, cn in cn })
    }

    static func recurrenceID(of v: ICalComponent, in cal: ICalComponent) -> Date? {
        v.first("RECURRENCE-ID").flatMap { ICalTime.parse($0, calendar: cal)?.date }
    }

    /// After a CANCEL of one occurrence: EXDATE on the master (DTSTART's form), no override; nil if nothing would remain (delete it).
    public static func cancelOccurrence(_ rid: Date, uid: String, in original: ICalComponent, now: Date = Date()) -> String? {
        let cal = original.copy()
        cal.remove("METHOD")
        cal.components.removeAll { $0.name == "VEVENT" && $0.first("UID")?.value == uid && recurrenceID(of: $0, in: cal) == rid }
        let events = cal.children("VEVENT").filter { $0.first("UID")?.value == uid }
        guard !events.isEmpty else { return nil }
        if let master = events.first(where: { $0.first("RECURRENCE-ID") == nil }), let dtstart = master.first("DTSTART"),
           let start = ICalTime.parse(dtstart, calendar: cal) {
            // A single (non-recurring) event cancelled at its own start is gone entirely.
            if master.first("RRULE") == nil && master.first("RDATE") == nil && start.date == rid { return nil }
            if !ICalendarReader.exceptionDates(of: master, calendar: cal).contains(rid) {
                let exdate = if start.isAllDay {
                    ICalTime.property("EXDATE", date: rid, allDay: true, zone: nil)
                } else if let tzid = dtstart.param("TZID"), !dtstart.value.uppercased().hasSuffix("Z") {
                    // Same TZID as DTSTART (unknown zones are read as local time, so write it that way too).
                    ICalProperty("EXDATE", ICalTime.format(rid, zone: start.timeZone ?? .current), params: ["TZID": tzid])
                } else if dtstart.value.uppercased().hasSuffix("Z") {
                    ICalProperty("EXDATE", ICalTime.formatUTC(rid))
                } else {
                    ICalProperty("EXDATE", ICalTime.format(rid, zone: .current)) // floating, like DTSTART
                }
                master.properties.append(exdate)
                master.set("LAST-MODIFIED", ICalTime.formatUTC(now))
                master.set("DTSTAMP", ICalTime.formatUTC(now))
            }
        }
        return serialized(cal)
    }

    /// The calendar as text, after adding a VTIMEZONE for every TZID used and dropping unused ones.
    static func serialized(_ cal: ICalComponent) -> String {
        let used = Set(cal.components.filter { $0.name != "VTIMEZONE" }.flatMap(\.properties).compactMap { $0.param("TZID") })
        let existing = Set(cal.children("VTIMEZONE").compactMap { $0.first("TZID")?.value })
        cal.components.removeAll { $0.name == "VTIMEZONE" && !used.contains($0.first("TZID")?.value ?? "") }
        for id in used.subtracting(existing).sorted() {
            if let tz = TimeZone(identifier: id) { cal.components.insert(ICalTime.vtimezone(for: tz), at: 0) }
        }
        return cal.serialize()
    }

    /// METHOD:REQUEST for attendees (new or updated meeting).
    public static func request(_ e: CalendarEvent) -> String { object(e, method: "REQUEST") }

    /// METHOD:CANCEL for the whole series (or one occurrence if `recurrenceID` is set).
    public static func cancel(_ e: CalendarEvent) -> String {
        var c = e
        c.status = "CANCELLED"
        c.sequence += 1
        return object(c, method: "CANCEL")
    }

    /// METHOD:REPLY from one attendee to the organizer.
    public static func reply(to invite: CalendarEvent, attendee: EmailAddress, status: ParticipationStatus, comment: String? = nil) -> String {
        let zone = invite.isAllDay ? nil : invite.timeZoneID.flatMap(TimeZone.init(identifier:))
        return upsert("VEVENT", in: calendar(method: "REPLY"), where: { _ in false }) { v in
            v.set("UID", invite.uid)
            v.set("DTSTAMP", ICalTime.formatUTC(Date()))
            v.set("SEQUENCE", String(invite.sequence))
            v.setText("SUMMARY", invite.summary)
            v.set(ICalTime.property("DTSTART", date: invite.start, allDay: invite.isAllDay, zone: zone))
            v.set(ICalTime.property("DTEND", date: invite.end, allDay: invite.isAllDay, zone: zone))
            if let rid = invite.recurrenceID { v.set(ICalTime.property("RECURRENCE-ID", date: rid, allDay: invite.isAllDay, zone: zone)) }
            if let org = invite.organizer { v.properties.append(person("ORGANIZER", org.name, org.address)) }
            v.properties.append(person("ATTENDEE", attendee.name, attendee.address, ["PARTSTAT": status.rawValue]))
            if let comment, !comment.isEmpty { v.setText("COMMENT", comment) }
        }
    }
}
