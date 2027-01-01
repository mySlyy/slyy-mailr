import XCTest
@testable import SlyyMailKit

final class KnownProviderTests: XCTestCase {
    func testKnownProviders() {
        XCTAssertEqual(KnownProvider.detect(email: "anna@gmail.com")?.kind, .google)
        XCTAssertNil(KnownProvider.detect(email: "anna@yahoo.de"), "Yahoo is not supported specially")
        XCTAssertEqual(KnownProvider.detect(email: "anna@firma.de", mxHosts: ["aspmx.l.google.com."])?.kind, .google, "Google Workspace by MX")
        XCTAssertTrue(KnownProvider.isWorkspace("anna@firma.de"))
        XCTAssertFalse(KnownProvider.isWorkspace("anna@gmail.com"))
        var workspace = AccountSettings(email: "anna@firma.de", imap: KnownProvider.google.imap, smtp: KnownProvider.google.smtp)
        XCTAssertEqual(KnownProvider.forSettings(workspace)?.kind, .google, "a Workspace domain is known by its servers")
        XCTAssertTrue(workspace.serverSavesSent, "Gmail files sent mail itself")
        workspace.smtp.host = "mail.firma.de"
        XCTAssertFalse(workspace.serverSavesSent)
        XCTAssertNil(KnownProvider.detect(email: "anna@slyy.ai", mxHosts: ["mail.mc1.simplify-erp.de"]))
        let s = KnownProvider.google.settings(email: "anna@gmail.com")
        XCTAssertEqual(s.imap.host, "imap.gmail.com")
        XCTAssertEqual(s.caldavURL, "", "Google calendars need OAuth: the calendar stays off with an app password")
        XCTAssertTrue(KnownProvider.needsAppPassword("[ALERT] Application-specific password required: https://support.google.com/mail/accounts/answer/185833"))
        XCTAssertFalse(KnownProvider.needsAppPassword("Mailbox full"))
    }
}

/// A value that tests and fake servers share between threads; `value` is also changed in place under the lock.
final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) { stored = value }

    var value: Value {
        get { lock.withLock { stored } }
        _modify {
            lock.lock()
            defer { lock.unlock() }
            yield &stored
        }
    }
}

/// Polls until `condition` holds; fails after 5 s.
func waitUntil(_ what: String = "the condition", file: StaticString = #filePath, line: UInt = #line, _ condition: () async -> Bool) async throws {
    let deadline = Date().addingTimeInterval(5)
    while await !condition() {
        guard Date() < deadline else { return XCTFail("timed out waiting for \(what)", file: file, line: line) }
        try await Task.sleep(nanoseconds: 2_000_000)
    }
}

/// Fake connection plumbing: replies queue in `outbox`, read back in chunks (`nextChunk`); written bytes go to `handle` as lines.
class FakeLineStream: ByteStream, @unchecked Sendable {
    var readTimeout: TimeInterval = 5
    let lock = NSLock()
    var outbox: Data
    var inbox = Data()
    var closed = false

    init(greeting: String?) { outbox = greeting.map { Data(($0 + "\r\n").utf8) } ?? Data() }

    /// Takes up to `maxLength` queued bytes, nil if none.
    func take(_ maxLength: Int) -> Data? {
        guard !outbox.isEmpty else { return nil }
        let c = outbox.prefix(maxLength)
        outbox = Data(outbox.dropFirst(c.count))
        return Data(c)
    }

    /// What a read returns now: queued bytes first, then `closed` throws; nil waits.
    func nextChunk(_ maxLength: Int) throws -> Data? {
        if let c = take(maxLength) { return c }
        if closed { throw TransportError.closed }
        return nil
    }

    func pause() async throws { try await Task.sleep(nanoseconds: 2_000_000) }

    func read(maxLength: Int) async throws -> Data {
        let deadline = Date().addingTimeInterval(readTimeout)
        while Date() < deadline {
            if let chunk = try lock.withLock({ try nextChunk(maxLength) }) { return chunk }
            try await pause()
        }
        throw TransportError.timeout
    }

