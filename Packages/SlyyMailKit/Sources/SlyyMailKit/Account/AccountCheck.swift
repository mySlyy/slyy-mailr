import Foundation

/// The connection test after an import and behind "Test connections" (backlog #200): per account IMAP login with
/// its capabilities (IDLE), SMTP authentication without sending, CalDAV calendars and CardDAV address books.
/// Every check has its own timeout; all checks of all accounts run at once. `MailService.verify` stays the sign-in check.
public enum AccountCheck {
    public enum Kind: String, Sendable, CaseIterable {
        case incoming, outgoing, calendar, contacts
    }

    /// Green, grey, amber, red.
    public enum Status: Int, Sendable, Comparable {
        case ok, notSetUp, warning, failed
        public static func < (a: Status, b: Status) -> Bool { a.rawValue < b.rawValue }
    }

    public enum Outcome: Sendable {
        /// IMAP login worked; `idle`: the server offers IDLE (live updates).
        case signedIn(idle: Bool)
        /// SMTP accepted the login (no mail sent).
        case accepted
        /// Calendars or address books found.
        case found(Int)
        /// No calendar server set (Gmail with an app password): nothing to test.
        case notSetUp
        case failed(any Error)
    }

    public enum Problem: Error, Equatable, LocalizedError {
        /// No password for the account on this device (or in the file).
        case noPassword
        public var errorDescription: String? { "No password for this account on this device." }
    }

    /// One row of the checklist.
    public struct Result: Sendable, Identifiable {
        public let accountID: UUID
        public let kind: Kind
        /// The server tested (host name, or the DAV host).
        public let host: String
        public let outcome: Outcome

        public init(accountID: UUID, kind: Kind, host: String, outcome: Outcome) {
            self.accountID = accountID
            self.kind = kind
            self.host = host
            self.outcome = outcome
        }

        public var id: String { accountID.uuidString + "." + kind.rawValue }

        public var error: (any Error)? {
            if case .failed(let e) = outcome { return e }
            return nil
        }

        public var status: Status {
            switch outcome {
            case .signedIn(let idle): return idle ? .ok : .warning
            case .accepted: return .ok
            case .found(let n): return n > 0 ? .ok : .warning
            case .notSetUp: return .notSetUp
            case .failed(let e):
                // Address books are looked for on the calendar host; a server without CardDAV is not broken.
                // A refused password is.
                if kind == .contacts, !AccountCheck.isAuthFailure(e) { return .warning }
                return .failed
            }
        }

        /// A plain English line (logs, tests); the app shows its own localized sentence.
        public var summary: String {
            switch outcome {
            case .signedIn(let idle): return idle ? "Signed in to \(host)" : "Signed in to \(host); no live updates (no IDLE)"
            case .accepted: return "\(host) accepts the password"
            case .found(let n): return kind == .calendar ? "\(n) calendars found" : "\(n) address books found"
            case .notSetUp: return "Not set up"
            case .failed(let e): return (e as? LocalizedError)?.errorDescription ?? "\(e)"
            }
        }
    }

    /// The server operations, replaceable for tests. Each gets the account and its password.
    public struct Probes: Sendable {
        /// Logs in and returns the capabilities after login.
        public var imap: @Sendable (AccountSettings, String) async throws -> Set<String>
        /// Connects, authenticates, quits.
        public var smtp: @Sendable (AccountSettings, String) async throws -> Void
        /// Number of calendars (discovery + listing).
        public var calendars: @Sendable (URL, AccountSettings, String) async throws -> Int
        /// Number of address books (discovery + listing).
        public var addressBooks: @Sendable (URL, AccountSettings, String) async throws -> Int

        public init(imap: @escaping @Sendable (AccountSettings, String) async throws -> Set<String>,
                    smtp: @escaping @Sendable (AccountSettings, String) async throws -> Void,
                    calendars: @escaping @Sendable (URL, AccountSettings, String) async throws -> Int,
                    addressBooks: @escaping @Sendable (URL, AccountSettings, String) async throws -> Int) {
            self.imap = imap
            self.smtp = smtp
            self.calendars = calendars
            self.addressBooks = addressBooks
        }

        /// The real servers, with the same clients and rules (TLS, STARTTLS, XOAUTH2) as sign-in (`MailService.verify`).
        public static let live = Probes(
            imap: { a, pw in
                let c = try await MailService.connectIMAP(a, password: pw, tokenSource: nil)
                let caps = await c.capabilities
                await c.logout()
                return caps
            },
            smtp: { a, pw in
                let smtp = SMTPClient(endpoint: a.smtp, heloName: MailService.heloName(a))
                try await smtp.connect(user: a.username, password: pw, oauth: a.usesOAuth)
                await smtp.quit()
            },
            calendars: { url, a, pw in
                try await CalDAVClient(baseURL: url, username: a.username, password: pw).calendars().count
            },
            addressBooks: { url, a, pw in
                try await CardDAVClient(baseURL: url, username: a.username, password: pw).addressBooks().count
            }
        )
    }

