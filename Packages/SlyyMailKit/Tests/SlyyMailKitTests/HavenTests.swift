import XCTest
@testable import SlyyMailKit
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// A scripted stand-in for Slyy Haven on a real Unix socket: one connection, newline-delimited JSON-RPC.
final class FakeHaven: @unchecked Sendable {
    let path: String
    private var listenFD: Int32 = -1
    private let lock = NSLock()
    private var _requests: [JSONValue] = []
    /// Answers one request with any number of messages (responses and notifications).
    var handler: (JSONValue) -> [JSONValue] = { _ in [] }

    var requests: [JSONValue] { lock.lock(); defer { lock.unlock() }; return _requests }
    func methods() -> [String] { requests.compactMap { $0["method"]?.string } }

    init() throws {
        path = NSTemporaryDirectory() + "haven-\(UUID().uuidString.prefix(8)).sock"
        unlink(path)
        #if canImport(Darwin)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        #else
        let fd = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
        #endif
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.copyBytes(from: path.utf8)
            raw[path.utf8.count] = 0
        }
        let rc = withUnsafePointer(to: &addr) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard rc == 0, listen(fd, 4) == 0 else { throw TransportError.connectionFailed("bind failed") }
        listenFD = fd
        Thread.detachNewThread { [self] in serve() }
    }

    private var client: Int32 = -1, stopped = false
    /// Accepted connections (a reconnect is the second).
    private(set) var connections = 0

    /// Closes the app's connection, as a restarting Haven would.
    func drop() { lock.lock(); let c = client; lock.unlock(); shutdown(c, Int32(SHUT_RDWR)) }

    private func serve() {
        while true {
            let c = accept(listenFD, nil, nil)
            guard c >= 0 else { return }
            lock.lock(); let done = stopped; if !done { client = c; connections += 1 }; lock.unlock()
            if done { close(c); close(listenFD); return }
            serve(c)
        }
    }

    private func serve(_ c: Int32) {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 65536)
        while true {
            #if canImport(Darwin)
            let n = Darwin.read(c, &chunk, chunk.count)
            #else
            let n = Glibc.read(c, &chunk, chunk.count)
            #endif
            if n <= 0 { break }
            buffer.append(contentsOf: chunk[0..<n])
            while let nl = buffer.firstIndex(of: 0x0A) {
                let line = buffer[buffer.startIndex..<nl]
                buffer = Data(buffer[(nl + 1)...])
                guard let msg = try? JSONDecoder().decode(JSONValue.self, from: line) else { continue }
                lock.lock(); _requests.append(msg); lock.unlock()
                var out = handler(msg)
                // grants/request and link/status the test does not answer: granted, connected.
                if let m = msg["method"]?.string, ["grants/request", "link/status"].contains(m), !out.contains(where: { $0["id"] == msg["id"] && $0["method"] == nil }) {
                    out.insert(Self.result(msg, m == "link/status" ? ["state": "connected"] : ["status": "granted"]), at: 0)
                }
                for out in out {
                    let bytes = [UInt8]((out.jsonText + "\n").utf8)
                    _ = bytes.withUnsafeBufferPointer { send(c, $0.baseAddress, $0.count, 0) }
                }
            }
        }
        close(c)
    }

    /// Sends a message to the app on its own (a notification or request).
    func push(_ msg: JSONValue) {
        lock.lock(); let c = client; lock.unlock()
        let bytes = [UInt8]((msg.jsonText + "\n").utf8)
        _ = bytes.withUnsafeBufferPointer { send(c, $0.baseAddress, $0.count, 0) }
    }

    /// Wakes the blocked accept(), so the serving thread closes the listening socket itself: closed here, that thread
    /// stayed in accept() on a number the next test's socket reused, and answered that test with this one's handler.
    func stop() {
        lock.lock(); stopped = true; lock.unlock()
        (try? UnixSocketStream.connect(path: path))?.close()
        unlink(path)
    }

    static func result(_ req: JSONValue, _ r: JSONValue) -> JSONValue {
        ["jsonrpc": "2.0", "id": req["id"] ?? .null, "result": r]
    }

    static func event(_ run: String, _ kind: String, _ fields: [String: JSONValue] = [:]) -> JSONValue {
        var p = fields
        p["run_id"] = .string(run)
        p["kind"] = .string(kind)
        return ["jsonrpc": "2.0", "method": "assist/event", "params": .object(p)]
    }

    /// A request from Haven to the app.
    static func request(_ id: String, _ method: String, _ params: JSONValue) -> JSONValue {
        ["jsonrpc": "2.0", "id": .string(id), "method": .string(method), "params": params]
    }
}