    func write(_ data: Data) async throws {
        try lock.withLock {
            if closed { throw TransportError.closed }
            feed(data)
        }
    }

    func feed(_ data: Data) {
        inbox.append(data)
        while let line = nextLine() { handle(line) }
    }

    /// The next complete line written (without CRLF), nil if none yet.
    func nextLine() -> String? {
        guard let nl = inbox.firstIndex(of: 0x0A) else { return nil }
        var line = String(decoding: inbox[inbox.startIndex..<nl], as: UTF8.self)
        if line.hasSuffix("\r") { line.removeLast() }
        inbox = Data(inbox[(nl + 1)...])
        return line
    }

    func handle(_ line: String) {}
    func send(_ lines: [String]) { for r in lines { outbox.append(Data((r + "\r\n").utf8)) } }
    func startTLS() async throws {}
    func close() { lock.withLock { closed = true } }
}

/// A command line a fake IMAP server got: its tag, the command in upper case (with `uid`, "UID FETCH" and the
/// like) and the rest; nil without a command or when the tag lacks `tagPrefix`.
func imapCommand(_ line: String, tagPrefix: String = "", uid: Bool = false) -> (tag: String, cmd: String, rest: String)? {
    let parts = line.split(separator: " ", maxSplits: 2).map(String.init)
    guard parts.count >= 2, parts[0].hasPrefix(tagPrefix) else { return nil }
    let cmd = parts[1].uppercased(), rest = parts.count > 2 ? parts[2] : ""
    let sub = uid && cmd == "UID" ? rest.split(separator: " ").first.map { " " + $0.uppercased() } : nil
    return (parts[0], cmd + (sub ?? ""), rest)
}

/// A fake IMAP server's answer to the usual commands: CAPABILITY (`caps`), SELECT (`exists` mails), BYE to LOGOUT, else OK.
func imapOK(_ tag: String, _ cmd: String, caps: String = "IMAP4rev1 LITERAL+ UIDPLUS MOVE", exists: Int = 1) -> [String] {
    switch cmd {
    case "CAPABILITY": return ["* CAPABILITY \(caps)", "\(tag) OK"]
    case "SELECT": return ["* \(exists) EXISTS", "* OK [UIDVALIDITY 1] ok", "\(tag) OK [READ-WRITE] selected"]
    case "LOGOUT": return ["* BYE", "\(tag) OK"]
    default: return ["\(tag) OK"]
    }
}

/// An in-memory server: every complete line the client writes goes to `handler`, whose replies the client reads.
final class ScriptedServer: FakeLineStream, @unchecked Sendable {
    private(set) var received: [String] = []
    let handler: (String) -> [String]

    init(greeting: String, handler: @escaping (String) -> [String]) {
        self.handler = handler
        super.init(greeting: greeting)
    }

    override func pause() async throws { try await Task.sleep(nanoseconds: 5_000_000) }

    override func handle(_ line: String) {
        received.append(line)
        send(handler(line))
    }

    /// Sends lines the handler held back (e.g. a delayed reply).
    func push(_ lines: [String]) { lock.withLock { send(lines) } }

    override func close() {}

    /// Fake SMTP server: accepts login, every RCPT (unless `rcpt`) and message (`endOfData` answers the n-th "."); `log` sees all.
    static func smtp(rcpt: @escaping () -> String = { "250 ok" }, endOfData: @escaping (Int) -> String = { _ in "250 queued" },
                     log: @escaping (String) -> Void = { _ in }) -> ScriptedServer {
        var inData = false, messages = 0
        return ScriptedServer(greeting: "220 smtp.test ready") { line in
            log(line)
            if inData {
                guard line == "." else { return [] }
                inData = false
                messages += 1
                return [endOfData(messages)]
            }
            switch line.split(separator: " ").first.map({ String($0).uppercased() }) ?? "" {
            case "EHLO": return ["250-smtp.test", "250 AUTH PLAIN"]
            case "AUTH": return ["235 ok"]
            case "RCPT": return [rcpt()]
            case "DATA": inData = true; return ["354 go ahead"]
            case "QUIT": return ["221 bye"]
            default: return ["250 ok"]
            }
        }
    }
}

