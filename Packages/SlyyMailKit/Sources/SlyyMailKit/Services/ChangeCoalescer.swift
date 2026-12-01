import Foundation

/// Turns a burst of mailbox changes (several mails, a flag change and its echoes) into few syncs: at most one sync
/// runs or waits at a time, and a change during a sync schedules exactly one more. The first change after a quiet
/// spell syncs at once, so new mail still shows promptly; the next sync starts no sooner than `interval` after the
/// previous one started. A message change outranks a flag change waiting with it.
public actor ChangeCoalescer {
    private let interval: TimeInterval
    private let run: @Sendable (MailChange) async -> Void
    private var pending: MailChange?
    private var running = false
    private var lastStart: Date?

    public init(interval: TimeInterval = 3, run: @escaping @Sendable (MailChange) async -> Void) {
        self.interval = interval
        self.run = run
    }

    public func submit(_ change: MailChange) {
        pending = pending == .messages ? .messages : change
        guard !running else { return }
        running = true
        Task { await drain() }
    }

    private func drain() async {
        while pending != nil {
            if let lastStart {
                let wait = interval - Date().timeIntervalSince(lastStart)
                if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
            }
            guard let change = pending else { break }
            pending = nil
            lastStart = Date()
            await run(change)
        }
        running = false
    }
}
