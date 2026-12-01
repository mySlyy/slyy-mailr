import Foundation

/// One line of the Agenda (#195): what needs me, from what Mailr has loaded. The app words it (localized
/// sentences such as "Reply to %@ about %@"); this only decides what, when, for whom and how urgent.
public struct AgendaItem: Identifiable, Hashable, Sendable {
    /// The icon at the start of the line.
    public enum Source: String, Hashable, Sendable { case mail, calendar, task, contact }

    /// The verb of the sentence and of the button.
    public enum Action: String, Hashable, Sendable {
        /// Unread mail waiting for my reply: "Reply to Jürgen about …", button "Reply Jürgen".
        case reply
        /// Snoozed mail coming back, or a flagged mail: "Get back to Brandt Logistik about …", "Reply Brandt".
        case getBack
        /// An event: "Meet Bob about …", "Meet Bob" (joins the video call when it has a link).
        case meet
        /// An invitation I have not answered: "Answer invitation from Heiko about …", "Answer Heiko".
        case answerInvitation
        /// A contact whose answer to my last mail is missing for days: "Call Andy about …", "Call Andy".
        case call
        /// A task: "Finish Montage-Angebot for Jürgen", "Send Jürgen" (without a person: "Mark done").
        case finish
        /// A follow-up task on a mail: "Follow up with Heiko about …", "Followup Heiko".
        case followUp
        /// A mail waiting for Send Later: "Check mail to Team about …", "Check Team-mail".
        case checkSend
    }

    public enum Group: Int, Comparable, Hashable, Sendable, CaseIterable {
        /// Overdue or within the next hour (or running now).
        case now
        case today
        /// Today + the next 7 days (shown dimmer).
        case week
        public static func < (a: Group, b: Group) -> Bool { a.rawValue < b.rawValue }
    }

    public enum Highlight: Hashable, Sendable {
        /// Orange bar and tag OVERDUE.
        case overdue
        /// Blue bar and tag IN N MIN.
        case soon(minutes: Int)
        /// Blue bar and tag NOW (an event that has begun).
        case running
    }

    /// What the time column says; the app formats it ("since 09:12", "back 14:00", "Fri 10:00", "sends Mon 9:00",
    /// "due Mon", "open 8 days").
    public enum Time: Hashable, Sendable {
        case since(Date)
        case back(Date)
        case at(Date)
        case sends(Date)
        case due(Date, allDay: Bool)
        case open(days: Int)
    }

    /// What a click on the line (and its button) works on.
    public enum Target: Hashable, Sendable {
        case message(MessageSummary)
        case snoozed(key: String, folder: String, uid: UInt32)
        case event(CalendarEvent)
        case task(CalendarTask)
        case pendingSend(UUID)
        /// My last mail of a conversation nobody answered.
        case thread(MessageSummary)
    }

    public var id: String
    public var source: Source
    public var action: Action
    public var group: Group
    public var highlight: Highlight?
    public var time: Time
    /// The person (first name) or company as the sentence names it; empty when there is none.
    public var person: String
    /// The short form for the button ("Brandt" for "Brandt Logistik").
    public var shortPerson: String
    /// The person's address (Send, Call), if known.
    public var address: EmailAddress?
    /// The subject without "Re:", "AW:", "Fwd:", "Invitation:", shortened.
    public var subject: String
    /// The moment it is about (sorting).
    public var date: Date
    public var target: Target
    /// An event's video link (Meet joins it).
    public var videoURL: URL?
}

/// What the Agenda is built from: only what Mailr has loaded (the Inbox and Sent lists, snoozes, the merged
/// calendars and tasks, Send Later). Plain values, so the rules are testable without the app.
public struct AgendaInput: Sendable {
    public struct Snooze: Hashable, Sendable {
        public var key: String
        public var until: Date
        public var subject: String
        /// "Name" or the address, as the snooze stored it.
        public var sender: String
        /// The sender's address when the app still has the mail's summary (names a company better).
        public var address: EmailAddress?
        public var folder: String
        public var uid: UInt32
        public init(key: String, until: Date, subject: String, sender: String, address: EmailAddress? = nil, folder: String, uid: UInt32) {
            self.key = key; self.until = until; self.subject = subject; self.sender = sender; self.address = address
            self.folder = folder; self.uid = uid
        }
    }