final class HavenTests: XCTestCase {
    func testNotInstalledWhenNothingListens() async {
        do {
            _ = try await HavenClient.connect(path: NSTemporaryDirectory() + "no-haven-here.sock", app: "Slyy Mailr", version: "0")
            XCTFail("expected notInstalled")
        } catch {
            XCTAssertEqual(error as? HavenClient.Failure, .notInstalled)
        }
    }

    func testHandshakeChecksProtocolMajor() async throws {
        let fake = try FakeHaven()
        defer { fake.stop() }
        fake.handler = { req in [FakeHaven.result(req, ["protocol": "haven.v2"])] }
        do {
            _ = try await HavenClient.connect(path: fake.path, app: "Slyy Mailr", version: "0.3.0")
            XCTFail("expected protocol mismatch")
        } catch {
            XCTAssertEqual(error as? HavenClient.Failure, .protocolMismatch("haven.v2"))
        }
        let first = fake.requests.first
        XCTAssertEqual(first?["method"]?.string, "haven/initialize")
        XCTAssertEqual(first?["params"]?["protocol"]?.string, "haven.v1.1")
        XCTAssertEqual(first?["params"]?["app"]?["name"]?.string, "Slyy Mailr")
        XCTAssertEqual(first?["params"]?["capabilities"]?["app_tools"], .bool(true))
    }

    func testErrorsMapToHavenCodes() async throws {
        let fake = try FakeHaven()
        defer { fake.stop() }
        fake.handler = { req in
            if req["method"]?.string == "haven/initialize" { return [FakeHaven.result(req, ["protocol": "haven.v1"])] }
            return [["jsonrpc": "2.0", "id": req["id"]!, "error": ["code": -32004, "message": "FORBIDDEN"]]]
        }
        let client = try await HavenClient.connect(path: fake.path, app: "Slyy Mailr", version: "0.3.0")
        do {
            _ = try await client.confirm(runID: "r", proposalID: "p")
            XCTFail("expected forbidden")
        } catch {
            XCTAssertEqual(error as? HavenClient.Failure, .bug(-32004, "FORBIDDEN"))
        }
        await client.close()
    }

    struct FakeMailbox: MailboxAccess {
        let mails: [MessageSummary]
        func searchAll(_ query: String, limit: Int) async throws -> [MessageSummary] {
            mails.filter { $0.subject.localizedCaseInsensitiveContains(query) || ($0.from.first?.address ?? "").contains(query.lowercased()) }
        }
        func plainText(of message: MessageSummary) async throws -> String { "Montage: 2 Tage, 2.480 € netto." }
    }

    static func mail(_ uid: UInt32, _ subject: String, _ day: Double) -> MessageSummary {
        MessageSummary(uid: uid, folder: "INBOX", flags: [], date: Date(timeIntervalSince1970: day * 86400), size: 1, from: [EmailAddress(name: "Jürgen Schott", address: "j.schott@schott-haustechnik.de")], to: [], cc: [], subject: subject, messageID: "<\(uid)@x>", hasAttachments: false, isInvite: false)
    }

