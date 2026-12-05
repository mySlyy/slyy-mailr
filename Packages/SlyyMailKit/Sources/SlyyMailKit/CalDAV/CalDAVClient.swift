import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum CalDAVError: Error, LocalizedError, Equatable {
    case http(Int, String)
    case discoveryFailed(String)
    case conflict
    /// A request (a redirect, a discovered address) to another server than the account's, or plain http to a server
    /// on the internet: not sent, so the password goes nowhere else.
    case notAllowed(String)

    public var errorDescription: String? {
        switch self {
        case .http(let code, let url): return "Calendar server answered \(code) for \(url)."
        case .discoveryFailed(let m): return "Could not find your calendars: \(m)"
        case .conflict: return "The event was changed elsewhere. Reload and try again."
        case .notAllowed(let url): return "Not sent to \(url): the password only goes to the calendar server set up for this account, over https."
        }
    }
}

public struct CalDAVCalendar: Codable, Hashable, Sendable, Identifiable {
    public var url: String
    public var name: String
    public var color: String?
    public var ctag: String?
    public var isReadOnly: Bool
    /// It can also hold tasks (VTODO): its supported-calendar-component-set lists VTODO, or the server names none.
    public var supportsTasks: Bool

    public init(url: String, name: String, color: String?, ctag: String?, isReadOnly: Bool, supportsTasks: Bool = true) {
        self.url = url
        self.name = name
        self.color = color
        self.ctag = ctag
        self.isReadOnly = isReadOnly
        self.supportsTasks = supportsTasks
    }

    /// The account it belongs to (merged calendars); set when loaded.
    public var accountID: UUID?

    /// Unique across accounts: the account and the URL (two accounts can share a login or a path on another host).
    public var id: String { AccountScope.key(accountID, url) }
}

/// A stored calendar resource (.ics) with its events (master + exceptions).
public struct CalendarObject: Sendable {
    public var url: String
    public var etag: String?
    public var ics: String
    public var events: [CalendarEvent]
}

/// CalDAV (RFC 4791) client: discovery, calendar list, time-range query, PUT/DELETE with ETags.
public final class CalDAVClient: @unchecked Sendable {
    public let baseURL: URL
    private let authHeader: String
    /// Its delegate is a separate object, so the session does not keep the client alive; the client's deinit
    /// invalidates the session, which frees it when the calendar or contacts service is replaced.
    let session: URLSession
    public private(set) var homeURL: URL?

    public convenience init(baseURL: URL, username: String, password: String) {
        self.init(baseURL: baseURL, username: username, password: password, configuration: .ephemeral)
    }

    /// `configuration` is replaceable for tests (e.g. a stub URLProtocol); the CardDAV client shares this transport.
    /// `onInvalidated`: tests learn that the session was freed.
    init(baseURL: URL, username: String, password: String, configuration cfg: URLSessionConfiguration,
         onInvalidated: (@Sendable () -> Void)? = nil) {
        self.baseURL = baseURL
        self.authHeader = "Basic " + Data("\(username):\(password)".utf8).base64EncodedString()
        cfg.timeoutIntervalForRequest = 30
        session = URLSession(configuration: cfg, delegate: SessionDelegate(onInvalidated: onInvalidated), delegateQueue: nil)
    }

    deinit {
        session.finishTasksAndInvalidate()
    }

    private final class SessionDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        let onInvalidated: (@Sendable () -> Void)?
        init(onInvalidated: (@Sendable () -> Void)?) { self.onInvalidated = onInvalidated }

