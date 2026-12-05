import Foundation

/// What the assistant proposes. Nothing is sent, saved or written by the assistant itself: every proposal is shown
/// to the user, who inserts the text, reviews the event, or confirms the action.
public enum AssistantProposal: Equatable, Sendable, Identifiable {
    case draft(DraftProposal)
    case event(EventProposal)
    /// A change in a connected system (task in Odoo, CRM note, …): runs only after the user confirms.
    case action(ActionProposal)

    public var id: String {
        switch self {
        case .draft(let d): return "draft-\(d.body.hashValue)"
        case .event(let e): return "event-\(e.title)-\(e.start.timeIntervalSince1970)"
        case .action(let a): return "action-\(a.tool)-\(a.title.hashValue)"
        }
    }
}

public struct DraftProposal: Equatable, Sendable {
    public var subject: String?
    public var to: [EmailAddress]
    public var cc: [EmailAddress]
    public var body: String

    public init(subject: String? = nil, to: [EmailAddress] = [], cc: [EmailAddress] = [], body: String) {
        self.subject = subject
        self.to = to
        self.cc = cc
        self.body = body
    }
}

public struct EventProposal: Equatable, Sendable {
    public var title: String
    public var start: Date
    public var end: Date
    public var allDay: Bool
    public var location: String
    public var attendees: [EmailAddress]
    public var video: Bool
    public var notes: String

    public init(title: String, start: Date, end: Date, allDay: Bool = false, location: String = "", attendees: [EmailAddress] = [], video: Bool = false, notes: String = "") {
        self.title = title
        self.start = start
        self.end = end
        self.allDay = allDay
        self.location = location
        self.attendees = attendees
        self.video = video
        self.notes = notes
    }

    public func calendarEvent(organizer: EmailAddress?) -> CalendarEvent {
        var e = CalendarEvent(summary: title, location: location, notes: notes, start: start, end: end, isAllDay: allDay)
        e.organizer = attendees.isEmpty ? nil : organizer
        e.attendees = attendees.map { Attendee(email: $0.address, name: $0.name) }
        return e
    }
}

/// A write in a data source, prepared by the agent and run (`assist/confirm`) only after the user says OK.
public struct ActionProposal: Equatable, Sendable {
    /// Short label, e.g. "Task in Odoo".
    public var title: String
    /// What will happen, in words the user can check.
    public var detail: String
    /// The Haven tool that does it (`<source>__<tool>`), and its arguments.
    public var tool: String
    public var arguments: JSONValue
    /// Which run proposed it, and its id there (for `assist/confirm`).
    public var runID: String
    public var proposalID: String

    public init(title: String, detail: String, tool: String, arguments: JSONValue, runID: String = "", proposalID: String = "") {
        self.title = title
        self.detail = detail
        self.tool = tool
        self.arguments = arguments
        self.runID = runID
        self.proposalID = proposalID
    }

    /// "odoo__create_task" → "odoo"
    public var source: String { tool.components(separatedBy: "__").first ?? tool }
}

/// Progress of one request, streamed to the UI.
public enum AssistantEvent: Equatable, Sendable {
    /// More answer text (append).
    case text(String)
    /// One of Mailr's tools is running for the agent, e.g. "mailr__search_mail".
    case usingTool(String)
    /// A finished step for the "what Haven did" list, e.g. "mail · searched “Schott Montage”, 9 hits".
    case step(String)
    /// A mail the answer may cite as [n] (found by Mailr's search tool).
    case source(Int, MessageSummary)
    case proposal(AssistantProposal)
    case done
}

/// Mailr's mailbox as the agent sees it: search across folders and read a message. Read-only.
public protocol MailboxAccess: Sendable {
    func searchAll(_ query: String, limit: Int) async throws -> [MessageSummary]
    func plainText(of message: MessageSummary) async throws -> String
}