    /// "What did we agree with Schott?": Pi-Host runs the loop; Haven asks Mailr to search and read mail
    /// (`app_tools/call`), Mailr answers with its local tools, and the run streams text, proposals and `done`.
    /// Only a confirmed action writes (`assist/confirm`).
    func testAssistRunAnswersAppToolCallsAndStreamsEvents() async throws {
        let fake = try FakeHaven()
        defer { fake.stop() }
        fake.handler = { msg in
            switch (msg["method"]?.string, msg["id"]?.string) {
            case ("haven/initialize", _):
                return [FakeHaven.result(msg, ["protocol": "haven.v1.1"])]
            case ("assist/run", _):
                // An event and a tool call before the response: the client must keep them until the run is registered.
                return [FakeHaven.event("r1", "step", ["text": "odoo · search partner"]),
                        FakeHaven.request("t1", "app_tools/call", ["run_id": "r1", "name": .string(MailAssistant.searchTool), "arguments": ["query": "Schott"]]),
                        FakeHaven.result(msg, ["run_id": "r1"])]
            case (nil, "t1"):
                return [FakeHaven.request("t2", "app_tools/call", ["run_id": "r1", "name": .string(MailAssistant.readTool), "arguments": ["ref": 2]])]
            case (nil, "t2"):
                return [FakeHaven.request("t3", "app_tools/call", ["run_id": "r1", "name": "mailr__send_mail", "arguments": [:]])]
            case (nil, "t3"):
                return [FakeHaven.event("r1", "text", ["text": "Montage kostet 2.480 € [2]."]),
                        FakeHaven.event("r1", "proposal", ["proposal": ["type": "draft", "body": "Guten Tag Herr Schott,\n\ndas Angebot folgt.", "subject": "Re: Angebot"]]),
                        FakeHaven.event("r1", "proposal", ["proposal": ["type": "event", "title": "Abstimmung Schott", "start": "2026-12-01T10:00:00+01:00", "attendees": ["Jürgen Schott <j.schott@schott-haustechnik.de>"], "video": true]]),
                        FakeHaven.event("r1", "proposal", ["proposal": ["type": "action", "proposal_id": "p1", "title": "Task in Odoo", "detail": "Montage ergänzen", "tool": "odoo__create_task", "arguments": ["name": "Montage ergänzen"]]]),
                        FakeHaven.event("r1", "future_kind"),
                        FakeHaven.event("r1", "done")]
            case ("assist/confirm", _):
                return [FakeHaven.result(msg, ["text": "Task 4711 created"])]
            default:
                return msg["method"] == nil ? [] : [FakeHaven.result(msg, [:])]
            }
        }
        let box = FakeMailbox(mails: [Self.mail(1, "Re: Angebot Schott", 20), Self.mail(2, "Montagepreise Schott", 10)])
        let client = try await HavenClient.connect(path: fake.path, app: "Slyy Mailr", version: "0.13.0")
        let assistant = MailAssistant(client: client, mailbox: box)
        var events: [AssistantEvent] = []
        for try await e in assistant.run("What did we agree with Schott?", context: .mailbox(question: "What did we agree with Schott?", me: "anna@slyy.ai")) {
            events.append(e)
        }
        XCTAssertTrue(events.contains(.step("odoo · search partner")), "an event sent before the assist/run response is kept")
        let sources = events.compactMap { if case .source(let n, let s) = $0 { return "\(n):\(s.uid)" } else { return nil } }
        XCTAssertEqual(sources, ["1:1", "2:2"])
        XCTAssertTrue(events.contains(.usingTool(MailAssistant.searchTool)))
        XCTAssertTrue(events.contains(.step("mail · searched “Schott”, 2 hits")))
        XCTAssertTrue(events.contains(.step("mail · read [2] Montagepreise Schott")))
        XCTAssertTrue(events.contains(.text("Montage kostet 2.480 € [2].")))
        XCTAssertEqual(events.compactMap { if case .proposal(.draft(let d)) = $0 { return d.subject } else { return nil } }, ["Re: Angebot"])
        let meeting = events.compactMap { if case .proposal(.event(let e)) = $0 { return e } else { return nil } }.first
        XCTAssertEqual(meeting?.attendees.first?.address, "j.schott@schott-haustechnik.de")
        XCTAssertEqual(meeting?.end.timeIntervalSince(meeting!.start), 3600)
        let action = try XCTUnwrap(events.compactMap { if case .proposal(.action(let a)) = $0 { return a } else { return nil } }.first)
        XCTAssertEqual(action.source, "odoo")
        XCTAssertEqual(events.last, .done)

        // What Mailr sent: the run, with its tools in haven.v1 shape, and the answers to Haven's tool calls.
        let run = try XCTUnwrap(fake.requests.first { $0["method"]?.string == "assist/run" }?["params"])
        XCTAssertEqual(run["agent"]?.string, "mailr")
        XCTAssertEqual(run["context"]?["kind"]?.string, "mailbox")
        XCTAssertEqual(run["tools"]?.array?.compactMap { $0["name"]?.string }, [MailAssistant.searchTool, MailAssistant.readTool])
        XCTAssertNotNil(run["tools"]?.array?.first?["input_schema"])
        func answer(_ id: String) -> JSONValue? { fake.requests.first { $0["id"]?.string == id && $0["method"] == nil } }
        XCTAssertTrue(answer("t1")?["result"]?["content"]?.array?.first?["text"]?.string?.contains("[2]") == true)
        XCTAssertTrue(answer("t2")?["result"]?["content"]?.array?.first?["text"]?.string?.contains("2.480") == true, "the read mail's text goes back to the agent")
        XCTAssertEqual(answer("t3")?["result"]?["is_error"], true, "Mailr offers no other tools")
        // Contract shapes (haven.v1.1 AssistRunParams, AppTool, AppToolsCallResult).
        XCTAssertTrue(run["tools"]?.array?.allSatisfy { $0["name"]?.string?.hasPrefix("mailr__") == true && $0["description"]?.string != nil } == true, "tool names are <agent>__*")
        for id in ["t1", "t2", "t3"] {
            XCTAssertEqual(answer(id)?["result"]?["content"]?.array?.first?["type"], "text")
            XCTAssertNil(answer(id)?["error"], "a failing tool is an is_error result, not a JSON-RPC error")
        }
        XCTAssertEqual(fake.methods().prefix(3), ["haven/initialize", "link/status", "grants/request"])
        XCTAssertEqual(fake.requests.first { $0["method"]?.string == "grants/request" }?["params"], ["agent": true], "G1: the agent grant before assist/run")
        XCTAssertFalse(fake.methods().contains("assist/confirm"), "nothing is written before the user confirms")

        // The user confirms: now (and only now) the write runs.
        let out = try await assistant.perform(action)
        XCTAssertEqual(out, "Task 4711 created")
        let confirm = fake.requests.last { $0["method"]?.string == "assist/confirm" }?["params"]
        XCTAssertEqual(confirm, ["run_id": "r1", "proposal_id": "p1"])
        await client.close()
    }

