import Foundation

/// Waits for an operation at most a given time. For work that can't be cut off cleanly (an IMAP fetch in the middle
/// of a reply): after the deadline the caller gets `Deadline.Exceeded` and goes on (the reader shows "Try again"),
/// while the operation runs to its end in the background, so a late result can still be picked up by a retry.
public enum Deadline {
    public struct Exceeded: Error, Equatable, LocalizedError {
        public let seconds: Double
        public var errorDescription: String? { "No answer within \(Int(seconds)) seconds." }
    }

    /// The result of `operation`, or `Exceeded` after `seconds`. Cancelling the caller stops the wait (CancellationError).
    public static func run<T: Sendable>(seconds: Double, _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
        let once = Once<T>()
        Task {
            do { once.finish(.success(try await operation())) } catch { once.finish(.failure(error)) }
        }
        let timer = Task {
            try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
            once.finish(.failure(Exceeded(seconds: seconds)))
        }
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { once.wait($0) }
        } onCancel: {
            once.finish(.failure(CancellationError()))
        }
    }

    /// The first result wins; the continuation is resumed exactly once.
    private final class Once<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var result: Result<T, Error>?
        private var waiter: CheckedContinuation<T, Error>?

        func finish(_ r: Result<T, Error>) {
            lock.lock()
            guard result == nil else { lock.unlock(); return }
            result = r
            let w = waiter
            waiter = nil
            lock.unlock()
            w?.resume(with: r)
        }

        func wait(_ c: CheckedContinuation<T, Error>) {
            lock.lock()
            if let r = result {
                lock.unlock()
                c.resume(with: r)
                return
            }
            waiter = c
            lock.unlock()
        }
    }
}