extension MailService: MailboxAccess {
    /// Searches Inbox, Sent and Archive (Gmail: All Mail), newest first, without marking anything as read.
    public func searchAll(_ query: String, limit: Int) async throws -> [MessageSummary] {
        var paths = ["INBOX"]
        for use in [SpecialUse.sent, .archive, .all] {
            if let f = try await folder(use), !paths.contains(f.serverPath) { paths.append(f.serverPath) }
        }
        var hits: [MessageSummary] = []
        for p in paths { hits += (try? await search(in: p, text: query)) ?? [] }
        return Array(MessageThreads.unique(hits.sorted { $0.date > $1.date }).prefix(limit))
    }

    public func plainText(of m: MessageSummary) async throws -> String {
        try await message(m, markSeen: false).plainText
    }
}

/// Where the prompt was typed, and what Mailr knows there.
public enum AssistantContext: Sendable {
    /// The mail being written.
    case composing(to: String, cc: String, subject: String, body: String, quoted: String, from: String)
    /// The mail being read (plain text), with its headers; `thread` holds the earlier messages of its conversation.
    case reading(from: String, to: String, cc: String, date: Date?, subject: String, text: String, me: String, thread: String = "")
    /// A question about the whole mailbox (asked from the search field).
    case mailbox(question: String, me: String)

    var description: String {
        let limit = 24_000
        switch self {
        case let .composing(to, cc, subject, body, quoted, from):
            var s = "The user is writing a mail.\nFrom: \(from)\nTo: \(to)\n"
            if !cc.isEmpty { s += "Cc: \(cc)\n" }
            s += "Subject: \(subject)\n\nDraft so far:\n\(body.isEmpty ? "(empty)" : String(body.prefix(limit)))\n"
            if !quoted.isEmpty { s += "\nThe mail being answered (quoted below the draft):\n\(String(quoted.prefix(limit)))\n" }
            return s
        case let .reading(from, to, cc, date, subject, text, me, thread):
            var s = "The user (\(me)) is reading this mail.\nFrom: \(from)\nTo: \(to)\n"
            if !cc.isEmpty { s += "Cc: \(cc)\n" }
            if let date { s += "Date: \(MailAssistant.iso.string(from: date))\n" }
            s += "Subject: \(subject)\n\n\(String(text.prefix(limit)))\n"
            if !thread.isEmpty { s += "\nEarlier messages of this conversation, oldest first:\n\(String(thread.prefix(limit)))\n" }
            return s
        case let .mailbox(question, me):
            return "The user (\(me)) asks a question about their mail. Search the mailbox with \(MailAssistant.searchTool), read what matters with \(MailAssistant.readTool), and answer with citations.\nQuestion: \(question)\n"
        }
    }
}

extension AssistantContext {
    var kind: String {
        switch self {
        case .composing: return "composing"
        case .reading: return "reading"
        case .mailbox: return "mailbox"
        }
    }
}

/// Mailr's side of an agent run on Pi-Host (via Haven, `assist/run`): sends the prompt and what Mailr knows,
/// offers its read-only mail tools, and turns the run's events into `AssistantEvent`s. The agent loop, its
/// prompt and the data-source tools live on Pi-Host; Mailr never writes by itself: proposals are shown to the user.
public struct MailAssistant: Sendable {
    public static let searchTool = "mailr__search_mail"
    public static let readTool = "mailr__read_mail"
    /// Tool output given back to the agent is cut at this many characters.
    public static let toolResultLimit = 20_000
    static let searchLimit = 15
    /// Built once (formatters are expensive); only read from after creation, which is thread-safe.
    static let iso = ISO8601DateFormatter()
    static let isoParsers = [ISO8601DateFormatter.Options.withInternetDateTime, [.withInternetDateTime, .withFractionalSeconds]].map { opts in
        let f = ISO8601DateFormatter()
        f.formatOptions = opts
        return f
    }

    public let client: HavenClient
    public var mailbox: MailboxAccess?
    public var timeZone = TimeZone.current

    public init(client: HavenClient, mailbox: MailboxAccess? = nil) {
        self.client = client
        self.mailbox = mailbox
    }