    /// Haven (or the DART behind it) without `assist/run`: the run fails with `.notAvailable`, which the app shows
    /// as "not available yet"; Haven's other requests to Mailr get "method not found".
    func testAssistRunNotAvailable() async throws {
        let fake = try FakeHaven()
        defer { fake.stop() }
        fake.handler = { msg in
            switch msg["method"]?.string {
            case "haven/initialize":
                return [FakeHaven.result(msg, ["protocol": "haven.v1"]), FakeHaven.request("x1", "chat/whatever", [:])]
            case "assist/run":
                return [["jsonrpc": "2.0", "id": msg["id"]!, "error": ["code": -32601, "message": "Method not found"]]]
            default: return []
            }
        }
        let client = try await HavenClient.connect(path: fake.path, app: "Slyy Mailr", version: "0.13.0")
        do {
            for try await _ in MailAssistant(client: client).run("x", context: .composing(to: "", cc: "", subject: "", body: "", quoted: "", from: "a@b.de")) {}
            XCTFail("expected notAvailable")
        } catch {
            XCTAssertEqual(error as? HavenClient.Failure, .notAvailable)
        }
        let unknown = fake.requests.first { $0["id"]?.string == "x1" && $0["method"] == nil }
        XCTAssertEqual(unknown?["error"]?["code"]?.number, -32601)
        await client.close()
    }