    /// Runs the four checks of one account at once. `password` nil: every check fails with `Problem.noPassword`
    /// (nothing is sent to a server).
    public static func run(_ a: AccountSettings, password: String?, timeout: TimeInterval = 15, probes: Probes = .live) async -> [Result] {
        let davHost = a.davBaseURL?.host ?? ""
        guard let pw = password, !pw.isEmpty else {
            return [
                Result(accountID: a.id, kind: .incoming, host: a.imap.host, outcome: .failed(Problem.noPassword)),
                Result(accountID: a.id, kind: .outgoing, host: a.smtp.host, outcome: .failed(Problem.noPassword)),
                Result(accountID: a.id, kind: .calendar, host: davHost, outcome: a.davBaseURL == nil ? .notSetUp : .failed(Problem.noPassword)),
                Result(accountID: a.id, kind: .contacts, host: davHost, outcome: a.davBaseURL == nil ? .notSetUp : .failed(Problem.noPassword)),
            ]
        }
        async let incoming = outcome(timeout) {
            let caps = try await probes.imap(a, pw)
            return .signedIn(idle: caps.contains("IDLE"))
        }
        async let outgoing = outcome(timeout) {
            try await probes.smtp(a, pw)
            return .accepted
        }
        async let calendar = davOutcome(a.davBaseURL, timeout) { try await probes.calendars($0, a, pw) }
        async let contacts = davOutcome(a.davBaseURL, timeout) { try await probes.addressBooks($0, a, pw) }
        return [
            Result(accountID: a.id, kind: .incoming, host: a.imap.host, outcome: await incoming),
            Result(accountID: a.id, kind: .outgoing, host: a.smtp.host, outcome: await outgoing),
            Result(accountID: a.id, kind: .calendar, host: davHost, outcome: await calendar),
            Result(accountID: a.id, kind: .contacts, host: davHost, outcome: await contacts),
        ]
    }

    /// All accounts at once; the rows come back in the accounts' order.
    public static func runAll(_ accounts: [(AccountSettings, String?)], timeout: TimeInterval = 15, probes: Probes = .live) async -> [UUID: [Result]] {
        await withTaskGroup(of: (UUID, [Result]).self) { group in
            for (a, pw) in accounts {
                group.addTask { (a.id, await run(a, password: pw, timeout: timeout, probes: probes)) }
            }
            var out: [UUID: [Result]] = [:]
            for await (id, rows) in group { out[id] = rows }
            return out
        }
    }

    static func davOutcome(_ url: URL?, _ timeout: TimeInterval, _ count: @escaping @Sendable (URL) async throws -> Int) async -> Outcome {
        guard let url else { return .notSetUp }
        return await outcome(timeout) { .found(try await count(url)) }
    }

    static func outcome(_ timeout: TimeInterval, _ op: @escaping @Sendable () async throws -> Outcome) async -> Outcome {
        do { return try await withTimeout(timeout, op) } catch { return .failed(error) }
    }

    /// A refused password or token (IMAP, SMTP AUTH 534/535, DAV 401/403).
    public static func isAuthFailure(_ error: Error) -> Bool {
        switch error {
        case IMAPError.authenticationFailed: return true
        case SMTPError.unexpectedReply(let cmd, let code, _) where cmd.hasPrefix("AUTH") && (code == 535 || code == 534): return true
        case CalDAVError.http(let code, _) where code == 401 || code == 403: return true
        case CardDAVError.http(let code, _) where code == 401 || code == 403: return true
        case Problem.noPassword: return true
        default: return false
        }
    }

    /// Runs `op`, giving up with `TransportError.timeout` after `seconds`. Returns at the deadline even when `op`
    /// does not react to cancellation (a socket read); it is cancelled and ends on its own read timeout.
    static func withTimeout<T: Sendable>(_ seconds: TimeInterval, _ op: @escaping @Sendable () async throws -> T) async throws -> T {
        let once = Once()
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<T, Error>) in
            let work = Task { try await op() }
            let timer = Task {
                try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
                guard !Task.isCancelled, once.claim() else { return }
                cont.resume(throwing: TransportError.timeout)
                work.cancel()
            }
            Task {
                do {
                    let v = try await work.value
                    if once.claim() { cont.resume(returning: v) }
                } catch {
                    if once.claim() { cont.resume(throwing: error) }
                }
                timer.cancel()
            }
        }
    }

    /// The first `claim` wins; used to resume a continuation exactly once.
    final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false

        func claim() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if done { return false }
            done = true
            return true
        }
    }
}
