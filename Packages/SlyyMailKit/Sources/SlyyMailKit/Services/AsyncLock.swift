import Foundation

/// FIFO async mutex. Actors are re-entrant at every `await`, so an actor alone does not keep a
/// multi-step protocol exchange (SELECT then FETCH, or one command's request/response) together.
/// Waiting is cancellable: a cancelled waiter leaves the queue and throws `CancellationError`;
/// the lock is handed only to waiters still queued, so no wakeup is lost and none is resumed twice.
public actor AsyncLock {
    private var locked = false
    private var waiters: [(id: UInt64, continuation: CheckedContinuation<Void, Error>)] = []
    private var nextID: UInt64 = 0

    public init() {}

    /// Number of tasks waiting (tests).
    var waiting: Int { waiters.count }

    /// Takes the lock, waiting in order. Throws `CancellationError` (without the lock) when the task is
    /// cancelled before it got the lock; a task cancelled after that keeps the lock until `release()`.
    public func acquire() async throws {
        try Task.checkCancellation()
        if !locked {
            locked = true
            return
        }
        let id = nextID
        nextID += 1
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                // Cancelled between the check above and here: the handler below may already have run and found nothing.
                if Task.isCancelled { c.resume(throwing: CancellationError()) } else { waiters.append((id, c)) }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
    }

    /// Removes a cancelled waiter. One that `release()` already resumed owns the lock and is left alone.
    private func cancelWaiter(_ id: UInt64) {
        guard let i = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: i).continuation.resume(throwing: CancellationError())
    }

    public func release() {
        if waiters.isEmpty {
            locked = false
        } else {
            // Handed over: `locked` stays true for the next holder.
            waiters.removeFirst().continuation.resume()
        }
    }

    /// Runs `body` while holding the lock. A task cancelled while waiting, or by the time it got the lock,
    /// throws `CancellationError` without running `body`.
    public nonisolated func run<T>(_ body: () async throws -> T) async throws -> T {
        try await acquire()
        do {
            try Task.checkCancellation()
            let value = try await body()
            await release()
            return value
        } catch {
            await release()
            throw error
        }
    }
}