    func testCancellingStopsTheRun() async throws {
        let fake = try FakeHaven()
        defer { fake.stop() }
        fake.handler = { req in
            switch req["method"]?.string {
            case "haven/initialize": return [FakeHaven.result(req, ["protocol": "haven.v1"])]
            case "assist/run": return [FakeHaven.result(req, ["run_id": "long"]), FakeHaven.event("long", "text", ["text": "Hallo"])]
            default: return req["method"] == nil ? [] : [FakeHaven.result(req, [:])]
            }
        }
        let client = try await HavenClient.connect(path: fake.path, app: "Slyy Mailr", version: "0.3.0")
        let assistant = MailAssistant(client: client)
        for try await e in assistant.run("x", context: .composing(to: "", cc: "", subject: "", body: "", quoted: "", from: "a@b.de")) {
            if case .text = e { break } // the user pressed Stop
        }
        for _ in 0..<50 where !fake.methods().contains("assist/cancel") { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertTrue(fake.methods().contains("assist/cancel"), "Stop must cancel at Haven, so the provider stops billing")
        XCTAssertEqual(fake.requests.last { $0["method"]?.string == "assist/cancel" }?["params"]?["run_id"]?.string, "long")
        await client.close()
    }

    /// Messages for runs that are over (late events after `done`) or never claimed are not kept for the
    /// connection's lifetime: a closed run's are dropped (its tool calls get an error), unknown runs are capped.
    func testEarlyMessagesOfClosedAndUnknownRunsAreDropped() async throws {
        let fake = try FakeHaven()
        defer { fake.stop() }
        fake.handler = { req in
            switch req["method"]?.string {
            case "haven/initialize": return [FakeHaven.result(req, ["protocol": "haven.v1"])]
            case "assist/run": return [FakeHaven.result(req, ["run_id": "r1"]), FakeHaven.event("r1", "done")]
            case "assist/confirm":
                // Late messages of the finished run and of many runs nobody started, then the answer.
                var out = [FakeHaven.event("r1", "text", ["text": "late"]),
                           FakeHaven.request("late-call", "app_tools/call", ["run_id": "r1", "name": "x", "arguments": [:]])]
                out += (0..<40).map { FakeHaven.event("ghost\($0)", "text", ["text": "boo"]) }
                return out + [FakeHaven.result(req, [:])]
            default: return req["method"] == nil ? [] : [FakeHaven.result(req, [:])]
            }
        }
        let client = try await HavenClient.connect(path: fake.path, app: "Slyy Mailr", version: "0.3.0")
        let (_, events) = try await client.assist(prompt: "x", context: [:], tools: [], appTools: { _, _ in .null })
        for try await _ in events {}
        _ = try await client.confirm(runID: "r1", proposalID: "p") // answered after the late messages were read
        let kept = await client.earlyRunCount
        XCTAssertLessThanOrEqual(kept, HavenClient.earlyRunLimit, "unknown runs are capped")
        XCTAssertGreaterThan(kept, 0, "a run not registered yet still keeps its messages")
        for _ in 0..<50 where !fake.requests.contains(where: { $0["id"]?.string == "late-call" }) { try await Task.sleep(nanoseconds: 20_000_000) }
        let answer = fake.requests.first { $0["id"]?.string == "late-call" && $0["method"] == nil }
        XCTAssertEqual(answer?["error"]?["code"]?.number, -32602, "a tool call for a finished run is answered, not parked")
        await client.close()
    }

    func testProposalParsing() {
        let tz = TimeZone(identifier: "Europe/Berlin")!
        let e = MailAssistant.event(from: ["title": "Messe", "start": "2026-12-03"], timeZone: tz)
        XCTAssertEqual(e?.allDay, true)
        XCTAssertEqual(e.map { $0.end.timeIntervalSince($0.start) }, 86400)
        let local = MailAssistant.event(from: ["title": "Call", "start": "2026-12-03T09:30", "end": "2026-12-03T09:00"], timeZone: tz)
        XCTAssertEqual(local?.allDay, false)
        XCTAssertEqual(local.map { $0.end.timeIntervalSince($0.start) }, 3600, "an end before the start falls back to one hour")
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        XCTAssertEqual(local.map { cal.component(.hour, from: $0.start) }, 9)
        XCTAssertNil(MailAssistant.event(from: ["title": "x", "start": "next week"], timeZone: tz))
        XCTAssertNil(MailAssistant.draft(from: ["body": "  "]))
        XCTAssertEqual(MailAssistant.draft(from: ["body": "Hi", "to": "a@b.de, Bob <bob@c.de>"])?.to.map(\.address), ["a@b.de", "bob@c.de"])
        XCTAssertNil(MailAssistant.action(from: ["title": "t", "tool": "odoo__x"], runID: "r"), "an action needs its proposal_id to be confirmed")
    }

    static func initialized(_ req: JSONValue, link: String = "connected") -> [JSONValue]? {
        switch req["method"]?.string {
        case "haven/initialize": return [FakeHaven.result(req, ["protocol": "haven.v1"])]
        case "link/status": return [FakeHaven.result(req, ["state": .string(link)])]
        default: return nil
        }
    }

    static func error(_ req: JSONValue, _ code: Int, _ data: JSONValue? = nil) -> JSONValue {
        var e: [String: JSONValue] = ["code": .number(Double(code)), "message": "m"]
        if let data { e["data"] = data }
        return ["jsonrpc": "2.0", "id": req["id"]!, "error": .object(e)]
    }

    /// Spec 003 error table: every numeric code to what Mailr shows.
    func testErrorTable() {
        func f(_ code: Int, _ data: JSONValue? = nil) -> HavenClient.Failure {
            var e: [String: JSONValue] = ["code": .number(Double(code)), "message": "m"]
            if let data { e["data"] = data }
            return .from(.object(e))
        }
        XCTAssertEqual(f(-32001, ["required": "haven.v2"]), .protocolMismatch("haven.v2"))
        XCTAssertEqual(f(-32002), .bug(-32002, "m"))
        XCTAssertEqual(f(-32003, ["retry_after": 100]), .grantDenied(until: Date(timeIntervalSince1970: 100)))
        XCTAssertEqual(f(-32003), .grantDenied(until: nil))
        XCTAssertEqual(f(-32004), .bug(-32004, "m"))
        XCTAssertEqual(f(-32005), .budgetExceeded)
        XCTAssertEqual(f(-32006, ["hint": "CAPABILITY_UNAVAILABLE"]), .providerError("m", hide: true))
        XCTAssertEqual(f(-32006), .providerError("m", hide: false))
        XCTAssertEqual(f(-32007, ["configured": false]), .slyydUnavailable(configured: false))
        XCTAssertEqual(f(-32007, ["configured": true]).errorDescription, "Slyy not reachable, retrying.")
        XCTAssertEqual(f(-32007, ["configured": false]).errorDescription, "Pair Slyy Haven with Slyy first.")
        XCTAssertEqual(f(-32601), .notAvailable)
        XCTAssertEqual(f(-32602), .bug(-32602, "m"))
        XCTAssertEqual(f(-32000), .rpc(-32000, "m"))
    }

    /// G2: a pending grant waits for grants/decided (here before and after the client waits), then the call runs;
    /// G3: a denial with retry_after is not asked again before it.
    func testGrantPendingThenDeniedWithRetryAfter() async throws {
        let fake = try FakeHaven()
        defer { fake.stop() }
        var asks = 0
        fake.handler = { req in
            if let r = Self.initialized(req) { return r }
            switch req["method"]?.string {
            case "grants/request":
                asks += 1
                if asks == 1 { return [FakeHaven.result(req, ["status": "pending", "request_id": "r1"])] }
                return [Self.error(req, -32003, ["hint": "denied", "retry_after": .number(Date().timeIntervalSince1970 + 3600)])]
            case "chat/stream":
                return [FakeHaven.result(req, ["stream_id": "s1"]),
                        ["jsonrpc": "2.0", "method": "chat/delta", "params": ["stream_id": "s1", "text": "Hal"]],
                        ["jsonrpc": "2.0", "method": "chat/delta", "params": ["stream_id": "s1", "text": "lo", "finish": "stop"]]]
            default: return []
            }
        }
        let client = try await HavenClient.connect(path: fake.path, app: "Slyy Mailr", version: "0")
        var text = ""
        for try await d in try await client.chat([["role": "user", "content": "Hi"]], class: "fast", grantPending: { id in
            XCTAssertEqual(id, "r1")
            Task { // the user approves a moment later
                try? await Task.sleep(nanoseconds: 50_000_000)
                fake.push(["jsonrpc": "2.0", "method": "grants/decided", "params": ["request_id": "r1", "allowed": true]])
            }
        }) { text += d["text"]?.string ?? "" }
        XCTAssertEqual(text, "Hallo")
        XCTAssertEqual(fake.requests.first { $0["method"]?.string == "grants/request" }?["params"], ["classes": ["fast"]])
        XCTAssertEqual(fake.requests.first { $0["method"]?.string == "chat/stream" }?["params"]?["class"], "fast")

        for _ in 0..<2 {
            do { _ = try await client.chat([["role": "user", "content": "Hi"]], class: "smart"); XCTFail("denied") }
            catch { guard case .grantDenied(let until?)? = error as? HavenClient.Failure else { return XCTFail("\(error)") }; XCTAssertGreaterThan(until, Date()) }
        }
        XCTAssertEqual(asks, 2, "G3: not asked again before retry_after")
        await client.close()
    }

    /// chat/stream unpaired → SLYYD_UNAVAILABLE; a finish=error delta throws its error.
    func testChatErrors() async throws {
        let fake = try FakeHaven()
        defer { fake.stop() }
        var n = 0
        fake.handler = { req in
            if let r = Self.initialized(req) { return r }
            guard req["method"]?.string == "chat/stream" else { return [] }
            n += 1
            if n == 1 { return [Self.error(req, -32007, ["configured": false])] }
            return [["jsonrpc": "2.0", "method": "chat/delta", "params": ["stream_id": "s2", "finish": "error", "error": ["code": -32005, "message": "budget"]]],
                    FakeHaven.result(req, ["stream_id": "s2"])]
        }
        let client = try await HavenClient.connect(path: fake.path, app: "Slyy Mailr", version: "0")
        do { _ = try await client.chat([["role": "user", "content": "Hi"]]); XCTFail() }
        catch { XCTAssertEqual(error as? HavenClient.Failure, .slyydUnavailable(configured: false)) }
        do { for try await _ in try await client.chat([["role": "user", "content": "Hi"]]) {}; XCTFail() }
        catch { XCTAssertEqual(error as? HavenClient.Failure, .budgetExceeded, "a delta sent before the response is kept") }
        await client.close()
    }

    /// S8: Haven restarts → status reconnecting, open runs end with .closed, then the client reconnects and
    /// initializes again; link/status and link/changed give "Slyy not connected".
    func testReconnectsAndReportsLink() async throws {
        let fake = try FakeHaven()
        defer { fake.stop() }
        fake.handler = { req in
            if let r = Self.initialized(req, link: "unpaired") { return r }
            if req["method"]?.string == "assist/run" { return [FakeHaven.result(req, ["run_id": "r1"])] }
            return req["method"] == nil ? [] : [FakeHaven.result(req, [:])]
        }
        let client = try await HavenClient.connect(path: fake.path, app: "Slyy Mailr", version: "0")
        let seen = Seen()
        await client.onStatus { s in seen.add(s) }
        let (_, events) = try await client.assist(prompt: "x", context: [:], tools: [], appTools: { _, _ in .null })
        fake.push(["jsonrpc": "2.0", "method": "link/changed", "params": ["state": "connected"]])
        for _ in 0..<100 where await client.status != .ready { try await Task.sleep(nanoseconds: 10_000_000) }
        fake.drop()
        do { for try await _ in events {}; XCTFail("the run ends with the connection") }
        catch { XCTAssertEqual(error as? HavenClient.Failure, .closed) }
        for _ in 0..<400 where fake.connections < 2 || fake.methods().filter({ $0 == "link/status" }).count < 2 { try await Task.sleep(nanoseconds: 10_000_000) }
        for _ in 0..<100 where await client.status == .reconnecting { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(fake.methods().filter { $0 == "haven/initialize" }.count, 2, "S3 again after the reconnect")
        XCTAssertEqual(seen.all, [.slyyNotConnected, .ready, .reconnecting, .slyyNotConnected])
        await client.close()
    }

    final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [HavenClient.Status] = []
        func add(_ s: HavenClient.Status) { lock.lock(); list.append(s); lock.unlock() }
        var all: [HavenClient.Status] { lock.lock(); defer { lock.unlock() }; return list }
    }

    /// T2: a tool that does not answer in time is answered with is_error before Haven's 30 s.
    func testSlowToolIsAnsweredInTime() async throws {
        let fake = try FakeHaven()
        defer { fake.stop() }
        fake.handler = { req in
            if let r = Self.initialized(req) { return r }
            if req["method"]?.string == "assist/run" {
                return [FakeHaven.result(req, ["run_id": "r1"]), FakeHaven.request("t1", "app_tools/call", ["run_id": "r1", "name": "mailr__x", "arguments": [:]])]
            }
            return req["id"]?.string == "t1" ? [FakeHaven.event("r1", "done")] : []
        }
        let client = try await HavenClient.connect(path: fake.path, app: "Slyy Mailr", version: "0")
        await client.setToolSeconds(0.2)
        let (_, events) = try await client.assist(prompt: "x", context: [:], tools: [], appTools: { _, _ in
            try await Task.sleep(nanoseconds: 5_000_000_000); return .null
        })
        for try await _ in events {}
        let answer = fake.requests.first { $0["id"]?.string == "t1" && $0["method"] == nil }
        XCTAssertEqual(answer?["result"]?["is_error"], true)
        XCTAssertEqual(fake.requests.filter { $0["id"]?.string == "t1" }.count, 1, "answered once")
        await client.close()
    }

    func testSocketPathFromHavenSocket() {
        setenv("HAVEN_SOCKET", "/tmp/haven-test.sock", 1)
        defer { unsetenv("HAVEN_SOCKET") }
        XCTAssertEqual(HavenClient.defaultSocketPath(teamID: nil), "/tmp/haven-test.sock")
    }
}
