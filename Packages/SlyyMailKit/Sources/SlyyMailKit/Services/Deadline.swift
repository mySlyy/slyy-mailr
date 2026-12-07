import Foundation

/// Waits for an operation at most a given time. For work that can't be cut off cleanly (an IMAP fetch in the middle
/// of a reply): after the deadline the caller gets `Deadline.Exceeded` and goes on (the reader shows "Try again"),
/// while the operation runs to its end in the background, so a late result can still be picked up by a retry.
public enum Deadline {
    public struct Exceeded: Error, Equatable, LocalizedError {
        public let seconds: Double
        public var errorDescription: String? { "No answer within \(Int(seconds)) seconds." }
    }

    /// The result of `operation`, or `timeout` (default `Exceeded`) after `seconds`. Cancelling the caller stops the
    /// wait (CancellationError). `cancelsLateWork`: the operation is cancelled at the deadline and with the caller (a
    /// connection probe, a body fetch) instead of running on for a retry.
    public static func run<T: Sendable>(seconds: Double, timeout: Error? = nil, cancelsLateWork: Bool = false,
                                        _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
        let once = Once<T>()
        let work = Task { do { once.finish(.success(try await operation())) } catch { once.finish(.failure(error)) } }
        let timer = Task {
            try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
            if !Task.isCancelled, once.finish(.failure(timeout ?? Exceeded(seconds: seconds))), cancelsLateWork { work.cancel() }
        }
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { once.wait($0) }
        } onCancel: { if once.finish(.failure(CancellationError())), cancelsLateWork { work.cancel() } }
    }

    /// The first result wins; the continuation is resumed exactly once.
    private final class Once<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var result: Result<T, Error>?
        private var waiter: CheckedContinuation<T, Error>?

        /// Whether this result won.
        @discardableResult
        func finish(_ r: Result<T, Error>) -> Bool {
            lock.lock()
            guard result == nil else { lock.unlock(); return false }
            result = r
            let w = waiter
            waiter = nil
            lock.unlock()
            w?.resume(with: r)
            return true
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
