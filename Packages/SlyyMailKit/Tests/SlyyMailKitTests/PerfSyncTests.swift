import XCTest
@testable import SlyyMailKit
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A fake IMAP connection for watcher tests: `script` answers each command line; `close` in its answer drops the
/// connection once those lines are read. Counts the connections opened.
final class WatcherIMAPConnection: ByteStream, @unchecked Sendable {
    var readTimeout: TimeInterval = 5
    private let lock = NSLock()
    private var outbox = Data("* OK ready\r\n".utf8)
    private var inbox = Data()
    private var closeWhenDrained = false
    private var closed = false
    let script: (String) -> (lines: [String], close: Bool)

    init(script: @escaping (String) -> (lines: [String], close: Bool)) {
        self.script = script
    }

    func read(maxLength: Int) async throws -> Data {
        let deadline = Date().addingTimeInterval(readTimeout)
        while Date() < deadline {
            let chunk: Data? = try lock.withLock {
                if !outbox.isEmpty {
                    let c = outbox.prefix(maxLength)
                    outbox = Data(outbox.dropFirst(c.count))
                    return Data(c)
                }
                if closed || closeWhenDrained { closed = true; throw TransportError.closed }
                return nil
            }
            if let chunk { return chunk }
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        throw TransportError.timeout
    }

    func write(_ data: Data) async throws {
        try lock.withLock {
            if closed { throw TransportError.closed }
            inbox.append(data)
            while let nl = inbox.firstIndex(of: 0x0A) {
                var line = String(decoding: inbox[inbox.startIndex..<nl], as: UTF8.self)
                if line.hasSuffix("\r") { line.removeLast() }
                inbox = Data(inbox[(nl + 1)...])
                let r = script(line)
                for l in r.lines { outbox.append(Data((l + "\r\n").utf8)) }
                if r.close { closeWhenDrained = true }
            }
        }
    }

    func startTLS() async throws {}
    func close() { lock.withLock { closed = true } }
}

/// Finding 2: IDLE tells new/removed mail (EXISTS, EXPUNGE) from flag changes (FETCH), so a flag change, e.g. the
/// echo of the app's own STORE, needs no full resync.
final class IdleClassificationTests: XCTestCase {
    override func tearDown() { Transport.factory = nil }

    final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var _idleTag: String?
        var idleTag: String? {
            get { lock.withLock { _idleTag } }
            set { lock.withLock { _idleTag = newValue } }
        }
    }

    func client(capabilities: String = "IMAP4rev1 IDLE", noop: [String] = []) async throws -> (IMAPClient, ScriptedServer, State) {
        let state = State()
        let server = ScriptedServer(greeting: "* OK ready") { line in
            if line == "DONE", let tag = state.idleTag {
                state.idleTag = nil
                return ["\(tag) OK Idle completed"]
            }
            let p = line.split(separator: " ", maxSplits: 2).map(String.init)
            guard p.count >= 2 else { return [] }
            switch p[1].uppercased() {
            case "CAPABILITY": return ["* CAPABILITY \(capabilities)", "\(p[0]) OK"]
            case "SELECT": return ["* 3 EXISTS", "* OK [UIDVALIDITY 7] ok", "\(p[0]) OK [READ-WRITE] selected"]
            case "IDLE":
                state.idleTag = p[0]
                return ["+ idling"]
            case "NOOP": return noop + ["\(p[0]) OK"]
            default: return ["\(p[0]) OK"]
            }
        }
        Transport.factory = { _ in server }
        let c = IMAPClient(endpoint: ServerEndpoint(host: "imap.test", port: 143, security: .plain))
        try await c.connect(user: "r2@example.com", password: "secret")
        return (c, server, state)
    }

    func idle(pushing lines: [String]) async throws -> IdleResult {
        let (c, server, state) = try await client()
        let idling = Task { try await c.idle(folder: "INBOX", timeout: 30) }
        let deadline = Date().addingTimeInterval(5)
        while state.idleTag == nil, Date() < deadline { try await Task.sleep(nanoseconds: 2_000_000) }
        server.push(lines)
        let r = try await idling.value
        await c.logout()
        return r
    }

