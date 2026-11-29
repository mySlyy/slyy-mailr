#if !canImport(Darwin)
import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Linux: plaintext TCP only (an FDByteStream). Used for running the core library's tests against local servers.
enum POSIXByteStream {
    static func connect(host: String, port: Int) async throws -> ByteStream {
        try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global().async {
                var hints = addrinfo()
                hints.ai_family = AF_UNSPEC
                hints.ai_socktype = Int32(SOCK_STREAM.rawValue)
                var res: UnsafeMutablePointer<addrinfo>?
                guard getaddrinfo(host, String(port), &hints, &res) == 0, let first = res else {
                    cont.resume(throwing: TransportError.connectionFailed("cannot resolve \(host)"))
                    return
                }
                defer { freeaddrinfo(res) }
                var ai: UnsafeMutablePointer<addrinfo>? = first
                while let a = ai {
                    let fd = socket(a.pointee.ai_family, a.pointee.ai_socktype, a.pointee.ai_protocol)
                    if fd >= 0 {
                        if Glibc.connect(fd, a.pointee.ai_addr, a.pointee.ai_addrlen) == 0 {
                            cont.resume(returning: FDByteStream(fd: fd, readTimeout: 60))
                            return
                        }
                        Glibc.close(fd)
                    }
                    ai = a.pointee.ai_next
                }
                cont.resume(throwing: TransportError.connectionFailed("cannot connect to \(host):\(port)"))
            }
        }
    }
}
#endif