    /// Mailr's app tools (`AppTool`), read-only.
    static let tools: [JSONValue] = [
        ["name": .string(searchTool),
         "description": "Search the user's mail (Inbox, Sent, Archive) by words in sender, subject or text. Returns numbered results; cite them as [n].",
         "input_schema": ["type": "object", "properties": ["query": ["type": "string", "description": "A few words, e.g. a name and a topic."]], "required": ["query"]]],
        ["name": .string(readTool),
         "description": "Read one mail from the search results by its number.",
         "input_schema": ["type": "object", "properties": ["ref": ["type": "integer"]], "required": ["ref"]]],
    ]

    /// Runs one request. The stream ends with `.done` (or an error; `HavenClient.Failure.notAvailable` when
    /// Haven or the DART does not offer `assist/run` yet).
    public func run(_ prompt: String, context: AssistantContext) -> AsyncThrowingStream<AssistantEvent, Error> {
        AsyncThrowingStream { cont in
            let task = Task {
                do {
                    let tools = MailTools(mailbox: mailbox, emit: { cont.yield($0) })
                    let ctx: JSONValue = ["kind": .string(context.kind), "text": .string(context.description),
                                          "time_zone": .string(timeZone.identifier), "now": .string(Self.iso.string(from: Date()))]
                    let (runID, events) = try await client.assist(prompt: prompt, context: ctx, tools: mailbox == nil ? [] : Self.tools,
                                                                  appTools: { name, args in await tools.call(name, args) },
                                                                  grantPending: { _ in cont.yield(.step("Waiting for your OK in Slyy Haven")) })
                    for try await e in events {
                        if let ev = event(from: e, runID: runID) { cont.yield(ev) }
                    }
                    cont.yield(.done)
                    cont.finish()
                } catch {
                    cont.finish(throwing: error)
                }
            }
            cont.onTermination = { _ in task.cancel() }
        }
    }

    /// Runs a confirmed action through Pi-Host (Haven may ask the user once more, per its own write rules).
    public func perform(_ action: ActionProposal) async throws -> String {
        let out = try await client.confirm(runID: action.runID, proposalID: action.proposalID)
        if let text = out["text"]?.string, !text.isEmpty { return text }
        return out.jsonText
    }

    /// One `assist/event` → what the UI shows; unknown kinds are skipped (newer Pi-Hosts may send more).
    func event(from p: JSONValue, runID: String) -> AssistantEvent? {
        switch p["kind"]?.string {
        case "text": return p["text"]?.string.map { .text($0) }
        case "step": return p["text"]?.string.map { .step($0) }
        case "source": return p["title"]?.string.map { .step("source · " + $0) }
        case "proposal":
            guard let a = p["proposal"] else { return nil }
            switch a["type"]?.string {
            case "draft": return Self.draft(from: a).map { .proposal(.draft($0)) }
            case "event": return Self.event(from: a, timeZone: timeZone).map { .proposal(.event($0)) }
            case "action": return Self.action(from: a, runID: runID).map { .proposal(.action($0)) }
            default: return nil
            }
        default: return nil
        }
    }

    static func action(from a: JSONValue, runID: String) -> ActionProposal? {
        guard let title = a["title"]?.string, let tool = a["tool"]?.string, !tool.isEmpty, let id = a["proposal_id"]?.string else { return nil }
        return ActionProposal(title: title, detail: a["detail"]?.string ?? "", tool: tool, arguments: a["arguments"] ?? .object([:]), runID: runID, proposalID: id)
    }

    // MARK: Parsing proposals

    static func addresses(_ v: JSONValue?) -> [EmailAddress] {
        let items: [String]
        if let a = v?.array { items = a.compactMap(\.string) } else if let s = v?.string { items = [s] } else { items = [] }
        return items.flatMap { EmailAddress.parseList($0) }.filter(\.isValid)
    }

    static func draft(from a: JSONValue) -> DraftProposal? {
        guard let body = a["body"]?.string, !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return DraftProposal(subject: a["subject"]?.string, to: addresses(a["to"]), cc: addresses(a["cc"]), body: body)
    }

