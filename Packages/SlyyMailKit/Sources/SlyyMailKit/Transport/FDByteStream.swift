import Foundation
#if canImport(Darwin)
import Darwin
private let sysRead = Darwin.read
/// SO_NOSIGPIPE (set in init) keeps a broken pipe from raising SIGPIPE.
private let sysSend: (Int32, UnsafeRawPointer, Int) -> Int = { Darwin.write($0, $1, $2) }
private let sysClose = Darwin.close
private let sysConnect = Darwin.connect
private let streamType = SOCK_STREAM
#elseif canImport(Glibc)
import Glibc
private let sysRead = Glibc.read
private let sysSend: (Int32, UnsafeRawPointer, Int) -> Int = { Glibc.send($0, $1, $2, Int32(MSG_NOSIGNAL)) }
private let sysClose = Glibc.close
private let sysConnect = Glibc.connect
private let streamType = Int32(SOCK_STREAM.rawValue)
#endif

/// A connected socket file descriptor as a ByteStream (plain, no TLS): the Unix socket to Slyy Haven and, on Linux, plaintext TCP
/// (`connectTCP`). A failed poll or a broken pipe ends the stream with `TransportError.closed` instead of a signal.
final class FDByteStream: ByteStream, @unchecked Sendable {
    private let fd: Int32
    private let writeQueue = DispatchQueue(label: "slyy.fd.write")
    private let lock = NSLock()
    private var closed = false
    var readTimeout: TimeInterval = 300

    init(fd: Int32) {
        self.fd = fd
        #if canImport(Darwin)
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        #endif
    }

    func read(maxLength: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { cont in
            let timeoutMs = Int32(min(readTimeout * 1000, Double(Int32.max)))
            DispatchQueue.global().async { [fd] in
                var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                let ready = poll(&pfd, 1, timeoutMs)
                if ready == 0 { return cont.resume(throwing: TransportError.timeout) }
                if ready < 0 { return cont.resume(throwing: TransportError.closed) }
                // Read straight into the Data's storage: no zero-fill, no copy.
                let buf = UnsafeMutableRawPointer.allocate(byteCount: maxLength, alignment: 1)
                let n = sysRead(fd, buf, maxLength)
                guard n > 0 else {
                    buf.deallocate()
                    return cont.resume(throwing: TransportError.closed)
                }
                cont.resume(returning: Data(bytesNoCopy: buf, count: n, deallocator: .custom { p, _ in p.deallocate() }))
            }
        }
    }

    func write(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            writeQueue.async { [fd] in
                let sent = data.withUnsafeBytes { raw in
                    var offset = 0
                    while offset < raw.count {
                        let n = sysSend(fd, raw.baseAddress! + offset, raw.count - offset)
                        if n <= 0 { return false }
                        offset += n
                    }
                    return true
                }
                sent ? cont.resume() : cont.resume(throwing: TransportError.closed)
            }
        }
    }

    func startTLS() async throws { throw TransportError.tlsUnavailable }

    func close() {
        lock.lock()
        defer { lock.unlock() }
        guard !closed else { return }
        closed = true
        shutdown(fd, Int32(SHUT_RDWR))
        _ = sysClose(fd)
    }
}

/// A local Unix-domain socket (Slyy Haven's `haven.sock`). Same code on macOS, iOS and Linux.
public enum UnixSocketStream {
    public static func connect(path: String) throws -> ByteStream {
        FDByteStream(fd: try unixSocket(path) { sysConnect($0, $1, $2) })
    }

    /// A socket with the address of `path`, handed to `use` (connect; bind in the tests' fake Haven); closed if that fails.
    static func unixSocket(_ path: String, _ use: (Int32, UnsafePointer<sockaddr>, socklen_t) -> Int32) throws -> Int32 {
        var addr = sockaddr_un()
        let capacity = MemoryLayout.size(ofValue: addr.sun_path)
        guard path.utf8.count < capacity else { throw TransportError.connectionFailed("socket path too long") }
        let fd = socket(AF_UNIX, streamType, 0)
        guard fd >= 0 else { throw TransportError.connectionFailed("socket() failed") }
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.copyBytes(from: path.utf8)
            raw[path.utf8.count] = 0
        }
        let len = socklen_t(MemoryLayout<sockaddr_un>.size)
        let rc = withUnsafePointer(to: &addr) { p in p.withMemoryRebound(to: sockaddr.self, capacity: 1) { use(fd, $0, len) } }
        guard rc == 0 else {
            _ = sysClose(fd)
            throw TransportError.connectionFailed("nothing listening at \(path)")
        }
        return fd
    }
}

extension FDByteStream {
    /// Plaintext TCP (Linux; Apple platforms use URLSessionStreamTask): the first address of `host` that accepts.
    static func connectTCP(host: String, port: Int) async throws -> ByteStream {
        try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global().async {
                var hints = addrinfo()
                hints.ai_family = AF_UNSPEC
                hints.ai_socktype = streamType
                var res: UnsafeMutablePointer<addrinfo>?
                guard getaddrinfo(host, String(port), &hints, &res) == 0, let first = res else {
                    return cont.resume(throwing: TransportError.connectionFailed("cannot resolve \(host)"))
                }
                defer { freeaddrinfo(res) }
                var ai: UnsafeMutablePointer<addrinfo>? = first
                while let a = ai {
                    let fd = socket(a.pointee.ai_family, a.pointee.ai_socktype, a.pointee.ai_protocol)
                    if fd >= 0 {
                        if sysConnect(fd, a.pointee.ai_addr, a.pointee.ai_addrlen) == 0 { return cont.resume(returning: FDByteStream(fd: fd)) }
                        _ = sysClose(fd)
                    }
                    ai = a.pointee.ai_next
                }
                cont.resume(throwing: TransportError.connectionFailed("cannot connect to \(host):\(port)"))
            }
        }
    }
}
