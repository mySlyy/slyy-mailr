import Foundation

/// Mailr's client for Slyy Haven, per hub spec 003 (Haven consumer contract) over `contracts/haven.v1.schema.json`:
/// JSON-RPC 2.0, one object per line, on the socket Haven owns. Wire types are plain `JSONValue` (no Codable, no
/// generated code); method names and error codes live in `Method` / `Code`, checked against the schema in CI.
/// Mailr never runs a model loop: one-shot calls use `chat/stream`, agent runs `assist/run` on Pi-Host (ADR 0008).
public actor HavenClient {
    /// S3: announced in `haven/initialize`. A haven.v1.0 Haven answers `assist/*` with -32601 (`.notAvailable`).
    public static let protocolVersion = "haven.v1.1"
    /// S2: `x-transport.max_message_bytes`, each way.
    static let maxMessageBytes = 8 << 20
    /// T2: Haven drops answers after 30 s; Mailr answers (or gives up) before that.
    var toolSeconds = 25.0
    /// S8: reconnect backoff, seconds.
    static let backoff = (first: 1.0, max: 30.0)
    static let earlyRunLimit = 16

    /// Calls Mailr makes (`x-methods`). Haven's own calls into Mailr are matched in `handle`.
    enum Method {
        static let initialize = "haven/initialize", grantsRequest = "grants/request", linkStatus = "link/status"
        static let chatStream = "chat/stream", chatCancel = "chat/cancel"
        static let assistRun = "assist/run", assistCancel = "assist/cancel", assistConfirm = "assist/confirm"
    }

    /// `x-errors` codes Mailr tells apart (spec 003 error table).
    enum Code: Int {
        case methodNotFound = -32601, invalidParams = -32602, internalError = -32603
        case protocolMismatch = -32001, notInitialized = -32002, grantDenied = -32003, forbidden = -32004
        case budgetExceeded = -32005, providerError = -32006, slyydUnavailable = -32007
    }

    public enum Failure: Error, LocalizedError, Equatable {
        /// S1: nothing listens on the socket: hide AI features, no error dialog.
        case notInstalled
        /// S8: the connection is gone (reconnecting); open streams and runs ended with it.
        case closed
        /// -32601: this Haven does not serve the method yet (`assist/*` until Haven phase 4).
        case notAvailable
        /// -32001, with `data.required`.
        case protocolMismatch(String)
        /// -32003 (G3/G4), with `data.retry_after` when the user denied it.
        case grantDenied(until: Date?)
        case budgetExceeded
        /// -32006; `hide`: `data.hint` CAPABILITY_UNAVAILABLE, the feature should not be offered.
        case providerError(String, hide: Bool)
        /// -32007, with `data.configured`.
        case slyydUnavailable(configured: Bool)
        /// -32002 / -32004 / -32602: a Mailr bug; the message names it.
        case bug(Int, String)
        case rpc(Int, String)

        public var errorDescription: String? {
            switch self {
            case .notInstalled: return "Slyy Haven is not installed or not running."
            case .closed: return "The connection to Slyy Haven was closed."
            case .notAvailable: return "Ask Haven is not available yet."
            case .protocolMismatch(let v): return "Slyy Haven needs an update (it speaks \(v))."
            case .grantDenied: return "Not allowed in Slyy Haven."
            case .budgetExceeded: return "AI budget reached (Slyy Haven settings)."
            case .providerError(let m, _), .rpc(_, let m): return m
            case .slyydUnavailable(let configured): return configured ? "Slyy not reachable, retrying." : "Pair Slyy Haven with Slyy first."
            case .bug(let c, let m): return "Slyy Haven rejected the request (\(c)): \(m)"
            }
        }

        /// A JSON-RPC `error` object → what Mailr shows (spec 003 error table).
        static func from(_ e: JSONValue) -> Failure {
            let code = Int(e["code"]?.number ?? 0), m = e["message"]?.string ?? "error", d = e["data"]
            switch Code(rawValue: code) {
            case .methodNotFound: return .notAvailable
            case .protocolMismatch: return .protocolMismatch(d?["required"]?.string ?? m)
            case .grantDenied: return .grantDenied(until: d?["retry_after"]?.number.map { Date(timeIntervalSince1970: $0) })
            case .budgetExceeded: return .budgetExceeded
            case .providerError: return .providerError(m, hide: d?["hint"]?.string == "CAPABILITY_UNAVAILABLE")
            case .slyydUnavailable: return .slyydUnavailable(configured: d?["configured"]?.bool ?? false)
            case .notInitialized, .forbidden, .invalidParams: return .bug(code, m)
            default: return .rpc(code, m)
            }
        }
    }

    /// What the app shows next to Haven: `ready`, Slyy (the DART link) not connected, or Haven lost (S8).
    public enum Status: Sendable, Equatable { case ready, slyyNotConnected, reconnecting }

    /// A tool Mailr answers itself during one run (`AppTool`): `<agent>__<tool>`, read-only.
    public struct Tool: Sendable {
        public let name, description: String
        public let inputSchema: JSONValue
        public init(name: String, description: String, inputSchema: JSONValue) {
            (self.name, self.description, self.inputSchema) = (name, description, inputSchema)
        }
        var json: JSONValue { ["name": .string(name), "description": .string(description), "input_schema": inputSchema] }
    }

    /// Answers one `app_tools/call` (tool name, arguments) with `{content, is_error?}`.
    public typealias AppToolHandler = @Sendable (String, JSONValue) async throws -> JSONValue
    /// Told the grant `request_id` while Haven waits for the user (G2).
    public typealias GrantPending = @Sendable (String) -> Void
    public typealias Events = AsyncThrowingStream<JSONValue, Error>

    private let connector: @Sendable () throws -> ByteStream
    private let app: String, version: String
    private var reader: BufferedStream?
    /// Connection generation: a read loop only reports the loss of its own connection.
    private var conn = 0, nextID = 0
    private var live = false, isClosed = false
    private var link: String?
    private var statusHandler: (@Sendable (Status) -> Void)?
    /// Who waits for a response ("#<id>") or a `grants/decided` ("grant:<request_id>").
    private var waits: [String: CheckedContinuation<JSONValue, Error>] = [:]
    /// G3: asks Haven refused until a time.
    private var deniedUntil: [String: Date] = [:]
    /// Open runs ("run:<id>") and chat streams ("chat:<id>"): their events, and who answers the run's tools.
    private var streams: [String: (events: Events.Continuation, tools: AppToolHandler?)] = [:]
    /// T3: messages for a key nobody waits for yet (a run or grant Mailr does not know yet); at most
    /// `earlyRunLimit` keys, the oldest dropped.
    private var early: [String: [JSONValue]] = [:], earlyOrder: [String] = []
    /// Ended streams: their late messages are dropped.
    private var ended: Set<String> = []
    /// Tool calls not answered yet.
    private var answering: Set<String> = []
    var earlyRunCount: Int { early.count }
    func setToolSeconds(_ s: Double) { toolSeconds = s }

    init(app: String, version: String, connector: @escaping @Sendable () throws -> ByteStream) {
        (self.app, self.version, self.connector) = (app, version, connector)
    }

    /// S1: `HAVEN_SOCKET`, else `haven.sock` in the Slyy app-group container (`<Team ID>.ai.slyy`).
    public static func defaultSocketPath(teamID: String?) -> String? {
        if let override = ProcessInfo.processInfo.environment["HAVEN_SOCKET"], !override.isEmpty { return override }
        #if canImport(Darwin)
        guard let teamID, !teamID.isEmpty,
              let dir = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "\(teamID).ai.slyy") else { return nil }
        return dir.appendingPathComponent("haven.sock").path
        #else
        return nil
        #endif
    }

    /// Connects and initializes; afterwards the client reconnects by itself (S8). `.notInstalled`: nothing listens.
    public static func connect(path: String, app: String, version: String) async throws -> HavenClient {
        let c = HavenClient(app: app, version: version) { try UnixSocketStream.connect(path: path) }
        do { try await c.open() } catch { await c.close(); throw error }
        return c
    }

    /// Reports the status now and on every change.
    public func onStatus(_ handler: @escaping @Sendable (Status) -> Void) {
        statusHandler = handler
        handler(status)
    }

    public var status: Status { !live ? .reconnecting : (link ?? "connected") == "connected" ? .ready : .slyyNotConnected }

    public func close() {
        isClosed = true
        live = false
        reader?.stream.close()
        lost()
    }

    // MARK: Calls

    /// An agent run on Pi-Host (G1: `agent` grant first). `tools` are Mailr's app tools, answered by `appTools`;
    /// the stream yields each `assist/event` params object and ends after `done` (throws on `error`).
    public func assist(prompt: String, context: JSONValue, tools: [Tool], appTools: @escaping AppToolHandler,
                       grantPending: GrantPending? = nil) async throws -> (runID: String, events: Events) {
        try await grant(["agent": true], grantPending)
        return try await start(Method.assistRun, ["agent": "mailr", "prompt": .string(prompt), "context": context, "tools": .array(tools.map(\.json))],
                               id: "run_id", key: "run:", cancel: Method.assistCancel, tools: appTools)
    }

    public func cancel(_ runID: String) async {
        await end("run:" + runID, Method.assistCancel, ["run_id": .string(runID)])
    }

    /// The user confirmed a proposed write (T4): Pi-Host runs it.
    public func confirm(runID: String, proposalID: String) async throws -> JSONValue {
        try await call(Method.assistConfirm, ["run_id": .string(runID), "proposal_id": .string(proposalID)])
    }

    /// A one-shot completion (spec 001; G1: the class grant first). `messages`: `{role, content}` objects.
    /// The stream yields each `chat/delta` params object (`text`) and ends after `finish` (throws on `error`).
    public func chat(_ messages: [JSONValue], class cls: String = "smart", maxTokens: Int? = nil,
                     grantPending: GrantPending? = nil) async throws -> Events {
        try await grant(["classes": [.string(cls)]], grantPending)
        return try await start(Method.chatStream, ["class": .string(cls), "messages": .array(messages), "max_tokens": maxTokens.map { .number(Double($0)) } ?? .null],
                               id: "stream_id", key: "chat:", cancel: Method.chatCancel, tools: nil).events
    }

    /// Starts a run or stream: its id from the result field `id`, events under `key` + id.
    private func start(_ method: String, _ params: JSONValue, id field: String, key: String, cancel: String,
                       tools: AppToolHandler?) async throws -> (runID: String, events: Events) {
        guard let id = try await call(method, params)[field]?.string else { throw Failure.rpc(Code.internalError.rawValue, "\(method) returned no \(field)") }
        let k = key + id, (s, c) = Events.makeStream()
        streams[k] = (c, tools)
        c.onTermination = { [weak self] reason in
            guard case .cancelled = reason, let self else { return }
            Task { await self.end(k, cancel, [field: .string(id)]) }
        }
        for msg in claim(k) { handle(msg) }
        return (id, s)
    }

    /// G1–G3. Asked on every user action, so a revoked grant (G4) is asked for again, never in a loop. A pending
    /// request waits for `grants/decided` without a timeout; a lost connection ends it (asked again next time).
    private func grant(_ ask: JSONValue, _ onPending: GrantPending?) async throws {
        let key = ask.jsonText
        if let until = deniedUntil[key], until > Date() { throw Failure.grantDenied(until: until) }
        do {
            let r = try await call(Method.grantsRequest, ask)
            guard r["status"]?.string == "pending", let id = r["request_id"]?.string else { return }
            onPending?(id)
            let k = "grant:" + id
            var d = claim(k).first?["params"]
            if d == nil { d = try await withCheckedThrowingContinuation { waits[k] = $0 } }
            if d?["allowed"]?.bool != true { throw Failure.grantDenied(until: nil) }
        } catch Failure.grantDenied(let until?) {
            deniedUntil[key] = until
            throw Failure.grantDenied(until: until)
        }
    }

    // MARK: Connection

    /// One connection: socket, read loop, S3.
    private func open() async throws {
        let s: ByteStream
        do { s = try connector() } catch { throw Failure.notInstalled }
        conn += 1
        let r = BufferedStream(s), g = conn
        reader = r
        Task { await self.read(r, g) }
        do { try await initialize() } catch { s.close(); throw error }
        live = true
        statusHandler?(status)
    }

    /// S3/S4, then the link state (spec 003: "Slyy not connected").
    private func initialize() async throws {
        let r = try await call(Method.initialize, ["protocol": .string(Self.protocolVersion),
                                                   "app": ["name": .string(app), "version": .string(version)],
                                                   "capabilities": ["app_tools": true]], retry: false)
        if let p = r["protocol"]?.string, Self.major(p) != Self.major(Self.protocolVersion) { throw Failure.protocolMismatch(p) }
        link = try? await call(Method.linkStatus, retry: false)["state"]?.string
    }

    static func major(_ version: String) -> String { version.split(separator: ".").prefix(2).joined(separator: ".") }

    /// S5: reads until the connection ends (a quiet socket is not an end).
    private func read(_ r: BufferedStream, _ g: Int) async {
        while true {
            do {
                let line = try await r.readLine(limit: Self.maxMessageBytes)
                if let msg = try? JSONDecoder().decode(JSONValue.self, from: line) { handle(msg) }
            } catch TransportError.timeout {
            } catch { break }
        }
        guard g == conn else { return }
        lost()
        guard live, !isClosed else { return }
        live = false
        statusHandler?(status)
        Task {
            // S8: backoff 1 s → 30 s, then S3 again.
            var delay = Self.backoff.first
            while await !self.isClosed {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1e9))
                if await self.isClosed { return }
                if (try? await self.open()) != nil { return }
                delay = min(delay * 2, Self.backoff.max)
            }
        }
    }

    /// The connection is gone: so are its calls, runs and streams (S8, H3).
    private func lost() {
        reader = nil
        for c in waits.values { c.resume(throwing: Failure.closed) }
        for s in streams.values { s.events.finish(throwing: Failure.closed) }
        waits = [:]; streams = [:]; early = [:]; earlyOrder = []
    }

    // MARK: Messages

    private func handle(_ msg: JSONValue) {
        let p = msg["params"] ?? .null, id = msg["id"]
        switch msg["method"]?.string {
        case nil:
            guard let c = waits.removeValue(forKey: "#" + (id?.string ?? "")) else { return }
            if let e = msg["error"] { c.resume(throwing: Failure.from(e)) } else { c.resume(returning: msg["result"] ?? .null) }
        case "grants/decided":
            let k = "grant:" + (p["request_id"]?.string ?? "")
            if let c = waits.removeValue(forKey: k) { c.resume(returning: p) } else { keep(msg, k) }
        case "link/changed":
            link = p["state"]?.string
            statusHandler?(status)
        case "chat/delta":
            event("chat:" + (p["stream_id"]?.string ?? ""), msg, end: p["finish"]?.string.map { $0 == "error" })
        case "assist/event":
            let kind = p["kind"]?.string
            event("run:" + (p["run_id"]?.string ?? ""), msg, end: kind == "done" ? false : kind == "error" ? true : nil)
        case "app_tools/call" where id != nil:
            let k = "run:" + (p["run_id"]?.string ?? "")
            if let tools = streams[k]?.tools {
                answer(id!, p, tools)
            } else if ended.contains(k) || p["run_id"] == nil {
                reply(id!, error: .invalidParams, "unknown or ended run")
            } else {
                keep(msg, k)
            }
        default:
            // S7: an unknown request is answered, an unknown notification ignored.
            if let id { reply(id, error: .methodNotFound, "method not found") }
        }
    }

    /// One event of a stream; `end`: nil more to come, false finished, true failed (its `error` thrown).
    private func event(_ key: String, _ msg: JSONValue, end: Bool?) {
        guard let s = streams[key] else { return keep(msg, key) }
        let p = msg["params"] ?? .null
        s.events.yield(p)
        guard let end else { return }
        streams[key] = nil
        if ended.count >= 256 { ended = [] }
        ended.insert(key)
        s.events.finish(throwing: end ? Failure.from(p["error"] ?? ["message": "failed"]) : nil)
    }

    /// T2: runs a tool and answers within `toolSeconds` (then "took too long") and `maxMessageBytes`;
    /// a failing tool is an `is_error` result.
    private func answer(_ id: JSONValue, _ p: JSONValue, _ tools: @escaping AppToolHandler) {
        let name = p["name"]?.string ?? "", args = p["arguments"] ?? [:], key = id.jsonText
        answering.insert(key)
        let work = Task {
            var text = "", result = JSONValue.null
            do { result = try await tools(name, args) } catch { text = error.localizedDescription }
            if text.isEmpty, result.jsonText.utf8.count > Self.maxMessageBytes - 1024 { text = "The result is too large." }
            await self.answered(key, id, result, text)
        }
        Task {
            try? await Task.sleep(nanoseconds: UInt64(toolSeconds * 1e9))
            work.cancel()
            await self.answered(key, id, .null, "The tool took too long.")
        }
    }

    /// The first answer to a tool call wins.
    private func answered(_ key: String, _ id: JSONValue, _ result: JSONValue, _ error: String) {
        guard answering.remove(key) != nil else { return }
        send(["jsonrpc": "2.0", "id": id, "result": error.isEmpty ? result : ["content": [["type": "text", "text": .string(error)]], "is_error": true]])
    }

    private func end(_ key: String, _ method: String, _ params: JSONValue) async {
        streams.removeValue(forKey: key)?.events.finish()
        ended.insert(key)
        _ = claim(key)
        _ = try? await call(method, params)
    }

    /// Keeps a message for a key nobody waits for yet; an ended stream's late messages are dropped.
    private func keep(_ msg: JSONValue, _ key: String) {
        guard !ended.contains(key) else { return }
        if early[key] == nil {
            earlyOrder.append(key)
            if earlyOrder.count > Self.earlyRunLimit { early[earlyOrder.removeFirst()] = nil }
        }
        early[key, default: []].append(msg)
    }

    /// Takes what waited for `key`.
    private func claim(_ key: String) -> [JSONValue] {
        earlyOrder.removeAll { $0 == key }
        return early.removeValue(forKey: key) ?? []
    }

    // MARK: JSON-RPC

    /// A call (S6: ids "m<n>", unique per client); re-initializes once if Haven says the connection is not
    /// initialized (-32002).
    private func call(_ method: String, _ params: JSONValue = [:], retry: Bool = true) async throws -> JSONValue {
        guard reader != nil else { throw Failure.closed }
        nextID += 1
        let id = "m\(nextID)"
        do {
            return try await withCheckedThrowingContinuation { c in
                waits["#" + id] = c
                send(["jsonrpc": "2.0", "id": .string(id), "method": .string(method), "params": params])
            }
        } catch Failure.bug(Code.notInitialized.rawValue, _) where retry {
            try await initialize()
            return try await call(method, params, retry: false)
        }
    }

    private func reply(_ id: JSONValue, error code: Code, _ message: String) {
        send(["jsonrpc": "2.0", "id": id, "error": ["code": .number(Double(code.rawValue)), "message": .string(message)]])
    }

    /// Writes one message (S2: at most `maxMessageBytes`); a failed write ends the connection.
    private func send(_ msg: JSONValue) {
        guard let r = reader else { return }
        let line = msg.jsonText + "\n", id = msg["method"] == nil ? nil : msg["id"]?.string
        guard line.utf8.count <= Self.maxMessageBytes else {
            if let id { waits.removeValue(forKey: "#" + id)?.resume(throwing: Failure.bug(Code.invalidParams.rawValue, "message too large")) }
            return
        }
        Task { do { try await r.write(line) } catch { r.stream.close() } }
    }
}