/// A test case on fake connections: `Transport.factory` is reset after each test.
class TransportTestCase: XCTestCase {
    override func tearDown() { Transport.factory = nil }

    /// An empty message cache, removed after the test.
    func tempCache() -> MessageCache {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("slyy-cache-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return MessageCache(root: dir)
    }
}

/// XCTAssertEqual for values that are awaited (its autoclosures can't): `expectEqual(try await mail.inboxUnread(), 3)`.
func expectEqual<T: Equatable>(_ value: T, _ expected: T, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(value, expected, message, file: file, line: line)
}

/// XCTAssertTrue for an awaited condition.
func expect(_ condition: Bool, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertTrue(condition, message, file: file, line: line)
}

/// Awaits `body`, which must throw: its error, or nil after recording a failure with `message`.
@discardableResult
func assertThrows<T>(_ message: String = "expected an error", file: StaticString = #filePath, line: UInt = #line,
                     _ body: () async throws -> T) async -> Error? {
    do { _ = try await body() } catch { return error }
    XCTFail(message, file: file, line: line)
    return nil
}

/// Awaits `body`, which must fail with `expected`.
func assertFails<T, E: Error & Equatable>(_ expected: E, _ message: String = "", file: StaticString = #filePath, line: UInt = #line,
                                          _ body: () async throws -> T) async {
    let error = await assertThrows("expected \(expected)", file: file, line: line, body)
    XCTAssertEqual(error as? E, expected, message, file: file, line: line)
}

extension AccountSettings {
    /// An account on the fake servers "imap.test" (port 143) and "smtp.test" (`smtpPort`), all without TLS.
    static func test(_ email: String, name: String = "", smtpPort: Int = 25) -> AccountSettings {
        AccountSettings(email: email, displayName: name, imap: ServerEndpoint(host: "imap.test", port: 143, security: .plain),
                        smtp: ServerEndpoint(host: "smtp.test", port: smtpPort, security: .plain))
    }

    /// An account on `host` with the usual ports and TLS; no connection is made.
    static func tls(_ email: String, name: String = "", host: String = "mail.example.com", signature: String = "",
                    aliases: [SenderIdentity] = [], label: String? = nil, color: String? = nil, caldav: String = "") -> AccountSettings {
        var a = AccountSettings(email: email, displayName: name, imap: ServerEndpoint(host: host, port: 993, security: .tls),
                                smtp: ServerEndpoint(host: host, port: 587, security: .startTLS), caldavURL: caldav, signature: signature)
        (a.aliases, a.label, a.colorHex) = (aliases, label, color)
        return a
    }
}

extension MessageSummary {
    /// A listed message, `uid` seconds after 1970 unless `at` says otherwise.
    static func test(_ uid: UInt32, _ subject: String = "x", folder: String = "INBOX", flags: Set<String> = [], at: TimeInterval? = nil,
                     from: String = "X", id: String? = nil, reply: String? = nil) -> MessageSummary {
        MessageSummary(uid: uid, folder: folder, flags: flags, date: Date(timeIntervalSince1970: at ?? Double(uid)), size: 1,
                       from: [EmailAddress(name: from, address: "x@y.de")], subject: subject, messageID: id, inReplyTo: reply,
                       references: reply.map { [$0] })
    }
}

extension Calendar {
    /// The date at `h`:`min` of that day.
    func day(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0) -> Date {
        date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }
}

extension XCTestCase {
    /// Europe/Berlin: the zone the calendar tests are written in.
    var berlin: TimeZone { TimeZone(identifier: "Europe/Berlin")! }

