import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum CardDAVError: Error, LocalizedError, Equatable {
    case http(Int, String)
    case discoveryFailed(String)

    public var errorDescription: String? {
        switch self {
        case .http(let code, let url): return "Contacts server answered \(code) for \(url)."
        case .discoveryFailed(let m): return "Could not find your address books: \(m)"
        }
    }
}

public struct AddressBook: Codable, Hashable, Sendable, Identifiable {
    public var url: String
    public var name: String
    public var ctag: String?

    public init(url: String, name: String, ctag: String? = nil) {
        self.url = url
        self.name = name
        self.ctag = ctag
    }

    public var id: String { url }
}

/// CardDAV (RFC 6352) client, read-mostly: discovery, address books, all contacts of a book.
/// Uses CalDAVClient's HTTP transport (auth, manual redirects, PROPFIND, multistatus parsing).
public final class CardDAVClient: @unchecked Sendable {
    let dav: CalDAVClient
    public private(set) var homeURL: URL?

    static let namespaces = #"xmlns:d="DAV:" xmlns:card="urn:ietf:params:xml:ns:carddav" xmlns:cs="http://calendarserver.org/ns/""#

    /// `baseURL`: the account's CalDAV address (SOGo and most servers serve CardDAV on the same host).
    public convenience init(baseURL: URL, username: String, password: String) {
        self.init(dav: CalDAVClient(baseURL: baseURL, username: username, password: password))
    }

    init(dav: CalDAVClient) {
        self.dav = dav
    }

    public var baseURL: URL { dav.baseURL }

    /// Address-book home: /.well-known/carddav on the host (SOGo redirects it to /SOGo/dav/), else the base URL;
    /// then current-user-principal → addressbook-home-set.
    public func discover() async throws -> URL {
        if let homeURL { return homeURL }
        let url = try await mapped {
            try await dav.findHome(wellKnown: "carddav", homeSet: "card:addressbook-home-set", namespaces: Self.namespaces, alwaysTryWellKnown: true)
        }
        homeURL = url
        return url
    }

    /// Address books in the home collection (resourcetype addressbook), by name.
    public func addressBooks() async throws -> [AddressBook] {
        let home = try await discover()
        let list = try await mapped { try await dav.propfind(home, depth: "1", props: "<d:resourcetype/><d:displayname/><cs:getctag/>", namespaces: Self.namespaces) }
        return list.compactMap { r -> AddressBook? in
            guard r.resourceTypes.contains("addressbook") else { return nil }
            let name = r.props["displayname"]?.text ?? ""
            return AddressBook(url: r.href.absoluteString, name: name.isEmpty ? r.href.lastPathComponent : name, ctag: r.props["getctag"]?.text.nilIfEmpty)
        }
    }

    /// All contacts of an address book: REPORT addressbook-query for all address data; if the server answers
    /// that with an error or nothing, the cards are listed with PROPFIND and read with addressbook-multiget.
    public func contacts(in book: AddressBook) async throws -> [Contact] {
        guard let url = URL(string: book.url) else { return [] }
        let query = """
        <?xml version="1.0" encoding="utf-8"?>
        <card:addressbook-query \(Self.namespaces)><d:prop><d:getetag/><card:address-data/></d:prop><card:filter/></card:addressbook-query>
        """
        let r = try await mapped { try await dav.send("REPORT", url, body: query, depth: "1") }
        if r.status == 207 {
            let found = contacts(from: dav.parseMultistatus(r.data, base: r.url), book: book)
            if !found.isEmpty { return found }
        } else if r.status == 401 || r.status == 403 || r.status == 404 {
            throw CardDAVError.http(r.status, url.absoluteString)
        }
        // Fallback: list the cards, then fetch them in one multiget.
        let items = try await mapped { try await dav.propfind(url, depth: "1", props: "<d:resourcetype/><d:getetag/>", namespaces: Self.namespaces) }
        let hrefs = items.filter { $0.resourceTypes.isEmpty && $0.href.absoluteString != url.absoluteString }.map(\.href)
        guard !hrefs.isEmpty else {
            if r.status == 207 { return [] }
            throw CardDAVError.http(r.status, url.absoluteString)
        }
        let multiget = """
        <?xml version="1.0" encoding="utf-8"?>
        <card:addressbook-multiget \(Self.namespaces)><d:prop><d:getetag/><card:address-data/></d:prop>\(hrefs.map { "<d:href>\(HTMLText.escape(Self.encodedPath($0)))</d:href>" }.joined())</card:addressbook-multiget>
        """
        let m = try await mapped { try await dav.send("REPORT", url, body: multiget, depth: "1") }
        guard m.status == 207 else { throw CardDAVError.http(m.status, url.absoluteString) }
        return contacts(from: dav.parseMultistatus(m.data, base: m.url), book: book)
    }

