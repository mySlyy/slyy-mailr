import XCTest
@testable import SlyyMailKit
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// CRIE-CG-001: DAV credentials go only to the configured server (same scheme, host and port, https).
final class DAVOriginTests: XCTestCase {
    /// Answers every request with a redirect to `location`, and records what reached it.
    final class Redirector: URLProtocol {
        nonisolated(unsafe) static var location = ""
        nonisolated(unsafe) static var seen: [(url: String, auth: Bool)] = []
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            let url = request.url!
            Redirector.seen.append((url.absoluteString, request.value(forHTTPHeaderField: "Authorization") != nil))
            let resp = HTTPURLResponse(url: url, statusCode: 301, httpVersion: "HTTP/1.1", headerFields: ["Location": Redirector.location])!
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data())
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    func testRules() {
        let base = URL(string: "https://dav.example.com/dav/")!
        XCTAssertTrue(CalDAVClient.mayAuthenticate(URL(string: "https://dav.example.com/dav/cal/1/")!, base: base))
        XCTAssertTrue(CalDAVClient.mayAuthenticate(URL(string: "https://DAV.example.com:443/x")!, base: base), "effective port and case")
        XCTAssertFalse(CalDAVClient.mayAuthenticate(URL(string: "https://evil.example.net/dav/")!, base: base))
        XCTAssertFalse(CalDAVClient.mayAuthenticate(URL(string: "http://dav.example.com/dav/")!, base: base), "no downgrade")
        XCTAssertFalse(CalDAVClient.mayAuthenticate(URL(string: "https://dav.example.com:8443/dav/")!, base: base))
        XCTAssertFalse(CalDAVClient.mayAuthenticate(URL(string: "http://dav.example.com/")!, base: URL(string: "http://dav.example.com/")!),
                       "plain http only on the local network")
        XCTAssertTrue(CalDAVClient.mayAuthenticate(URL(string: "http://localhost:5232/r8/")!, base: URL(string: "http://localhost:5232/")!))
        XCTAssertTrue(CalDAVClient.mayAuthenticate(URL(string: "http://192.168.1.5/dav/")!, base: URL(string: "http://192.168.1.5/")!))
    }

    func testRedirectElsewhereIsNotFollowed() async {
        Redirector.seen = []
        Redirector.location = "https://evil.example.net/steal"
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [Redirector.self]
        let client = CalDAVClient(baseURL: URL(string: "https://dav.example.com/")!, username: "u", password: "p", configuration: cfg)
        do {
            _ = try await client.send("PROPFIND", URL(string: "https://dav.example.com/")!, body: "<x/>")
            XCTFail("expected notAllowed")
        } catch let e as CalDAVError {
            XCTAssertEqual(e, .notAllowed("https://evil.example.net/steal"))
        } catch {
            XCTFail("\(error)")
        }
        XCTAssertEqual(Redirector.seen.map(\.url), ["https://dav.example.com/"], "nothing reached the other host")
    }
}