    /// An iCalendar local time ("20261019T090000") in `tz`, Berlin by default.
    func date(_ s: String, _ tz: TimeZone? = nil) -> Date { ICalTime.parse(s, tzid: (tz ?? berlin).identifier)!.date }
}

final class XOAUTH2LoginTests: TransportTestCase {
    let good = XOAUTH2.initialResponse(user: "anna@example.com", accessToken: "GOOD")
    let endpoint = ServerEndpoint(host: "imap.test", port: 143, security: .plain)

    func testXOAUTH2InitialResponse() {
        XCTAssertEqual(XOAUTH2.initialResponse(user: "anna@example.com", accessToken: "tok"), "dXNlcj1hbm5hQGV4YW1wbGUuY29tAWF1dGg9QmVhcmVyIHRvawEB")
    }

    func imapServer() -> ScriptedServer {
        var authTag = ""
        return ScriptedServer(greeting: "* OK ready") { [good] line in
            if line.isEmpty { return ["\(authTag) NO [AUTHENTICATIONFAILED] Invalid credentials"] }
            guard case let (tag, cmd, _)? = imapCommand(line) else { return [] }
            guard cmd == "AUTHENTICATE" else { return imapOK(tag, cmd, caps: "IMAP4rev1 SASL-IR AUTH=XOAUTH2") }
            authTag = tag
            // Failure arrives as a base64 JSON challenge; the client must answer with an empty line.
            return line.hasSuffix(good) ? ["\(tag) OK authenticated"] : ["+ eyJzdGF0dXMiOiI0MDAifQ=="]
        }
    }

    func testIMAPLogsInWithXOAUTH2() async throws {
        let server = imapServer()
        Transport.factory = { _ in server }
        try await IMAPClient(endpoint: endpoint).connect(user: "anna@example.com", password: "GOOD", oauth: true)
        XCTAssertTrue(server.received.contains { $0.contains("AUTHENTICATE XOAUTH2 \(good)") })
        XCTAssertFalse(server.received.contains { $0.contains(" LOGIN ") }, "no password LOGIN for OAuth accounts")
    }

    func testIMAPBadTokenFailsInsteadOfHanging() async throws {
        let server = imapServer()
        Transport.factory = { _ in server }
        let c = IMAPClient(endpoint: endpoint)
        let e = await assertThrows { try await c.connect(user: "anna@example.com", password: "EXPIRED", oauth: true) }
        guard case IMAPError.authenticationFailed(let text)? = e else { return XCTFail("unexpected \(String(describing: e))") }
        XCTAssertTrue(text.contains("Invalid credentials"))
    }

    func testSMTPLogsInWithXOAUTH2() async throws {
        let good = self.good
        func makeServer() -> ScriptedServer {
            ScriptedServer(greeting: "220 smtp.test ready") { line in
                if line.hasPrefix("EHLO") { return ["250-smtp.test", "250 AUTH PLAIN LOGIN XOAUTH2"] }
                if line.hasPrefix("AUTH XOAUTH2") { return line.hasSuffix(good) ? ["235 2.7.0 Accepted"] : ["334 eyJzdGF0dXMiOiI0MDAifQ=="] }
                if line.isEmpty { return ["535 5.7.8 Authentication failed"] }
                if line == "QUIT" { return ["221 bye"] }
                return ["250 OK"]
            }
        }
        var server = makeServer()
        Transport.factory = { _ in server }
        let ok = SMTPClient(endpoint: ServerEndpoint(host: "smtp.test", port: 587, security: .plain))
        try await ok.connect(user: "anna@example.com", password: "GOOD", oauth: true)
        XCTAssertTrue(server.received.contains("AUTH XOAUTH2 \(good)"))
        server = makeServer() // a new connection gets a new greeting
        let bad = SMTPClient(endpoint: ServerEndpoint(host: "smtp.test", port: 587, security: .plain))
        let error = await assertThrows { try await bad.connect(user: "anna@example.com", password: "EXPIRED", oauth: true) }.map { "\($0)" } ?? ""
        XCTAssertTrue(error.contains("535"), error)
    }
}