    static func date(_ s: String?, timeZone: TimeZone) -> (Date, Bool)? {
        guard let s = s?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        for f in isoParsers {
            if let d = f.date(from: s) { return (d, false) }
        }
        // Local time without offset: "2026-12-01T10:00" / "2026-12-01T10:00:00".
        let local = DateFormatter.posix("", timeZone: timeZone)
        for fmt in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm"] {
            local.dateFormat = fmt
            if let d = local.date(from: s) { return (d, false) }
        }
        local.dateFormat = "yyyy-MM-dd"
        if let d = local.date(from: s) { return (d, true) }
        return nil
    }

    static func event(from a: JSONValue, timeZone: TimeZone) -> EventProposal? {
        guard let title = a["title"]?.string, !title.isEmpty, let (start, dateOnly) = date(a["start"]?.string, timeZone: timeZone) else { return nil }
        let allDay = a["all_day"]?.bool ?? dateOnly
        var end = date(a["end"]?.string, timeZone: timeZone)?.0 ?? start.addingTimeInterval(allDay ? 86400 : 3600)
        if end <= start { end = start.addingTimeInterval(allDay ? 86400 : 3600) }
        return EventProposal(title: title, start: start, end: end, allDay: allDay, location: a["location"]?.string ?? "",
                             attendees: addresses(a["attendees"]), video: a["video"]?.bool ?? false, notes: a["notes"]?.string ?? "")
    }
}

/// Mailr's app tools for one run: answers `app_tools/call` for `mailr__search_mail` and `mailr__read_mail`
/// (read-only, through Mailr's own mail connection) and shows the mails found as numbered sources.
actor MailTools {
    let mailbox: MailboxAccess?
    let emit: @Sendable (AssistantEvent) -> Void
    /// Mails found so far in this run; the agent reads and cites them as [n].
    private var refs: [MessageSummary] = []

    init(mailbox: MailboxAccess?, emit: @escaping @Sendable (AssistantEvent) -> Void) {
        self.mailbox = mailbox
        self.emit = emit
    }

    /// The tool result: `{content: [{type: "text", text}], is_error?}`.
    func call(_ name: String, _ args: JSONValue) async -> JSONValue {
        let (text, failed) = await run(name, args)
        var r: [String: JSONValue] = ["content": [["type": "text", "text": .string(text)]]]
        if failed { r["is_error"] = true }
        return .object(r)
    }

    private func run(_ name: String, _ args: JSONValue) async -> (String, Bool) {
        let iso = MailAssistant.iso
        switch name {
        case MailAssistant.searchTool:
            guard let mailbox, let q = args["query"]?.string, !q.isEmpty else { return ("Error: query is required.", true) }
            emit(.usingTool(name))
            let hits = (try? await mailbox.searchAll(q, limit: MailAssistant.searchLimit)) ?? []
            var lines: [String] = []
            for h in hits {
                let n: Int
                if let i = refs.firstIndex(where: { $0.id == h.id }) { n = i + 1 } else {
                    refs.append(h)
                    n = refs.count
                    emit(.source(n, h))
                }
                lines.append("[\(n)] \(iso.string(from: h.date)) · from \(h.from.first?.headerValue ?? "?") · to \(h.to.map(\.address).joined(separator: ", ")) · \(h.subject)")
            }
            emit(.step("mail · searched “\(q)”, \(hits.count) \(hits.count == 1 ? "hit" : "hits")"))
            return (lines.isEmpty ? "No mail found." : lines.joined(separator: "\n"), false)
        case MailAssistant.readTool:
            guard let mailbox, let n = args["ref"]?.number.map(Int.init), n >= 1, n <= refs.count else {
                return ("Error: ref must be a number from the search results.", true)
            }
            emit(.usingTool(name))
            let m = refs[n - 1]
            let body = (try? await mailbox.plainText(of: m)) ?? ""
            emit(.step("mail · read [\(n)] \(m.subject)"))
            return (String("[\(n)] From: \(m.from.first?.headerValue ?? "")\nTo: \(m.to.map(\.headerValue).joined(separator: ", "))\nDate: \(iso.string(from: m.date))\nSubject: \(m.subject)\n\n\(body)".prefix(MailAssistant.toolResultLimit)), false)
        default:
            return ("Error: unknown tool \(name).", true)
        }
    }
}