    public struct PendingSend: Hashable, Sendable {
        public var id: UUID
        public var due: Date
        public var to: [EmailAddress]
        public var subject: String
        public init(id: UUID, due: Date, to: [EmailAddress], subject: String) {
            self.id = id; self.due = due; self.to = to; self.subject = subject
        }
    }

    public var inbox: [MessageSummary]
    public var sent: [MessageSummary]
    public var snoozes: [Snooze]
    public var events: [CalendarEvent]
    public var tasks: [CalendarTask]
    /// Send Later mails only (the few seconds of the send delay are no agenda).
    public var pending: [PendingSend]
    /// All my addresses, lowercased.
    public var myAddresses: Set<String>
    /// The address book's addresses, lowercased; nil when not loaded (then anyone I wrote to counts).
    public var contactEmails: Set<String>?
    /// Titles of follow-up tasks begin with one of these ("Follow up:", "Nachfassen:").
    public var followUpPrefixes: [String]

    public init(inbox: [MessageSummary] = [], sent: [MessageSummary] = [], snoozes: [Snooze] = [], events: [CalendarEvent] = [],
                tasks: [CalendarTask] = [], pending: [PendingSend] = [], myAddresses: Set<String> = [],
                contactEmails: Set<String>? = nil, followUpPrefixes: [String] = ["Follow up:"]) {
        self.inbox = inbox; self.sent = sent; self.snoozes = snoozes; self.events = events; self.tasks = tasks
        self.pending = pending; self.myAddresses = myAddresses; self.contactEmails = contactEmails; self.followUpPrefixes = followUpPrefixes
    }
}

/// The Agenda's fixed rules (#195), until Haven words the lines from the content itself.
public enum AgendaBuilder {
    /// "Now": overdue, or within this many seconds.
    public static let soonWindow: TimeInterval = 3600
    /// Unread mail older than this many days is no longer "waiting for my reply".
    public static let replyWindowDays = 3
    /// Flagged mail counts this many days.
    public static let flaggedWindowDays = 30
    /// My last mail of a conversation is "open" after this many days without an answer, for at most `openThreadMaxDays`.
    public static let openThreadMinDays = 3
    public static let openThreadMaxDays = 30
    public static let maxOpenThreads = 3
    /// Lines per group at most.
    public static func limit(_ g: AgendaItem.Group) -> Int {
        switch g {
        case .now: return 6
        case .today: return 8
        case .week: return 6
        }
    }
    /// Subjects longer than this are cut at a word.
    public static let subjectLength = 48