    func contacts(from responses: [CalDAVClient.PropResponse], book: AddressBook) -> [Contact] {
        responses.compactMap { resp -> Contact? in
            guard let data = resp.props["address-data"]?.text, !data.isEmpty, var c = VCard.parseOne(data) else { return nil }
            c.id = resp.href.absoluteString
            c.href = resp.href.absoluteString
            c.etag = resp.props["getetag"]?.text.nilIfEmpty
            c.addressBookURL = book.url
            return c
        }
    }

    static func encodedPath(_ url: URL) -> String {
        URLComponents(url: url, resolvingAgainstBaseURL: true)?.percentEncodedPath ?? url.path
    }

    // MARK: Writing (address books for tests, single cards)

    /// Creates an address book under the home collection (extended MKCOL, RFC 5689).
    @discardableResult
    public func makeAddressBook(name: String) async throws -> AddressBook {
        let home = try await discover()
        let url = home.appendingPathComponent(UUID().uuidString.lowercased(), isDirectory: true)
        let body = """
        <?xml version="1.0" encoding="utf-8"?>
        <d:mkcol \(Self.namespaces)><d:set><d:prop>
        <d:resourcetype><d:collection/><card:addressbook/></d:resourcetype><d:displayname>\(HTMLText.escape(name))</d:displayname>
        </d:prop></d:set></d:mkcol>
        """
        let r = try await mapped { try await dav.send("MKCOL", url, body: body) }
        guard r.status == 201 || r.status == 200 else { throw CardDAVError.http(r.status, url.absoluteString) }
        return AddressBook(url: url.absoluteString, name: name)
    }

    /// Stores a vCard as <uid>.vcf in the book (new cards only: If-None-Match). Returns its URL.
    @discardableResult
    public func put(vcard: String, uid: String, in book: AddressBook) async throws -> String {
        guard let base = URL(string: book.url) else { throw CardDAVError.http(0, book.url) }
        let safe = uid.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-_.@"))) ?? UUID().uuidString
        let target = base.appendingPathComponent("\(safe).vcf")
        let r = try await mapped { try await dav.send("PUT", target, body: vcard, headers: ["Content-Type": "text/vcard; charset=utf-8", "If-None-Match": "*"]) }
        guard (200...299).contains(r.status) else { throw CardDAVError.http(r.status, target.absoluteString) }
        return target.absoluteString
    }

    /// Deletes a whole address book (used to clean up test books).
    public func deleteAddressBook(_ book: AddressBook) async throws {
        guard let url = URL(string: book.url) else { return }
        let r = try await mapped { try await dav.send("DELETE", url) }
        guard (200...299).contains(r.status) || r.status == 404 else { throw CardDAVError.http(r.status, book.url) }
    }

    /// CalDAV transport errors reported in contacts terms.
    private func mapped<T>(_ body: () async throws -> T) async throws -> T {
        do {
            return try await body()
        } catch let e as CalDAVError {
            switch e {
            case .http(let code, let url): throw CardDAVError.http(code, url)
            case .discoveryFailed(let m): throw CardDAVError.discoveryFailed(m)
            case .conflict: throw e
            }
        }
    }
}