    func testFlagChangeIsNotNewMail() async throws {
        let r = try await idle(pushing: [#"* 2 FETCH (FLAGS (\Seen))"#])
        XCTAssertEqual(r, .flagsChanged)
    }

    func testNewMailIsAMessageChange() async throws {
        let r1 = try await idle(pushing: ["* 4 EXISTS"])
        XCTAssertEqual(r1, .changed)
        let r2 = try await idle(pushing: ["* 2 EXPUNGE"])
        XCTAssertEqual(r2, .changed)
    }

    /// A flag change and new mail in one burst: the stronger one counts, also when it comes after DONE was sent.
    func testFlagChangeFollowedByNewMailIsAMessageChange() async throws {
        let r = try await idle(pushing: [#"* 2 FETCH (FLAGS (\Seen))"#, "* 4 EXISTS"])
        XCTAssertEqual(r, .changed)
    }

    /// Without IDLE the client polls with NOOP; the same classification applies.
    func testPollingClassifiesFlagChanges() async throws {
        let (c, _, _) = try await client(capabilities: "IMAP4rev1", noop: [#"* 2 FETCH (FLAGS (\Seen))"#])
        let r = try await c.idle(folder: "INBOX", timeout: 0.01)
        XCTAssertEqual(r, .flagsChanged)
        await c.logout()
    }

    /// The watcher reports which kind of change it saw.
    func testWatcherReportsKindOfChange() async throws {
        let idles = ConnectionLedger()
        Transport.factory = { _ in
            WatcherIMAPConnection { line in
                let p = line.split(separator: " ", maxSplits: 2).map(String.init)
                if line == "DONE" { return ([], false) }
                guard p.count >= 2 else { return ([], false) }
                switch p[1].uppercased() {
                case "CAPABILITY": return (["* CAPABILITY IMAP4rev1 IDLE", "\(p[0]) OK"], false)
                case "SELECT": return (["* 3 EXISTS", "\(p[0]) OK selected"], false)
                case "IDLE":
                    idles.didSelect()
                    // The tagged OK is sent with the change: the client reads it after its DONE.
                    switch idles.selects {
                    case 1: return (["+ idling", "* 4 EXISTS", "\(p[0]) OK done"], false)
                    case 2: return (["+ idling", #"* 1 FETCH (FLAGS (\Seen))"#, "\(p[0]) OK done"], false)
                    default: return (["+ idling"], false)
                    }
                default: return (["\(p[0]) OK"], false)
                }
            }
        }
        let changes = LockedLines()
        let watcher = MailWatcher(account: AccountSettings(email: "r2@example.com",
                                                           imap: ServerEndpoint(host: "imap.test", port: 143, security: .plain),
                                                           smtp: ServerEndpoint(host: "smtp.test", port: 25, security: .plain)),
                                  password: "secret")
        await watcher.start(onChange: { changes.append("\($0)") })
        let deadline = Date().addingTimeInterval(5)
        while changes.lines.count < 2, Date() < deadline { try await Task.sleep(nanoseconds: 5_000_000) }
        await watcher.stop()
        XCTAssertEqual(changes.lines, ["messages", "flags"])
    }
}

/// Finding 4: the watcher's reconnect backoff starts over only once the folder is really watched (IDLE accepted),
/// not right after login: a server that logs in but refuses IDLE must not be hit every 2 s forever.
final class WatcherBackoffTests: XCTestCase {
    override func tearDown() { Transport.factory = nil }

    let account = AccountSettings(email: "r4@example.com",
                                  imap: ServerEndpoint(host: "imap.test", port: 143, security: .plain),
                                  smtp: ServerEndpoint(host: "smtp.test", port: 25, security: .plain))

    func connections(within seconds: TimeInterval, unit: UInt64, idle: @escaping (String) -> (lines: [String], close: Bool)) async throws -> Int {
        let ledger = ConnectionLedger()
        Transport.factory = { _ in
            ledger.didOpen()
            return WatcherIMAPConnection { line in
                let p = line.split(separator: " ", maxSplits: 2).map(String.init)
                guard p.count >= 2 else { return ([], false) }
                switch p[1].uppercased() {
                case "CAPABILITY": return (["* CAPABILITY IMAP4rev1 IDLE", "\(p[0]) OK"], false)
                case "SELECT": return (["* 3 EXISTS", "\(p[0]) OK selected"], false)
                case "IDLE": return idle(p[0])
                default: return (["\(p[0]) OK"], false)
                }
            }
        }
        let watcher = MailWatcher(account: account, password: "secret")
        await watcher.setBackoffUnit(unit)
        await watcher.start(onChange: { _ in })
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        await watcher.stop()
        return ledger.opened
    }

    func testRefusedIdleBacksOff() async throws {
        // 5 ms per step: 10, 20, 40, 80, 160, 320, 640 ms → about 7 connections in 1.2 s (was one every 10 ms).
        let n = try await connections(within: 1.2, unit: 5_000_000) { tag in (["\(tag) NO IDLE not allowed"], false) }
        XCTAssertGreaterThanOrEqual(n, 3, "it keeps retrying")
        XCTAssertLessThanOrEqual(n, 10, "the delay grows although each login succeeds")
    }

    func testAcceptedIdleResetsBackoff() async throws {
        // IDLE accepted, then the connection drops: reconnect after 2 steps (100 ms) every time, not 200, 400, 800 ms.
        let n = try await connections(within: 1.6, unit: 50_000_000) { _ in (["+ idling"], true) }
        XCTAssertGreaterThanOrEqual(n, 6, "a watcher that idled reconnects soon after each drop")
    }
}

/// Finding 2: bursts of IDLE changes become one sync at a time.
final class ChangeCoalescerTests: XCTestCase {
    final class Runs: @unchecked Sendable {
        private let lock = NSLock()
        private var _list: [(MailChange, Date)] = []
        var list: [(MailChange, Date)] { lock.withLock { _list } }
        var kinds: [MailChange] { list.map(\.0) }
        func add(_ c: MailChange) { lock.withLock { _list.append((c, Date())) } }
    }

    func wait(_ runs: Runs, for count: Int) async throws {
        let deadline = Date().addingTimeInterval(5)
        while runs.list.count < count, Date() < deadline { try await Task.sleep(nanoseconds: 5_000_000) }
    }

    func testFirstChangeSyncsAtOnce() async throws {
        let runs = Runs()
        let c = ChangeCoalescer(interval: 10) { runs.add($0) }
        let start = Date()
        await c.submit(.messages)
        try await wait(runs, for: 1)
        XCTAssertEqual(runs.kinds, [.messages])
        XCTAssertLessThan(runs.list[0].1.timeIntervalSince(start), 1, "new mail shows at once")
    }

    func testBurstDuringSyncRunsOnceMoreAfterInterval() async throws {
        let runs = Runs()
        let gate = ConnectionLedger()
        let c = ChangeCoalescer(interval: 0.3) { change in
            runs.add(change)
            // The first sync takes a while; the burst arrives meanwhile.
            if gate.opened == 0 { gate.didOpen(); try? await Task.sleep(nanoseconds: 100_000_000) }
        }
        await c.submit(.flags)
        try await wait(runs, for: 1)
        for _ in 0..<20 { await c.submit(.flags) }
        await c.submit(.messages)
        await c.submit(.flags)
        try await wait(runs, for: 2)
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(runs.kinds, [.flags, .messages], "22 changes: one more sync, as a message change")
        let gap = runs.list[1].1.timeIntervalSince(runs.list[0].1)
        XCTAssertGreaterThanOrEqual(gap, 0.29, "no sooner than the interval after the previous sync")
    }

    func testQuietSpellSyncsAgainWithoutDelay() async throws {
        let runs = Runs()
        let c = ChangeCoalescer(interval: 0.1) { runs.add($0) }
        await c.submit(.messages)
        try await wait(runs, for: 1)
        try await Task.sleep(nanoseconds: 200_000_000)
        let start = Date()
        await c.submit(.flags)
        try await wait(runs, for: 2)
        XCTAssertEqual(runs.kinds, [.messages, .flags])
        XCTAssertLessThan(runs.list[1].1.timeIntervalSince(start), 0.08)
    }
}

/// Finding 9: the read buffer gives back the capacity of a big message once it is consumed.
final class BufferShrinkTests: XCTestCase {
    func testBufferShrinksAfterBigLiteral() async throws {
        let big = 3 * 1024 * 1024
        let server = ScriptedServer(greeting: "* 1 FETCH (BODY[] {\(big)}") { _ in [] }
        let stream = BufferedStream(server)
        _ = try await stream.readLine()
        server.push([String(repeating: "x", count: big) + ")", "* OK small"])
        var body: [UInt8] = []
        try await stream.readExactly(big, appendingTo: &body)
        XCTAssertEqual(body.count, big)
        _ = try await stream.readLine() // ")"
        let line = try await stream.readLine()
        XCTAssertEqual(String(decoding: line, as: UTF8.self), "* OK small")
        XCTAssertLessThanOrEqual(stream.bufferCapacity, BufferedStream.keptCapacity, "the big message's buffer is released")
    }

    func testSmallBufferKeepsItsCapacity() async throws {
        let server = ScriptedServer(greeting: "* OK one") { _ in [] }
        let stream = BufferedStream(server)
        _ = try await stream.readLine()
        let kept = stream.bufferCapacity
        server.push(["* OK two"])
        _ = try await stream.readLine()
        XCTAssertGreaterThan(kept, 0)
        XCTAssertGreaterThanOrEqual(stream.bufferCapacity, kept, "small buffers are reused")
    }
}

/// Finding 5: a CalDAV client (and so the calendar and contacts services) can be freed: the URLSession does not
/// keep it alive through its delegate, and releasing the client invalidates the session.
final class CalDAVSessionTests: XCTestCase {
    func testReleasedClientInvalidatesItsSession() async throws {
        let invalidated = LockedLines()
        weak var weakClient: CalDAVClient?
        do {
            let c = CalDAVClient(baseURL: URL(string: "https://dav.test/")!, username: "r5", password: "secret",
                                 configuration: .ephemeral, onInvalidated: { invalidated.append("x") })
            weakClient = c
        }
        XCTAssertNil(weakClient, "no retain cycle through the session delegate")
        let deadline = Date().addingTimeInterval(5)
        while invalidated.lines.isEmpty, Date() < deadline { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(invalidated.lines.count, 1, "the session is closed with its client")
    }

    func testServicesAreReleased() {
        var account = AccountSettings(email: "r5@example.com",
                                      imap: ServerEndpoint(host: "imap.test", port: 143, security: .plain),
                                      smtp: ServerEndpoint(host: "smtp.test", port: 25, security: .plain))
        account.caldavURL = "https://dav.test/"
        weak var weakCalendar: CalendarService?
        weak var weakContacts: ContactsService?
        do {
            let calendar = CalendarService(account: account, password: "secret", mail: MailService(account: account, password: "secret"))
            let contacts = ContactsService(account: account, password: "secret")
            weakCalendar = calendar
            weakContacts = contacts
        }
        XCTAssertNil(weakCalendar)
        XCTAssertNil(weakContacts)
    }
}
