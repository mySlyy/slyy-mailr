import Foundation

/// How a connection to a mail server is secured.
public enum ConnectionSecurity: String, Codable, Sendable, CaseIterable {
    /// TLS from the first byte (IMAP 993, SMTP 465).
    case tls
    /// Plain connect, then upgrade with STARTTLS before login (IMAP 143, SMTP 587). Login is refused if the upgrade fails.
    case startTLS
    /// No encryption. Only for local development servers.
    case plain
}

public struct ServerEndpoint: Codable, Hashable, Sendable {
    public var host: String
    public var port: Int
    public var security: ConnectionSecurity

    public init(host: String, port: Int, security: ConnectionSecurity) {
        self.host = host
        self.port = port
        self.security = security
    }
}

public enum TransportError: Error, LocalizedError, Equatable {
    /// A system networking error (socket not connected, connection reset or lost, broken pipe, network down,
    /// timeout) as a TransportError, so callers reconnect instead of showing the raw message. Others pass through.
    public static func wrap(_ error: Error) -> Error {
        if error is TransportError || error is CancellationError { return error }
        let e = error as NSError
        if e.domain == NSPOSIXErrorDomain {
            // ETIMEDOUT 60 (Darwin) / 110 (Linux); everything else at socket level means the connection is gone.
            return e.code == 60 || e.code == 110 ? TransportError.timeout : TransportError.closed
        }
        if e.domain == NSURLErrorDomain {
            switch e.code {
            case NSURLErrorTimedOut: return TransportError.timeout
            case NSURLErrorNetworkConnectionLost, NSURLErrorNotConnectedToInternet, NSURLErrorCannotConnectToHost,
                 NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed, NSURLErrorDataNotAllowed, NSURLErrorInternationalRoamingOff:
                return TransportError.closed
            default: return error // e.g. certificate problems stay visible as such
            }
        }
        if let underlying = e.userInfo[NSUnderlyingErrorKey] as? Error { 
            let mapped = wrap(underlying)
            if mapped is TransportError { return mapped }
        }
        return error
    }


    case connectionFailed(String)
    case closed
    case timeout
    case tlsUnavailable

    public var errorDescription: String? {
        switch self {
        case .connectionFailed(let m): return "Connection failed: \(m)"
        case .closed: return "The connection to the server was lost. Please try again."
        case .timeout: return "The server did not answer in time."
        case .tlsUnavailable: return "TLS is not available on this platform."
        }
    }
}

/// A bidirectional byte stream to a server.
public protocol ByteStream: AnyObject, Sendable {
    /// Seconds a read may wait for data before throwing `TransportError.timeout`.
    var readTimeout: TimeInterval { get set }
    /// Returns at least one byte, or throws `TransportError.closed` at end of stream.
    func read(maxLength: Int) async throws -> Data
    func write(_ data: Data) async throws
    /// Upgrades the open connection to TLS (STARTTLS).
    func startTLS() async throws
    func close()
}

public enum Transport {
    /// Override for tests (e.g. an in-memory stream).
    nonisolated(unsafe) public static var factory: ((ServerEndpoint) async throws -> ByteStream)?

    public static func connect(_ endpoint: ServerEndpoint, timeout: TimeInterval = 30) async throws -> ByteStream {
        if let factory { return try await factory(endpoint) }
        #if canImport(Darwin)
        let s = StreamTaskByteStream(host: endpoint.host, port: endpoint.port, timeout: timeout)
        if endpoint.security == .tls { try await s.startTLS() }
        #else
        if endpoint.security == .tls { throw TransportError.tlsUnavailable }
        let s = try await FDByteStream.connectTCP(host: endpoint.host, port: endpoint.port)
        #endif
        s.readTimeout = timeout
        return s
    }
}

/// Buffered reading of CRLF lines and fixed-size chunks (IMAP literals, SMTP replies).
public final class BufferedStream: @unchecked Sendable {
    public let stream: ByteStream
    /// Received bytes; those before `offset` are consumed (dropped once they are more than half the buffer).
    private var buffer: [UInt8] = []
    private var offset = 0
    /// buffer[offset..<scanned] holds no LF, so the line search resumes here after more data arrives.
    private var scanned = 0

    public init(_ stream: ByteStream) {
        self.stream = stream
    }

    /// Reads one line, without the trailing CRLF (or LF).
    public func readLine(limit: Int = 10 * 1024 * 1024) async throws -> Data {
        while true {
            if let i = buffer[scanned...].firstIndex(of: 0x0A) {
                let line = Data(buffer[offset..<(i > offset && buffer[i - 1] == 0x0D ? i - 1 : i)])
                consume(to: i + 1)
                return line
            }
            scanned = buffer.count
            if buffer.count - offset > limit { throw TransportError.connectionFailed("line too long") }
            buffer.append(contentsOf: try await stream.read(maxLength: 64 * 1024))
        }
    }

    /// Reads `count` bytes straight into `out` (an IMAP literal into the response being assembled).
    public func readExactly<C: RangeReplaceableCollection>(_ count: Int, appendingTo out: inout C) async throws where C.Element == UInt8 {
        while buffer.count - offset < count {
            buffer.append(contentsOf: try await stream.read(maxLength: max(64 * 1024, count - (buffer.count - offset))))
        }
        out.append(contentsOf: buffer[offset..<(offset + count)])
        consume(to: offset + count)
    }

    private func consume(to end: Int) {
        offset = end
        scanned = max(scanned, offset)
        // A long-lived connection (the IDLE watcher) must not keep the capacity of the biggest message it read.
        let shrink = buffer.capacity > Self.keptCapacity
        if offset == buffer.count {
            if shrink { buffer = [] } else { buffer.removeAll(keepingCapacity: true) }
            (offset, scanned) = (0, 0)
        } else if offset > buffer.count / 2 || (shrink && buffer.count - offset <= Self.keptCapacity) {
            if shrink { buffer = Array(buffer[offset...]) } else { buffer.removeFirst(offset) }
            (scanned, offset) = (scanned - offset, 0)
        }
    }

    /// Read-buffer capacity kept for reuse once its bytes are consumed; a larger buffer is released.
    static let keptCapacity = 1024 * 1024
    var bufferCapacity: Int { buffer.capacity }

    public func write(_ data: Data) async throws {
        try await stream.write(data)
    }

    public func write(_ string: String) async throws {
        try await stream.write(Data(string.utf8))
    }

    /// STARTTLS must only happen with an empty read buffer (no injected plaintext after the upgrade).
    public func startTLS() async throws {
        guard buffer.count == offset else { throw TransportError.connectionFailed("unexpected data before TLS upgrade") }
        try await stream.startTLS()
    }

    public var readTimeout: TimeInterval {
        get { stream.readTimeout }
        set { stream.readTimeout = newValue }
    }

    public func close() {
        stream.close()
    }
}
