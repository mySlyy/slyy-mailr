import Foundation

/// Client for Slyy Haven (haven.v1 plus the haven.v1.1 `assist/*` methods): JSON-RPC 2.0 over the local socket that Haven owns.
/// Haven holds model keys and data-source credentials; the agent loop runs on Pi-Host in the user's DART.
/// Mailr starts a run with `assist/run`, answers `app_tools/call` requests with its own tools (read local mail)
/// and receives the run as `assist/event` notifications (docs/proposals/haven-v1.1-app-tools.md).
///
/// Wire assumption until the haven.v1 JSON Schema exists (then the generated HavenKit replaces this file):
/// one JSON object per line (newline-delimited JSON) in both directions.
public actor HavenClient {
    /// Announced in `haven/initialize`; a haven.v1.0 Haven answers `assist/run` with -32601 (`.notAvailable`).
    public static let protocolVersion = "haven.v1"

    public enum Failure: Error, LocalizedError, Equatable {
        case notInstalled
        case protocolMismatch(String)
        case grantDenied(String)
        case forbidden(String)
        case budgetExceeded
        /// Haven (or the DART behind it) does not know the method (JSON-RPC -32601), e.g. no `assist/run` yet.
        case notAvailable
        case rpc(code: Int, message: String)
        case closed

        public var errorDescription: String? {
            switch self {
            case .notInstalled: return "Slyy Haven is not installed or not running."
            case .protocolMismatch(let v): return "Slyy Haven needs an update (it speaks \(v))."
            case .grantDenied(let m): return "Slyy Haven did not allow this: \(m)"
            case .forbidden(let m): return "Not allowed: \(m)"
            case .budgetExceeded: return "Mailr has reached its AI budget for this month (Slyy Haven settings)."
            case .notAvailable: return "Ask Haven is not available yet."
            case .rpc(_, let m): return m
            case .closed: return "The connection to Slyy Haven was closed."
            }
        }

        static func from(code: Int, message: String, data: JSONValue?) -> Failure {
            if code == -32601 { return .notAvailable }
            switch data?["code"]?.string ?? message {
            case "PROTOCOL_MISMATCH": return .protocolMismatch(data?["required"]?.string ?? message)
            case "GRANT_DENIED": return .grantDenied(message)
            case "FORBIDDEN": return .forbidden(message)
            case "BUDGET_EXCEEDED": return .budgetExceeded
            default: return .rpc(code: code, message: message)
            }
        }
    }

    /// A tool Mailr offers to the agent for one run (`assist/run` `tools`).
    public struct Tool: Codable, Hashable, Sendable {
        public var name: String
        public var description: String
        public var inputSchema: JSONValue

        enum CodingKeys: String, CodingKey {
            case name, description
            case inputSchema = "input_schema"
        }
    }

    /// Answers one `app_tools/call` (tool name, arguments) with its result.
    public typealias AppToolHandler = @Sendable (String, JSONValue) async throws -> JSONValue

    private let stream: ByteStream
    private let reader: BufferedStream
    private var nextID = 1
    private var pending: [Int: CheckedContinuation<JSONValue, Error>] = [:]
    /// Open runs: their `assist/event` params, and who answers their `app_tools/call`.
    private var runs: [String: (events: AsyncThrowingStream<JSONValue, Error>.Continuation, tools: AppToolHandler)] = [:]
    /// Messages for a run that arrive before `assist/run` has returned its run id; at most `earlyRunLimit` runs,
    /// the oldest dropped first (a run id that never gets claimed must not grow it for the connection's lifetime).
    private var early: [String: [JSONValue]] = [:]
    private var earlyOrder: [String] = []
    static let earlyRunLimit = 16
    /// Runs already finished, failed or cancelled: their late messages are dropped instead of kept in `early`.
    private var closedRuns: Set<String> = []
    /// Tests: how many runs have messages waiting in `early`.
    var earlyRunCount: Int { early.count }
    private var readTask: Task<Void, Never>?
    private var isClosed = false

    public init(stream: ByteStream) {
        self.stream = stream
        self.reader = BufferedStream(stream)
    }

    /// Default socket: `haven.sock` in the shared Slyy app-group container (`<Team ID>.ai.slyy`).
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

    /// Connects and performs `haven/initialize`. Throws `.notInstalled` when nothing listens on the socket.
    public static func connect(path: String, app: String, version: String) async throws -> HavenClient {
        let s: ByteStream
        do { s = try UnixSocketStream.connect(path: path) } catch { throw Failure.notInstalled }
        let client = HavenClient(stream: s)
        try await client.initialize(app: app, version: version)
        return client
    }

    public func initialize(app: String, version: String) async throws {
        start()
        let r = try await call("haven/initialize", [
            "protocol": .string(Self.protocolVersion),
            "client": ["name": .string(app), "version": .string(version)],
            "capabilities": ["app_tools": true, "streaming": true],
        ])
        // "haven.v1.3" is fine for a haven.v1 client (minor additions); "haven.v2" is not.
        if let p = r["protocol"]?.string, Self.major(p) != Self.major(Self.protocolVersion) {
            throw Failure.protocolMismatch(p)
        }
    }

    static func major(_ version: String) -> String {
        version.split(separator: ".").prefix(2).joined(separator: ".")
    }

    public func close() {
        isClosed = true
        readTask?.cancel()
        stream.close()
        failAll(Failure.closed)
    }

    // MARK: API

    /// Starts an agent run on Pi-Host. `tools` are Mailr's app tools; `appTools` answers Haven's `app_tools/call`
    /// for this run. The stream yields each `assist/event` params object until `done` (or throws on `error`).
    public func assist(prompt: String, context: JSONValue, tools: [Tool], appTools: @escaping AppToolHandler) async throws -> (runID: String, events: AsyncThrowingStream<JSONValue, Error>) {
        let r = try await call("assist/run", ["agent": "mailr", "prompt": .string(prompt), "context": context, "tools": try JSONValue.from(tools)])
        guard let id = r["run_id"]?.string else { throw Failure.rpc(code: -32603, message: "assist/run returned no run_id") }
        let (events, cont) = AsyncThrowingStream<JSONValue, Error>.makeStream()
        runs[id] = (cont, appTools)
        cont.onTermination = { [weak self] reason in
            guard case .cancelled = reason else { return }
            Task { await self?.cancel(id) }
        }
        earlyOrder.removeAll { $0 == id }
        for msg in early.removeValue(forKey: id) ?? [] { handle(msg) }
        return (id, events)
    }

    public func cancel(_ runID: String) async {
        runs.removeValue(forKey: runID)?.events.finish()
        closeRun(runID)
        _ = try? await call("assist/cancel", ["run_id": .string(runID)])
    }

    /// The user confirmed a proposed write: Pi-Host runs it (Haven checks Mailr's write grant).
    public func confirm(runID: String, proposalID: String) async throws -> JSONValue {
        try await call("assist/confirm", ["run_id": .string(runID), "proposal_id": .string(proposalID)])
    }

    // MARK: JSON-RPC plumbing

    private func start() {
        guard readTask == nil else { return }
        readTask = Task { [weak self] in
            guard let self else { return }
            await self.readLoop()
        }
    }

    private func readLoop() async {
        while !Task.isCancelled {
            do {
                let line = try await reader.readLine()
                guard !line.isEmpty, let msg = try? JSONDecoder().decode(JSONValue.self, from: line) else { continue }
                handle(msg)
            } catch {
                failAll(isClosed ? Failure.closed : error)
                return
            }
        }
    }

    private func handle(_ msg: JSONValue) {
        let method = msg["method"]?.string
        if method == nil, let id = msg["id"]?.number {
            guard let cont = pending.removeValue(forKey: Int(id)) else { return }
            if let err = msg["error"] {
                cont.resume(throwing: Failure.from(code: Int(err["code"]?.number ?? 0), message: err["message"]?.string ?? "error", data: err["data"]))
            } else {
                cont.resume(returning: msg["result"] ?? .null)
            }
            return
        }
        let p = msg["params"] ?? .null
        switch (method, msg["id"]) {
        case ("assist/event", nil):
            guard let runID = p["run_id"]?.string else { return }
            guard let run = runs[runID] else { keepEarly(msg, runID); return }
            switch p["kind"]?.string {
            case "done":
                runs.removeValue(forKey: runID)
                closeRun(runID)
                run.events.finish()
            case "error":
                runs.removeValue(forKey: runID)
                closeRun(runID)
                let e = p["error"]
                run.events.finish(throwing: Failure.from(code: Int(e?["code"]?.number ?? -32000), message: e?["message"]?.string ?? "agent error", data: e?["data"]))
            default:
                run.events.yield(p)
            }
        case ("app_tools/call", let id?):
            guard let runID = p["run_id"]?.string else { return reply(id, error: (-32602, "run_id is required")) }
            guard let run = runs[runID] else {
                if closedRuns.contains(runID) { return reply(id, error: (-32602, "run \(runID) is closed")) }
                keepEarly(msg, runID)
                return
            }
            let name = p["name"]?.string ?? ""
            let args = p["arguments"] ?? .object([:])
            Task {
                do { self.reply(id, result: try await run.tools(name, args)) } catch { self.reply(id, error: (-32602, error.localizedDescription)) }
            }
        case (.some, let id?):
            reply(id, error: (-32601, "method not found"))
        default:
            break
        }
    }

    /// Keeps a message for a run not registered yet; a closed run's late messages are dropped.
    private func keepEarly(_ msg: JSONValue, _ runID: String) {
        guard !closedRuns.contains(runID) else { return }
        if early[runID] == nil {
            earlyOrder.append(runID)
            if earlyOrder.count > Self.earlyRunLimit { early.removeValue(forKey: earlyOrder.removeFirst()) }
        }
        early[runID, default: []].append(msg)
    }

    /// A run ended: forget what waited for it and drop its late messages (the set is bounded).
    private func closeRun(_ runID: String) {
        if closedRuns.count >= 256 { closedRuns.removeAll() }
        closedRuns.insert(runID)
        early.removeValue(forKey: runID)
        earlyOrder.removeAll { $0 == runID }
    }

    /// Answers a request Haven sent to Mailr.
    private func reply(_ id: JSONValue, result: JSONValue? = nil, error: (code: Int, message: String)? = nil) {
        var msg: [String: JSONValue] = ["jsonrpc": "2.0", "id": id]
        if let error { msg["error"] = ["code": .number(Double(error.code)), "message": .string(error.message)] } else { msg["result"] = result ?? .null }
        let line = JSONValue.object(msg).jsonText + "\n"
        Task { try? await reader.write(line) }
    }

    private func failAll(_ error: Error) {
        for (_, c) in pending { c.resume(throwing: error) }
        pending.removeAll()
        for (_, r) in runs { r.events.finish(throwing: error) }
        runs.removeAll()
        early.removeAll()
        earlyOrder.removeAll()
    }

    private func call(_ method: String, _ params: JSONValue) async throws -> JSONValue {
        if isClosed { throw Failure.closed }
        let id = nextID
        nextID += 1
        let line = JSONValue.object(["jsonrpc": "2.0", "id": .number(Double(id)), "method": .string(method), "params": params]).jsonText + "\n"
        return try await withCheckedThrowingContinuation { cont in
            pending[id] = cont
            Task {
                do { try await reader.write(line) } catch { self.failPending(id, error) }
            }
        }
    }

    private func failPending(_ id: Int, _ error: Error) {
        pending.removeValue(forKey: id)?.resume(throwing: error)
    }
}
