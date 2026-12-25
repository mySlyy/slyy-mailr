import XCTest
@testable import SlyyMailKit

/// The connections a fake IMAP server has open, and the LOGOUTs and SELECTs it received.
struct ConnectionLedger {
    var open = 0 { didSet { maxOpen = max(maxOpen, open) } }
    var maxOpen = 0, logouts = 0, selects = 0
}

/// One connection to an IMAP server that logs in fine but refuses every SELECT/EXAMINE with NO.
final class RefusingIMAPConnection: FakeLineStream, @unchecked Sendable {
    private let ledger: Locked<ConnectionLedger>

    init(ledger: Locked<ConnectionLedger>) {
        self.ledger = ledger
        super.init(greeting: "* OK ready")
        ledger.value.open += 1
    }

    override func nextChunk(_ maxLength: Int) throws -> Data? {
        if closed { throw TransportError.closed }
        return take(maxLength)
    }

    override func handle(_ line: String) { send(reply(to: line)) }

    private func reply(to line: String) -> [String] {
        guard case let (tag, cmd, _)? = imapCommand(line) else { return [] }
        switch cmd {
        case "SELECT", "EXAMINE":
            ledger.value.selects += 1
            return ["\(tag) NO [UNAVAILABLE] Mailbox is temporarily unavailable"]
        case "LOGOUT":
            ledger.value.logouts += 1
            return ["* BYE", "\(tag) OK bye"]
        default: return imapOK(tag, cmd, caps: "IMAP4rev1 IDLE")
        }
    }

    override func close() {
        let wasOpen = lock.withLock { () -> Bool in
            defer { closed = true }
            return !closed
        }
        if wasOpen { ledger.value.open -= 1 }
    }
}

final class MailWatcherTests: TransportTestCase {
    /// R9: a refused SELECT must not leak the logged-in connection; each retry reuses at most one connection.
    func testWatcherClosesConnectionWhenServerRefusesInbox() async throws {
        let ledger = Locked(ConnectionLedger())
        Transport.factory = { _ in RefusingIMAPConnection(ledger: ledger) }
        let watcher = MailWatcher(account: .test("r9@example.com"), password: "secret")
        await watcher.setBackoffUnit(5_000_000)  // 5 ms per step instead of 1 s
        await watcher.start { _ in }

        // The logout, not the SELECT before it: a stop between the two would cut the fourth try off.
        try await waitUntil("four tries") { ledger.value.logouts >= 4 }
        await watcher.stop()
        try await Task.sleep(nanoseconds: 50_000_000)

        XCTAssertGreaterThanOrEqual(ledger.value.selects, 4, "the watcher keeps retrying")
        XCTAssertEqual(ledger.value.maxOpen, 1, "at most one connection open at a time")
        XCTAssertEqual(ledger.value.open, 0, "no connection left open after stop")
        XCTAssertGreaterThanOrEqual(ledger.value.logouts, ledger.value.selects, "each refused connection logs out before the retry")
    }
}