    /// The lines, grouped Now / Today / Next 7 days (in that order), each group sorted and capped; every mail,
    /// conversation, event and task at most once.
    public static func items(now: Date, input: AgendaInput, calendar: Calendar = .current) -> [AgendaItem] {
        let startOfToday = calendar.startOfDay(for: now)
        let endOfToday = calendar.date(byAdding: .day, value: 1, to: startOfToday) ?? now.addingTimeInterval(86400)
        let endOfWeek = calendar.date(byAdding: .day, value: 8, to: startOfToday) ?? now.addingTimeInterval(8 * 86400)
        let mine = input.myAddresses
        func isMine(_ a: EmailAddress) -> Bool { mine.contains(a.address.lowercased()) }
        func fromMe(_ m: MessageSummary) -> Bool { m.from.contains(where: isMine) }
        let ownDomains = Set(mine.compactMap { $0.split(separator: "@").last.map(String.init) })
        func who(_ a: EmailAddress?) -> (sentence: String, button: String) { a.map { names($0, ownDomains: ownDomains) } ?? ("", "") }

        /// Group of something due or starting at `date` that is not overdue.
        func ahead(_ date: Date) -> (AgendaItem.Group, AgendaItem.Highlight?)? {
            if date <= now.addingTimeInterval(soonWindow) { return (.now, .soon(minutes: minutes(from: now, to: date))) }
            if date < endOfToday { return (.today, nil) }
            if date < endOfWeek { return (.week, nil) }
            return nil
        }

        // Conversations of the loaded Inbox and Sent lists: dedupe and "who wrote last".
        let threads = MessageThreads.group(MessageThreads.unique(input.inbox + input.sent))
        var threadKeys: [String: [String]] = [:] // message id and Message-ID key → keys of its conversation
        for t in threads {
            let keys = t.messages.map { $0.threadKey ?? "uid:\($0.id)" }
            for m in t.messages {
                threadKeys[m.id] = keys
                if let k = m.threadKey { threadKeys[k] = keys }
            }
        }
        func mailKeys(_ m: MessageSummary) -> [String] { (threadKeys[m.id] ?? [m.threadKey ?? "uid:\(m.id)"]).map { "mail:" + $0 } }
        /// A mail known by its Message-ID key (snooze, task): its conversation's keys when it is loaded.
        func mailKeys(id key: String) -> [String] { (threadKeys[key] ?? [key]).map { "mail:" + $0 } }
        let inboxIDs = Set(input.inbox.map(\.id))
        let sentIDs = Set(input.sent.map(\.id))
        let oldestInbox = input.inbox.map(\.date).min()

        var out: [AgendaItem] = []
        var seen = Set<String>()
        func add(_ item: AgendaItem, keys: [String]) {
            guard !keys.contains(where: seen.contains) else { return }
            seen.formUnion(keys)
            out.append(item)
        }

        // 1. Snoozed mail coming back.
        for s in input.snoozes.sorted(by: { $0.until < $1.until }) where s.until > now {
            guard case let (group, highlight)? = ahead(s.until) else { continue }
            let name = s.address.map { names($0, ownDomains: ownDomains) } ?? names(display: s.sender)
            var keys = ["snooze:" + s.key]
            if s.key.hasPrefix("mid:") { keys += mailKeys(id: String(s.key.dropFirst(4))) }
            add(AgendaItem(id: "snooze:" + s.key, source: .mail, action: .getBack, group: group, highlight: highlight, time: .back(s.until),
                           person: name.sentence, shortPerson: name.button, address: s.address, subject: shortSubject(s.subject), date: s.until,
                           target: .snoozed(key: s.key, folder: s.folder, uid: s.uid)), keys: keys)
        }

        // 2. Events and invitations of today and the next 7 days (a repeating event once, at its next occurrence).
        for e in input.events.sorted(by: { $0.start < $1.start }) {
            guard !e.isCancelled, !e.isAllDay, e.end > now, e.start < endOfWeek else { continue }
            let me = e.attendees.first { mine.contains($0.email.lowercased()) }
            if me?.status == .declined { continue }
            let organizer = e.organizer.flatMap { isMine($0) ? nil : $0 }
            let invitation = me?.status == .needsAction && organizer != nil
            let other = organizer ?? e.attendees.first { !mine.contains($0.email.lowercased()) && $0.role != "CHAIR" }?.mailAddress
            let placed: (AgendaItem.Group, AgendaItem.Highlight?)
            if e.start <= now {
                placed = (.now, .running)
            } else if case let (g, h)? = ahead(e.start) {
                // An open invitation is today's work, whenever the meeting is.
                placed = invitation && g == .week ? (.today, nil) : (g, h)
            } else { continue }
            let (group, highlight) = placed
            let name = who(other)
            add(AgendaItem(id: "event:" + e.id, source: .calendar, action: invitation ? .answerInvitation : .meet, group: group, highlight: highlight,
                           time: .at(e.start), person: name.sentence, shortPerson: name.button, address: other,
                           subject: shortSubject(e.summary), date: e.start, target: .event(e), videoURL: e.videoURL),
                keys: ["event:" + AccountScope.prefix(e.accountID) + e.uid])
        }

        // 3. Unread mail waiting for my reply: the newest of its conversation, to me, recent, not from a robot.
        let replyFrom = calendar.date(byAdding: .day, value: -replyWindowDays, to: now) ?? now
        for t in threads {
            let m = t.latest
            guard inboxIDs.contains(m.id), !m.isSeen, !m.isAnswered, !m.isDraft, !m.isInvite, m.date >= replyFrom,
                  let sender = m.from.first, !isMine(sender), !isAutomated(sender),
                  mine.isEmpty || m.to.contains(where: isMine) else { continue }
            let name = who(sender)
            add(AgendaItem(id: "reply:" + m.id, source: .mail, action: .reply, group: .today, highlight: nil, time: .since(m.date),
                           person: name.sentence, shortPerson: name.button, address: sender, subject: shortSubject(m.subject), date: m.date,
                           target: .message(m)), keys: mailKeys(m))
        }

        // 4. Tasks: overdue ones now, the rest on their day (follow-ups on a mail worded as such).
        for t in input.tasks.sorted(by: { $0.due < $1.due }) where !t.isDone {
            let placed: (AgendaItem.Group, AgendaItem.Highlight?)
            if t.isOverdue(today: now, calendar: calendar) || (!t.isAllDay && t.due < now) {
                placed = (.now, .overdue)
            } else if t.isAllDay {
                if t.due < endOfToday { placed = (.today, nil) } else if t.due < endOfWeek { placed = (.week, nil) } else { continue }
            } else if let a = ahead(t.due) {
                placed = a
            } else { continue }
            let (group, highlight) = placed
            let person = EmailAddress.parseList(t.mailSender).first.flatMap { $0.address.isEmpty || isMine($0) ? nil : $0 }
            let name = who(person)
            let prefix = input.followUpPrefixes.first { t.summary.lowercased().hasPrefix($0.lowercased()) }
            let subject: String
            if let prefix {
                let rest = String(t.summary.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                subject = shortSubject(t.mailSubject.isEmpty ? rest : t.mailSubject)
            } else {
                subject = shortSubject(t.summary)
            }
            var keys = ["task:" + t.id]
            if let k = MessageID.key(t.messageID) { keys += mailKeys(id: k) }
            add(AgendaItem(id: "task:" + t.id, source: .task, action: prefix != nil ? .followUp : .finish, group: group, highlight: highlight,
                           time: .due(t.due, allDay: t.isAllDay), person: name.sentence, shortPerson: name.button, address: person,
                           subject: subject, date: t.due, target: .task(t)), keys: keys)
        }

        // 5. Flagged mail (not mine), recent.
        let flaggedFrom = calendar.date(byAdding: .day, value: -flaggedWindowDays, to: now) ?? now
        for t in threads {
            guard let m = t.messages.last(where: { $0.isFlagged && inboxIDs.contains($0.id) }), m.date >= flaggedFrom, !m.isDraft,
                  let sender = m.from.first, !isMine(sender) else { continue }
            let name = who(sender)
            add(AgendaItem(id: "flag:" + m.id, source: .mail, action: .getBack, group: .today, highlight: nil, time: .since(m.date),
                           person: name.sentence, shortPerson: name.button, address: sender, subject: shortSubject(m.subject), date: m.date,
                           target: .message(m)), keys: mailKeys(m))
        }

        // 6. Contacts with an open conversation: my mail is the last one, unanswered for days, newer than the oldest
        //    loaded Inbox mail (else an answer could be outside what is loaded). One per person, the newest few.
        var open: [(MessageSummary, EmailAddress)] = []
        var people = Set<String>()
        for t in threads.sorted(by: { $0.date > $1.date }) {
            let m = t.latest
            guard sentIDs.contains(m.id), fromMe(m), !m.isDraft, let oldestInbox, m.date > oldestInbox else { continue }
            let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: m.date), to: startOfToday).day ?? 0
            guard days >= openThreadMinDays, days <= openThreadMaxDays,
                  let to = m.to.first(where: { !isMine($0) && !isAutomated($0) }),
                  input.contactEmails.map({ $0.contains(to.address.lowercased()) }) ?? true,
                  people.insert(to.address.lowercased()).inserted else { continue }
            open.append((m, to))
            if open.count == maxOpenThreads { break }
        }
        for (m, to) in open {
            let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: m.date), to: startOfToday).day ?? 0
            let name = who(to)
            add(AgendaItem(id: "open:" + m.id, source: .contact, action: .call, group: .today, highlight: nil, time: .open(days: days),
                           person: name.sentence, shortPerson: name.button, address: to, subject: shortSubject(m.subject), date: m.date,
                           target: .thread(m)), keys: mailKeys(m) + ["person:" + to.address.lowercased()])
        }

        // 7. Send Later.
        for p in input.pending.sorted(by: { $0.due < $1.due }) {
            guard case let (group, highlight)? = ahead(max(p.due, now)) else { continue }
            let to = p.to.first
            let name = who(to)
            add(AgendaItem(id: "send:" + p.id.uuidString, source: .mail, action: .checkSend, group: group, highlight: highlight,
                           time: .sends(p.due), person: name.sentence, shortPerson: name.button, address: to, subject: shortSubject(p.subject),
                           date: p.due, target: .pendingSend(p.id)), keys: ["send:" + p.id.uuidString])
        }

        return AgendaItem.Group.allCases.flatMap { g in
            Array(out.filter { $0.group == g }.sorted { order($0, $1, g) }.prefix(limit(g)))
        }
    }

    /// Now: overdue first, then by time. Today: by kind as in the wireframe (mail to answer, mail coming back, tasks,
    /// meetings, invitations, Send Later, contacts), then by time. Next 7 days: by time.
    static func order(_ a: AgendaItem, _ b: AgendaItem, _ g: AgendaItem.Group) -> Bool {
        switch g {
        case .now:
            let oa = a.highlight == .overdue ? 0 : 1, ob = b.highlight == .overdue ? 0 : 1
            return oa != ob ? oa < ob : a.date < b.date
        case .today:
            let ra = rank(a), rb = rank(b)
            return ra != rb ? ra < rb : a.date < b.date
        case .week:
            return a.date < b.date
        }
    }

    static func rank(_ i: AgendaItem) -> Int {
        switch i.action {
        case .reply: return 0
        case .getBack: return 1
        case .finish, .followUp: return 2
        case .meet: return 3
        case .answerInvitation: return 4
        case .checkSend: return 5
        case .call: return 6
        }
    }

    /// Whole minutes until `date`, at least 1 ("IN 10 MIN" at 09:50 for 10:00).
    static func minutes(from now: Date, to date: Date) -> Int {
        max(1, Int((date.timeIntervalSince(now) / 60).rounded(.up)))
    }

    // MARK: Wording helpers

    /// Invitation prefixes calendars put before the event's title (Mailr, Outlook, Google, SOGo; English and German).
    static let invitationPrefixes = ["invitation:", "updated invitation:", "einladung:", "aktualisierte einladung:", "invitation updated:"]

    /// The subject without "Re:", "AW:", "Fwd:", "Invitation:" (repeatedly), cut at a word after `subjectLength`
    /// characters with "…".
    public static func shortSubject(_ subject: String) -> String {
        var s = MessageThreads.baseSubject(subject)
        while true {
            let next = MessageThreads.baseSubject(MessageThreads.stripPrefixes(s, invitationPrefixes))
            if next == s { break }
            s = next
        }
        guard s.count > subjectLength else { return s }
        let cut = s.prefix(subjectLength)
        let word = cut.lastIndex(of: " ").map { cut[..<$0] } ?? cut
        return word.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)) + "…"
    }

    /// Mailboxes of people at a company rather than a person (the sentence names the company).
    static let functionalBoxes: Set<String> = ["info", "office", "kontakt", "contact", "service", "support", "team", "sales", "vertrieb",
                                               "dispo", "disposition", "buchhaltung", "accounting", "rechnung", "rechnungen", "invoice",
                                               "invoices", "billing", "einkauf", "bestellung", "orders", "order", "hello", "hallo", "mail",
                                               "post", "zentrale", "empfang", "verwaltung", "personal", "hr", "jobs", "presse", "press"]
    /// Words that make a display name a company's.
    static let companyWords: Set<String> = ["gmbh", "ag", "kg", "ug", "se", "ohg", "gbr", "mbh", "e.v.", "ev", "ltd", "ltd.", "inc", "inc.",
                                            "llc", "co", "co.", "&", "gmbh&co.kg", "team", "support", "service", "group", "gruppe"]
    static let legalWords: Set<String> = ["gmbh", "ag", "kg", "ug", "se", "ohg", "gbr", "mbh", "e.v.", "ev", "ltd", "ltd.", "inc", "inc.", "llc",
                                          "co", "co.", "&", "(haftungsbeschränkt)"]

    /// Mail no one answers: robots, notifications, bounces.
    public static func isAutomated(_ a: EmailAddress) -> Bool {
        let local = a.address.split(separator: "@").first.map { $0.lowercased() } ?? ""
        let robots = ["noreply", "no-reply", "no_reply", "donotreply", "do-not-reply", "mailer-daemon", "postmaster", "bounce", "bounces",
                      "notification", "notifications", "newsletter", "news", "alerts", "alert", "automailer", "daemon"]
        return robots.contains(local) || ["noreply", "no-reply", "donotreply", "bounce", "notification"].contains { local.hasPrefix($0) }
    }

    /// How the line names someone: a person by first name ("Jürgen" for "Jürgen Schott", also "Schott, Jürgen"),
    /// a company by its name without the legal form ("Brandt Logistik"), its first word on the button ("Brandt").
    /// A function mailbox at one of `ownDomains` (team@ my company) is named by its mailbox ("Team").
    public static func names(_ a: EmailAddress, ownDomains: Set<String> = []) -> (sentence: String, button: String) {
        let parts = a.address.split(separator: "@")
        let local = parts.first.map { $0.lowercased() } ?? ""
        let functional = functionalBoxes.contains(local) || isAutomated(a)
        let name = a.name.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'")))
        if !name.isEmpty, !name.contains("@") {
            let words = name.split(whereSeparator: \.isWhitespace).map(String.init)
            if functional || words.contains(where: { companyWords.contains($0.lowercased()) }) {
                let company = words.filter { !legalWords.contains($0.lowercased()) }.joined(separator: " ")
                let shown = company.isEmpty ? name : company
                return (shown, firstWord(shown))
            }
            if let comma = name.firstIndex(of: ","), !name[name.index(after: comma)...].trimmingCharacters(in: .whitespaces).isEmpty {
                let first = firstWord(String(name[name.index(after: comma)...]))
                return (first, first)
            }
            let first = firstWord(name)
            return (first, first)
        }
        if functional, parts.count == 2, ownDomains.contains(parts[1].lowercased()) {
            let box = local.capitalized
            return (box, box)
        }
        if functional, parts.count == 2 {
            // info@brandt-logistik.de → "Brandt Logistik"
            let domain = parts[1].split(separator: ".").dropLast().last.map(String.init) ?? String(parts[1])
            let company = domain.split(whereSeparator: { $0 == "-" || $0 == "_" }).map { $0.capitalized }.joined(separator: " ")
            return (company, firstWord(company))
        }
        // andy.miller@… → "Andy"
        let first = local.split(whereSeparator: { ".-_+".contains($0) }).first.map { $0.capitalized } ?? local
        return (first, first)
    }

    /// For a sender stored as text ("Name" or the address).
    public static func names(display: String) -> (sentence: String, button: String) {
        let list = EmailAddress.parseList(display)
        if display.contains("@"), let a = list.first { return names(a) }
        let name = display.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? ("", "") : names(EmailAddress(name: name, address: ""))
    }

    static func firstWord(_ s: String) -> String {
        s.split(whereSeparator: { $0.isWhitespace || $0 == "," }).first.map(String.init) ?? s
    }
}