        // Redirects are followed manually (in `send`) so PROPFIND/REPORT keep their method and body.
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }

        func urlSession(_ session: URLSession, didBecomeInvalidWithError error: Error?) {
            onInvalidated?()
        }
    }

    // MARK: HTTP

    struct Response {
        var status: Int
        var data: Data
        var headers: [String: String]
        var url: URL
    }

    func send(_ method: String, _ url: URL, body: String? = nil, depth: String? = nil, headers: [String: String] = [:], redirects: Int = 5) async throws -> Response {
        guard CalDAVClient.mayAuthenticate(url, base: baseURL) else { throw CalDAVError.notAllowed(url.absoluteString) }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue(authHeader, forHTTPHeaderField: "Authorization")
        if let body {
            req.httpBody = Data(body.utf8)
            if req.value(forHTTPHeaderField: "Content-Type") == nil {
                req.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
            }
        }
        if let depth { req.setValue(depth, forHTTPHeaderField: "Depth") }
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw CalDAVError.http(0, url.absoluteString) }
        var h: [String: String] = [:]
        for (k, v) in http.allHeaderFields { h[String(describing: k).lowercased()] = String(describing: v) }
        if [301, 302, 303, 307, 308].contains(http.statusCode), redirects > 0, let loc = h["location"], let next = URL(string: loc, relativeTo: url)?.absoluteURL {
            return try await send(method, next, body: body, depth: depth, headers: headers, redirects: redirects - 1)
        }
        return Response(status: http.statusCode, data: data, headers: h, url: url)
    }

    /// The account's credentials go only to the configured server's origin (scheme, host, effective port), and only
    /// over https, unless that server is on the local network (localhost, a .local or dot-less name, an IP address).
    static func mayAuthenticate(_ url: URL, base: URL) -> Bool {
        func origin(_ u: URL) -> (String, String, Int?) {
            let scheme = u.scheme?.lowercased() ?? ""
            return (scheme, u.host?.lowercased() ?? "", u.port ?? ["https": 443, "http": 80][scheme])
        }
        let (scheme, host, port) = origin(url), b = origin(base)
        guard scheme == b.0, host == b.1, port == b.2, !host.isEmpty else { return false }
        let local = !host.contains(".") || host.hasSuffix(".local") || host.contains(":") || host.allSatisfy { $0.isNumber || $0 == "." }
        return scheme == "https" || (scheme == "http" && local)
    }

    struct PropResponse {
        var href: URL
        var props: [String: XMLTree.Node]
        var resourceTypes: Set<String>
    }

    /// Namespace prefixes for CalDAV property names (d:, c:, cs:, a:).
    static let calDAVNamespaces = #"xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav" xmlns:cs="http://calendarserver.org/ns/" xmlns:a="http://apple.com/ns/ical/""#

    func propfind(_ url: URL, depth: String, props: String, namespaces: String = CalDAVClient.calDAVNamespaces) async throws -> [PropResponse] {
        let body = """
        <?xml version="1.0" encoding="utf-8"?>
        <d:propfind \(namespaces)><d:prop>\(props)</d:prop></d:propfind>
        """
        let r = try await send("PROPFIND", url, body: body, depth: depth)
        guard r.status == 207 else { throw CalDAVError.http(r.status, url.absoluteString) }
        return parseMultistatus(r.data, base: r.url)
    }

    func parseMultistatus(_ data: Data, base: URL) -> [PropResponse] {
        guard let doc = XMLTree.parse(data) else { return [] }
        return doc.all("response").compactMap { resp in
            guard let hrefText = resp.first("href")?.text, let href = URL(string: hrefText, relativeTo: base)?.absoluteURL else { return nil }
            var props: [String: XMLTree.Node] = [:]
            var types = Set<String>()
            for ps in resp.children where ps.name == "propstat" {
                guard (ps.first("status")?.text ?? "200").contains(" 200") else { continue }
                guard let prop = ps.first("prop") else { continue }
                for p in prop.children {
                    props[p.name] = p
                    if p.name == "resourcetype" { types.formUnion(p.children.map(\.name)) }
                }
            }
            return PropResponse(href: href, props: props, resourceTypes: types)
        }
    }

    // MARK: Discovery

    /// Finds the calendar home: base → current-user-principal → calendar-home-set.
    public func discover() async throws -> URL {
        if let homeURL { return homeURL }
        let url = try await findHome(wellKnown: "caldav", homeSet: "c:calendar-home-set", namespaces: Self.calDAVNamespaces,
                                     alwaysTryWellKnown: false)
        homeURL = url
        return url
    }

    /// RFC 6764 discovery of a home collection (shared by CalDAV and CardDAV): the well-known URL on the base's host
    /// (only for a bare host unless `alwaysTryWellKnown`), else the base URL → current-user-principal → `homeSet`
    /// (a prefixed property name like "c:calendar-home-set", declared in `namespaces`).
    func findHome(wellKnown: String, homeSet: String, namespaces: String, alwaysTryWellKnown: Bool) async throws -> URL {
        let homeProp = homeSet.split(separator: ":").last.map(String.init) ?? homeSet
        var start = baseURL
        if alwaysTryWellKnown || baseURL.path.isEmpty || baseURL.path == "/" {
            // Try the well-known URL first, as RFC 6764 recommends.
            if let wk = URL(string: "/.well-known/\(wellKnown)", relativeTo: baseURL)?.absoluteURL,
               let r = try? await send("PROPFIND", wk, body: Self.principalBody, depth: "0"), r.status == 207 {
                start = r.url
            }
        }
        let principals = try await propfind(start, depth: "0", props: "<d:current-user-principal/><\(homeSet)/>", namespaces: namespaces)
        if let home = principals.first?.props[homeProp]?.first("href")?.text, let url = URL(string: home, relativeTo: start)?.absoluteURL {
            return url
        }
        guard let principalHref = principals.first?.props["current-user-principal"]?.first("href")?.text,
              let principal = URL(string: principalHref, relativeTo: start)?.absoluteURL else {
            throw CalDAVError.discoveryFailed("no current-user-principal at \(start.absoluteString)")
        }
        let p = try await propfind(principal, depth: "0", props: "<\(homeSet)/>", namespaces: namespaces)
        guard let home = p.first?.props[homeProp]?.first("href")?.text, let url = URL(string: home, relativeTo: principal)?.absoluteURL else {
            throw CalDAVError.discoveryFailed("no \(homeProp) for \(principal.absoluteString)")
        }
        return url
    }

    static let principalBody = """
    <?xml version="1.0" encoding="utf-8"?><d:propfind xmlns:d="DAV:"><d:prop><d:current-user-principal/></d:prop></d:propfind>
    """

    /// Calendars that can hold events.
    public func calendars() async throws -> [CalDAVCalendar] {
        let home = try await discover()
        let list = try await propfind(home, depth: "1", props: "<d:resourcetype/><d:displayname/><a:calendar-color/><cs:getctag/><c:supported-calendar-component-set/><d:current-user-privilege-set/>")
        return list.compactMap { r in
            guard r.resourceTypes.contains("calendar") else { return nil }
            // No component set means every kind of component (RFC 4791 §5.2.3).
            let comps = r.props["supported-calendar-component-set"].map { Set($0.children.compactMap { $0.attributes["name"]?.uppercased() }) } ?? []
            if !comps.isEmpty, !comps.contains("VEVENT") { return nil }
            let privileges = r.props["current-user-privilege-set"].map { Set($0.all("privilege").flatMap { $0.children.map(\.name) }) }
            let readOnly = privileges.map { !$0.contains("write") && !$0.contains("write-content") && !$0.contains("all") } ?? false
            let name = r.props["displayname"]?.text ?? ""
            return CalDAVCalendar(
                url: r.href.absoluteString,
                name: name.isEmpty ? r.href.lastPathComponent : name,
                color: r.props["calendar-color"]?.text.nilIfEmpty,
                ctag: r.props["getctag"]?.text.nilIfEmpty,
                isReadOnly: readOnly,
                supportsTasks: comps.isEmpty || comps.contains("VTODO")
            )
        }
    }

    /// Creates a calendar under the home collection, for events and tasks (as SOGo's default calendar).
    @discardableResult
    public func makeCalendar(name: String, color: String = "#2F6FED", components: [String] = ["VEVENT", "VTODO"]) async throws -> CalDAVCalendar {
        let home = try await discover()
        let url = home.appendingPathComponent(UUID().uuidString.lowercased(), isDirectory: true)
        let body = """
        <?xml version="1.0" encoding="utf-8"?>
        <c:mkcalendar xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav" xmlns:a="http://apple.com/ns/ical/"><d:set><d:prop>
        <d:displayname>\(HTMLText.escape(name))</d:displayname><a:calendar-color>\(color)</a:calendar-color>
        <c:supported-calendar-component-set>\(components.map { #"<c:comp name="\#($0)"/>"# }.joined())</c:supported-calendar-component-set>
        </d:prop></d:set></c:mkcalendar>
        """
        let r = try await send("MKCALENDAR", url, body: body)
        guard r.status == 201 || r.status == 200 else { throw CalDAVError.http(r.status, url.absoluteString) }
        return CalDAVCalendar(url: url.absoluteString, name: name, color: color, ctag: nil, isReadOnly: false, supportsTasks: components.contains("VTODO"))
    }

    /// Objects with events overlapping [from, to) (recurring masters included; expand locally).
    public func objects(in calendar: CalDAVCalendar, from: Date, to: Date) async throws -> [CalendarObject] {
        try await query(calendar, eventFilter: #"<c:time-range start="\#(ICalTime.formatUTC(from))" end="\#(ICalTime.formatUTC(to))"/>"#)
    }

    /// The object holding the event with this UID, found by the server (RFC 4791 §9.7.5), whatever its date.
    public func object(uid: String, in calendar: CalDAVCalendar) async throws -> CalendarObject? {
        let match = #"<c:prop-filter name="UID"><c:text-match collation="i;octet">\#(HTMLText.escape(uid))</c:text-match></c:prop-filter>"#
        // text-match is a substring match: keep only the exact UID.
        return try await query(calendar, eventFilter: match).first { $0.events.contains { $0.uid == uid } }
    }

    /// calendar-query REPORT for VEVENTs matching `eventFilter` (XML inside the VEVENT comp-filter).
    func query(_ calendar: CalDAVCalendar, eventFilter: String) async throws -> [CalendarObject] {
        try await report(calendar, component: "VEVENT", filter: eventFilter).map { href, etag, ics in
            var events = ICalendarReader.read(ics).events
            for i in events.indices {
                events[i].calendarURL = calendar.url
                events[i].objectURL = href
                events[i].etag = etag
            }
            return CalendarObject(url: href, etag: etag, ics: ics, events: events)
        }
    }

    /// calendar-query REPORT for objects with a `component` (VEVENT, VTODO) matching `filter` (XML inside its comp-filter).
    func report(_ calendar: CalDAVCalendar, component: String, filter: String) async throws -> [(href: String, etag: String?, ics: String)] {
        guard let url = URL(string: calendar.url) else { return [] }
        let body = """
        <?xml version="1.0" encoding="utf-8"?>
        <c:calendar-query xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav">
        <d:prop><d:getetag/><c:calendar-data/></d:prop>
        <c:filter><c:comp-filter name="VCALENDAR"><c:comp-filter name="\(component)">
        \(filter)
        </c:comp-filter></c:comp-filter></c:filter></c:calendar-query>
        """
        let r = try await send("REPORT", url, body: body, depth: "1")
        guard r.status == 207 else { throw CalDAVError.http(r.status, url.absoluteString) }
        return parseMultistatus(r.data, base: r.url).compactMap { resp in
            guard let ics = resp.props["calendar-data"]?.text, !ics.isEmpty else { return nil }
            return (resp.href.absoluteString, resp.props["getetag"]?.text, ics)
        }
    }

    /// The calendar's tasks that are not done, plus done ones with a due date in [from, to): two queries
    /// (due in the range; no COMPLETED date), filtered again here since servers differ in how they apply them.
    public func tasks(in calendar: CalDAVCalendar, from: Date, to: Date) async throws -> [CalendarTask] {
        let inRange = #"<c:time-range start="\#(ICalTime.formatUTC(from))" end="\#(ICalTime.formatUTC(to))"/>"#
        let notCompleted = #"<c:prop-filter name="COMPLETED"><c:is-not-defined/></c:prop-filter>"#
        var found: [String: (etag: String?, ics: String)] = [:]
        for filter in [inRange, notCompleted] {
            for o in try await report(calendar, component: "VTODO", filter: filter) { found[o.href] = (o.etag, o.ics) }
        }
        return found.flatMap { href, o in
            ICalendarReader.tasks(o.ics).map { t in
                var t = t
                t.calendarURL = calendar.url
                t.objectURL = href
                t.etag = o.etag
                return t
            }
        }
        .filter { !$0.isDone || ($0.due >= from && $0.due < to) }
        .sorted { ($0.due, $0.uid) < ($1.due, $1.uid) }
    }

    /// Reads one object (to update it without losing exceptions or alarms).
    public func object(at urlString: String) async throws -> CalendarObject {
        guard let url = URL(string: urlString) else { throw CalDAVError.http(0, urlString) }
        let r = try await send("GET", url)
        guard r.status == 200 else { throw CalDAVError.http(r.status, urlString) }
        let ics = String(decoding: r.data, as: UTF8.self)
        return CalendarObject(url: urlString, etag: r.headers["etag"], ics: ics, events: ICalendarReader.read(ics).events)
    }

    /// Creates (etag nil → If-None-Match) or updates (If-Match) a calendar object. Returns the new ETag if the server sent one.
    @discardableResult
    public func put(ics: String, uid: String, calendarURL: String, objectURL: String? = nil, etag: String? = nil) async throws -> (url: String, etag: String?) {
        let target: URL
        if let objectURL, let u = URL(string: objectURL) {
            target = u
        } else if let base = URL(string: calendarURL) {
            target = base.appendingPathComponent("\(uid.davResourceName).ics")
        } else {
            throw CalDAVError.http(0, calendarURL)
        }
        var headers = ["Content-Type": "text/calendar; charset=utf-8"]
        if let etag { headers["If-Match"] = etag } else if objectURL == nil { headers["If-None-Match"] = "*" }
        let r = try await send("PUT", target, body: ics, headers: headers)
        if r.status == 412 { throw CalDAVError.conflict }
        guard (200...299).contains(r.status) else { throw CalDAVError.http(r.status, target.absoluteString) }
        return (target.absoluteString, r.headers["etag"])
    }

    public func delete(objectURL: String, etag: String?) async throws {
        guard let url = URL(string: objectURL) else { return }
        var headers: [String: String] = [:]
        if let etag { headers["If-Match"] = etag }
        let r = try await send("DELETE", url, headers: headers)
        if r.status == 412 { throw CalDAVError.conflict }
        guard (200...299).contains(r.status) || r.status == 404 else { throw CalDAVError.http(r.status, objectURL) }
    }

    /// Deletes a whole calendar with its events (used to clean up test calendars).
    public func deleteCalendar(_ calendar: CalDAVCalendar) async throws {
        try await delete(objectURL: calendar.url, etag: nil)
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
    /// A UID as a DAV resource name (CalDAV .ics, CardDAV .vcf): "-_.@" and alphanumerics kept, the rest percent-encoded.
    var davResourceName: String { addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-_.@"))) ?? UUID().uuidString }
}
