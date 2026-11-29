import XCTest
@testable import SlyyMailKit
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class VCardTests: XCTestCase {
    func testFoldedLinesMultipleValuesUmlautsAndEscapes() throws {
        let text = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:abc-123\r\nFN:Jürgen Müller-Lüdenscheidt\r\nN:Müller-Lüdenscheidt;Jürgen;;Dr.;\r\n"
            + "ORG:Müller\\, Söhne & Co. KG;Vertrieb;Außendienst\r\nTITLE:Geschäftsführer\r\n"
            + "EMAIL;TYPE=INTERNET;TYPE=WORK:juergen@mueller-soehne.de\r\nitem1.EMAIL;type=INTERNET,HOME,pref:j.mueller@\r\n example.org\r\n"
            + "TEL;TYPE=WORK,VOICE:+49 30 1234\r\n 567\r\nTEL;TYPE=CELL:0171 2345678\r\n"
            + "ADR;TYPE=WORK:;;Königstraße 1;Düsseldorf;NRW;40212;Deutschland\r\n"
            + "NOTE:Erste Zeile\\nzweite Zeile\\, mit Komma\\; und Semikolon\r\nBDAY:1970-04-12\r\nURL:https://example.org/a:b\r\nEND:VCARD\r\n"
        let c = try XCTUnwrap(VCard.parseOne(text))
        XCTAssertEqual(c.uid, "abc-123")
        XCTAssertEqual(c.id, "abc-123")
        XCTAssertEqual(c.fullName, "Jürgen Müller-Lüdenscheidt")
        XCTAssertEqual(c.familyName, "Müller-Lüdenscheidt")
        XCTAssertEqual(c.givenName, "Jürgen")
        XCTAssertEqual(c.prefix, "Dr.")
        XCTAssertEqual(c.organization, "Müller, Söhne & Co. KG")
        XCTAssertEqual(c.department, "Vertrieb, Außendienst")
        XCTAssertEqual(c.title, "Geschäftsführer")
        XCTAssertEqual(c.emails.map(\.value), ["juergen@mueller-soehne.de", "j.mueller@example.org"], "folded line joined, group prefix dropped")
        XCTAssertEqual(c.emails[0].label, "work")
        XCTAssertEqual(c.emails[1].types, ["internet", "home", "pref"])
        XCTAssertEqual(c.primaryEmail, "j.mueller@example.org", "PREF wins")
        XCTAssertEqual(c.phones.map(\.value), ["+49 30 1234567", "0171 2345678"])
        XCTAssertEqual(c.phones.map(\.label), ["work", "cell"])
        XCTAssertEqual(c.addresses.first?.lines, ["Königstraße 1", "40212 Düsseldorf", "NRW", "Deutschland"])
        XCTAssertEqual(c.note, "Erste Zeile\nzweite Zeile, mit Komma; und Semikolon")
        XCTAssertEqual(c.birthdayComponents, DateComponents(year: 1970, month: 4, day: 12))
        XCTAssertEqual(c.urls.first?.value, "https://example.org/a:b")
        XCTAssertEqual(c.displayName, "Jürgen Müller-Lüdenscheidt")
    }

    func testVCard4AndQuotedPrintable21() throws {
        let v4 = """
        BEGIN:VCARD
        VERSION:4.0
        UID:urn:uuid:4fbe8971-0bc3-424c-9c26-36c3e1eff6b1
        N:Østergaard;Åse;;;
        EMAIL;TYPE="work,pref";PREF=1:aase@example.dk
        TEL;VALUE=uri;TYPE="voice,home":tel:+45-1234-5678
        BDAY:--0203
        PHOTO:data:image/png;base64,iVBORw0KGgo=
        END:VCARD
        """
        let c = try XCTUnwrap(VCard.parseOne(v4))
        XCTAssertEqual(c.uid, "4fbe8971-0bc3-424c-9c26-36c3e1eff6b1")
        XCTAssertEqual(c.displayName, "Åse Østergaard", "no FN: built from N")
        XCTAssertEqual(c.emails.first?.types, ["work", "pref"])
        XCTAssertEqual(c.phones.first?.value, "+45-1234-5678")
        XCTAssertEqual(c.phones.first?.label, "home")
        XCTAssertEqual(c.birthdayComponents, DateComponents(month: 2, day: 3))
        XCTAssertEqual(c.photo, Data(base64Encoded: "iVBORw0KGgo="))

        let v21 = "BEGIN:VCARD\r\nVERSION:2.1\r\nN;CHARSET=UTF-8;ENCODING=QUOTED-PRINTABLE:Gr=C3=BC=C3=9Fer;J=C3=B6rg\r\n"
            + "NOTE;ENCODING=QUOTED-PRINTABLE;CHARSET=ISO-8859-1:Stra=DFe=0D=0Aund =\r\nweiter\r\nTEL;WORK;VOICE:089 123\r\nEND:VCARD\r\n"
        let old = try XCTUnwrap(VCard.parseOne(v21))
        XCTAssertEqual(old.familyName, "Grüßer")
        XCTAssertEqual(old.givenName, "Jörg")
        XCTAssertEqual(old.note, "Straße\r\nund weiter", "soft line break joined, Latin-1 decoded")
        XCTAssertEqual(old.phones.first?.types, ["work", "voice"])
    }

    func testDisplayNameFallbacksAndSeveralCards() {
        let text = """
        BEGIN:VCARD
        VERSION:3.0
        ORG:ACME GmbH
        EMAIL:info@acme.example
        END:VCARD
        BEGIN:VCARD
        VERSION:3.0
        EMAIL:nobody@example.org
        END:VCARD
        BEGIN:VCARD
        VERSION:3.0
        FN:
        N:;;;;
        END:VCARD
        """
        let list = VCard.parse(text)
        XCTAssertEqual(list.map(\.displayName), ["ACME GmbH", "nobody@example.org", ""])
        XCTAssertEqual(list[1].emailAddresses, [EmailAddress(name: "", address: "nobody@example.org")], "no name repeated as the address")
        XCTAssertEqual(list[0].emailAddresses, [EmailAddress(name: "ACME GmbH", address: "info@acme.example")])
    }

    func testSearchAndSorting() {
        var a = Contact(id: "a")
        a.fullName = "Jürgen Müller"
        a.organization = "Bäckerei Schön"
        a.phones = [.init(value: "+49 (30) 123-456", types: ["work"])]
        var b = Contact(id: "b")
        b.fullName = "anna Zeller"
        b.emails = [.init(value: "anna@zeller.example")]
        var c = Contact(id: "c")
        c.fullName = "Émile Ångström"
        let nameless = Contact(id: "d")
        XCTAssertTrue(a.matches("muller"))
        XCTAssertTrue(a.matches("JÜRGEN backerei"))
        XCTAssertTrue(a.matches("30123"))
        XCTAssertTrue(a.matches("123-456"))
        XCTAssertFalse(a.matches("zeller"))
        XCTAssertTrue(b.matches("zeller.example"))
        XCTAssertTrue(c.matches("emile angstrom"))
        XCTAssertTrue(nameless.matches("  "))
        XCTAssertEqual(Contact.sortedByName([nameless, b, a, c]).map(\.id), ["b", "c", "a", "d"])
    }
}

/// Serves scripted DAV answers by method and path, and records the requests.
final class DAVStubProtocol: URLProtocol {
    nonisolated(unsafe) static var routes: [String: (Int, [String: String], String)] = [:]
    nonisolated(unsafe) static var log: [String] = []

    static func key(_ method: String, _ path: String) -> String {
        var p = path
        while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        return "\(method) \(p)"
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        let k = DAVStubProtocol.key(request.httpMethod ?? "GET", url.path)
        DAVStubProtocol.log.append(k)
        let (status, headers, body) = DAVStubProtocol.routes[k] ?? (404, [:], "")
        let resp = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers.merging(["Content-Type": "application/xml"]) { a, _ in a })!
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class CardDAVDiscoveryTests: XCTestCase {
    override func tearDown() {
        DAVStubProtocol.routes = [:]
        DAVStubProtocol.log = []
    }

    func client(_ base: String) -> CardDAVClient {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [DAVStubProtocol.self]
        return CardDAVClient(dav: CalDAVClient(baseURL: URL(string: base)!, username: "u@example.de", password: "pw", configuration: cfg))
    }

    static func multistatus(_ responses: String) -> String {
        #"<?xml version="1.0" encoding="utf-8"?><D:multistatus xmlns:D="DAV:" xmlns:C="urn:ietf:params:xml:ns:carddav" xmlns:x="http://calendarserver.org/ns/">"#
            + responses + "</D:multistatus>"
    }

    static func ok(_ href: String, _ props: String) -> String {
        "<D:response><D:href>\(href)</D:href><D:propstat><D:prop>\(props)</D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>"
    }

    /// SOGo as mailcow serves it: /.well-known/carddav redirects to /SOGo/dav/, the principal names the home
    /// (…/Contacts/) with "personal" and "collected" books; "collected" is empty.
    func scriptSOGo() {
        let user = "/SOGo/dav/u%40example.de/"
        let card1 = "BEGIN:VCARD\nVERSION:3.0\nUID:1\nFN:Zoë Zander\nEMAIL;TYPE=work:zoe@example.de\nEND:VCARD"
        let card2 = "BEGIN:VCARD\nVERSION:3.0\nUID:2\nN:Ärmel;Anton;;;\nTEL;TYPE=cell:0170 1\nEND:VCARD"
        DAVStubProtocol.routes = [
            DAVStubProtocol.key("PROPFIND", "/.well-known/carddav"): (301, ["Location": "/SOGo/dav/"], ""),
            DAVStubProtocol.key("PROPFIND", "/SOGo/dav/"): (207, [:], Self.multistatus(Self.ok("/SOGo/dav/", "<D:current-user-principal><D:href>\(user)</D:href></D:current-user-principal>"))),
            DAVStubProtocol.key("PROPFIND", "/SOGo/dav/u@example.de/"): (207, [:], Self.multistatus(Self.ok(user, "<C:addressbook-home-set><D:href>\(user)Contacts/</D:href></C:addressbook-home-set>"))),
            DAVStubProtocol.key("PROPFIND", "/SOGo/dav/u@example.de/Contacts/"): (207, [:], Self.multistatus(
                Self.ok("\(user)Contacts/", "<D:resourcetype><D:collection/></D:resourcetype>")
                + Self.ok("\(user)Contacts/personal/", "<D:resourcetype><D:collection/><C:addressbook/></D:resourcetype><D:displayname>Personal Address Book</D:displayname><x:getctag>7</x:getctag>")
                + Self.ok("\(user)Contacts/collected/", "<D:resourcetype><D:collection/><C:addressbook/></D:resourcetype><D:displayname>Collected Address Book</D:displayname>")
            )),
            DAVStubProtocol.key("REPORT", "/SOGo/dav/u@example.de/Contacts/personal/"): (207, [:], Self.multistatus(
                Self.ok("\(user)Contacts/personal/1.vcf", "<D:getetag>\"e1\"</D:getetag><C:address-data>\(card1)</C:address-data>")
                + Self.ok("\(user)Contacts/personal/2.vcf", "<D:getetag>\"e2\"</D:getetag><C:address-data>\(card2)</C:address-data>")
            )),
            DAVStubProtocol.key("REPORT", "/SOGo/dav/u@example.de/Contacts/collected/"): (207, [:], Self.multistatus("")),
            DAVStubProtocol.key("PROPFIND", "/SOGo/dav/u@example.de/Contacts/collected/"): (207, [:], Self.multistatus(
                Self.ok("\(user)Contacts/collected/", "<D:resourcetype><D:collection/><C:addressbook/></D:resourcetype>")
            )),
        ]
    }

    func testDiscoversSOGoAddressBooksFromTheHostsWellKnownURL() async throws {
        scriptSOGo()
        let c = client("https://mail.example.de/SOGo/dav/")
        let home = try await c.discover()
        XCTAssertEqual(home.absoluteString, "https://mail.example.de/SOGo/dav/u%40example.de/Contacts/")
        let books = try await c.addressBooks()
        XCTAssertEqual(books.map(\.name), ["Personal Address Book", "Collected Address Book"])
        XCTAssertEqual(books.first?.ctag, "7")
        XCTAssertEqual(DAVStubProtocol.log.first, DAVStubProtocol.key("PROPFIND", "/.well-known/carddav"))

        let service = ContactsService(account: AccountSettings(email: "u@example.de", imap: ServerEndpoint(host: "x", port: 993, security: .tls),
                                                              smtp: ServerEndpoint(host: "x", port: 587, security: .startTLS), caldavURL: "https://mail.example.de/"),
                                      client: c)
        let all = try await service.contacts()
        XCTAssertEqual(all.map(\.displayName), ["Anton Ärmel", "Zoë Zander"], "both books, sorted by name")
        XCTAssertEqual(all.last?.href, "https://mail.example.de/SOGo/dav/u%40example.de/Contacts/personal/1.vcf")
        XCTAssertEqual(all.last?.id, all.last?.href)
        XCTAssertEqual(all.last?.etag, "\"e1\"")
        XCTAssertEqual(all.first?.addressBookURL, "https://mail.example.de/SOGo/dav/u%40example.de/Contacts/personal/")
        XCTAssertTrue(DAVStubProtocol.log.contains(DAVStubProtocol.key("PROPFIND", "/SOGo/dav/u@example.de/Contacts/collected/")), "empty query answer double-checked by listing")
    }

    func testFallsBackToTheBaseURLWithoutWellKnown() async throws {
        scriptSOGo()
        DAVStubProtocol.routes[DAVStubProtocol.key("PROPFIND", "/.well-known/carddav")] = nil
        let c = client("https://mail.example.de/SOGo/dav/")
        let home = try await c.discover()
        XCTAssertEqual(home.path, "/SOGo/dav/u@example.de/Contacts")
    }

    func testNoPrincipalIsAContactsError() async {
        DAVStubProtocol.routes = [DAVStubProtocol.key("PROPFIND", "/dav/"): (207, [:], Self.multistatus(Self.ok("/dav/", "")))]
        let c = client("https://mail.example.de/dav/")
        do {
            _ = try await c.discover()
            XCTFail("discovery should fail")
        } catch let e as CardDAVError {
            guard case .discoveryFailed = e else { return XCTFail("unexpected \(e)") }
        } catch {
            XCTFail("unexpected \(error)")
        }
    }

    func testCalDAVDiscoveryUnchanged() async throws {
        let user = "/SOGo/dav/u%40example.de/"
        DAVStubProtocol.routes = [
            DAVStubProtocol.key("PROPFIND", "/.well-known/caldav"): (301, ["Location": "/SOGo/dav/"], ""),
            DAVStubProtocol.key("PROPFIND", "/SOGo/dav/"): (207, [:], Self.multistatus(Self.ok("/SOGo/dav/", "<D:current-user-principal><D:href>\(user)</D:href></D:current-user-principal>"))),
            DAVStubProtocol.key("PROPFIND", "/SOGo/dav/u@example.de/"): (207, [:], Self.multistatus(Self.ok(user, #"<c:calendar-home-set xmlns:c="urn:ietf:params:xml:ns:caldav"><D:href>\#(user)Calendar/</D:href></c:calendar-home-set>"#))),
        ]
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [DAVStubProtocol.self]
        let cal = CalDAVClient(baseURL: URL(string: "https://mail.example.de/")!, username: "u", password: "p", configuration: cfg)
        let home = try await cal.discover()
        XCTAssertEqual(home.absoluteString, "https://mail.example.de/SOGo/dav/u%40example.de/Calendar/")
        // A base with a path skips the well-known URL, as before.
        DAVStubProtocol.log = []
        let cal2 = CalDAVClient(baseURL: URL(string: "https://mail.example.de/SOGo/dav/")!, username: "u", password: "p", configuration: cfg)
        _ = try await cal2.discover()
        XCTAssertFalse(DAVStubProtocol.log.contains(DAVStubProtocol.key("PROPFIND", "/.well-known/caldav")))
    }
}

/// Against the local Radicale (Tools/dev-servers), as r8@example.com: an address book made for the run, two cards, deleted after.
final class CardDAVIntegrationTests: XCTestCase {
    func testAddressBookRoundTripOnRadicale() async throws {
        let me = try TestAccount.local("r8@example.com")
        let client = CardDAVClient(baseURL: try XCTUnwrap(URL(string: me.settings.caldavURL)), username: me.settings.username, password: me.password)
        let calendarHome = try await me.caldav().discover()
        XCTAssertEqual(calendarHome.path, "/r8@example.com", "CalDAV discovery unchanged")
        let book = try await client.makeAddressBook(name: me.tagged("contacts"))
        var failure: Error?
        do {
            let card1 = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:\(me.token)-1\r\nFN:Jürgen Müller\r\nN:Müller;Jürgen;;;\r\nORG:Müller\\, Söhne GmbH\r\n"
                + "EMAIL;TYPE=WORK:juergen@example.com\r\nEMAIL;TYPE=HOME:j.m@example.org\r\nTEL;TYPE=CELL:+49 170 1234567\r\n"
                + "NOTE:Eine sehr lange Notiz\\, die gefaltet wird\\, weil sie länger als fünfundsiebzig Zeichen ist und w\r\n eiter geht.\r\nEND:VCARD\r\n"
            let card2 = "BEGIN:VCARD\r\nVERSION:4.0\r\nUID:\(me.token)-2\r\nFN:Anna Äbischer\r\nEMAIL:anna@example.com\r\nEND:VCARD\r\n"
            try await client.put(vcard: card1, uid: "\(me.token)-1", in: book)
            try await client.put(vcard: card2, uid: "\(me.token)-2", in: book)

            let fresh = CardDAVClient(baseURL: try XCTUnwrap(URL(string: me.settings.caldavURL)), username: me.settings.username, password: me.password)
            let books = try await fresh.addressBooks()
            let found = try XCTUnwrap(books.first { $0.url == book.url }, "the new book is discovered")
            XCTAssertEqual(found.name, me.tagged("contacts"))

            let service = ContactsService(account: me.settings, password: me.password)
            let all = try await service.contacts().filter { $0.addressBookURL == book.url }
            XCTAssertEqual(all.map(\.displayName), ["Anna Äbischer", "Jürgen Müller"])
            let j = try XCTUnwrap(all.last)
            XCTAssertEqual(j.organization, "Müller, Söhne GmbH")
            XCTAssertEqual(j.emails.map(\.value), ["juergen@example.com", "j.m@example.org"])
            XCTAssertEqual(j.phones.first?.label, "cell")
            XCTAssertTrue(j.note.hasSuffix("und weiter geht."), j.note)
            XCTAssertNotNil(j.etag)
        } catch {
            failure = error
        }
        try await client.deleteAddressBook(book)
        let after = try await client.addressBooks()
        XCTAssertFalse(after.contains { $0.url == book.url }, "the test book is gone")
        if let failure { throw failure }
    }
}

/// "Add to address book" from a mail's sender: the vCard written, and stored on the server.
final class AddContactTests: XCTestCase {
    func testVCardForAnAddress() throws {
        let card = VCard.make(name: "Erni Silvan", email: "s.erni@siegrist-elektro.ch", uid: "u1")
        let c = try XCTUnwrap(VCard.parseOne(card))
        XCTAssertEqual(c.displayName, "Erni Silvan")
        XCTAssertEqual(c.emails.map(\.value), ["s.erni@siegrist-elektro.ch"])
        XCTAssertEqual(c.uid, "u1")
        XCTAssertTrue(card.contains("N:Silvan;Erni;;;\r\n"))
        let odd = try XCTUnwrap(VCard.parseOne(VCard.make(name: "Müller, Söhne; GmbH", email: "x@y.de", uid: "u2")))
        XCTAssertEqual(odd.displayName, "Müller, Söhne; GmbH", "commas and semicolons escaped")
        XCTAssertEqual(VCard.parseOne(VCard.make(name: "", email: "x@y.de", uid: "u3"))?.displayName, "x@y.de")
    }

    func testAddStoresTheContactOnTheServer() async throws {
        let me = try TestAccount.local("r8@example.com")
        let client = CardDAVClient(baseURL: try XCTUnwrap(URL(string: me.settings.caldavURL)), username: me.settings.username, password: me.password)
        let book = try await client.makeAddressBook(name: me.tagged("add"))
        defer { Task { try? await client.deleteAddressBook(book) } }
        let service = ContactsService(account: me.settings, client: client)
        let address = EmailAddress(name: "Erni Silvan", address: "s.erni.\(me.token.lowercased())@example.ch")
        let added = try await service.add(address)
        XCTAssertNotNil(added.href)
        let onServer = try await service.contacts()
        XCTAssertTrue(onServer.contains { c in c.emails.contains { $0.value == address.address } && c.displayName == "Erni Silvan" },
                      "a fresh read from the server has it")
    }
}

/// Contacts list: newest first by REV; cards without REV after them, by name.
final class ContactOrderTests: XCTestCase {
    func testRevisionFormats() throws {
        let want = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-29T18:30:00Z"))
        for raw in ["20261129T183000Z", "2026-11-29T18:30:00Z", "2026-11-29T19:30:00+01:00", "2026-11-29T18:30:00.000Z"] {
            XCTAssertEqual(VCard.revisionDate(raw), want, raw)
        }
        XCTAssertNotNil(VCard.revisionDate("2026-11-29"))
        XCTAssertNil(VCard.revisionDate("yesterday"))
    }

    func testNewestFirstThenByName() {
        func card(_ name: String, _ rev: String?) -> Contact {
            VCard.parseOne("BEGIN:VCARD\r\nVERSION:3.0\r\nFN:\(name)\r\n" + (rev.map { "REV:\($0)\r\n" } ?? "") + "END:VCARD\r\n")!
        }
        let list = [card("Bert", nil), card("Anna", "20250101T000000Z"), card("Zoe", "20261129T120000Z"), card("Adam", nil)]
        XCTAssertEqual(Contact.sortedByNewest(list).map(\.displayName), ["Zoe", "Anna", "Adam", "Bert"])
    }

    func testAddedCardCarriesNow() throws {
        let c = try XCTUnwrap(VCard.parseOne(VCard.make(name: "Neu", email: "n@x.de", uid: "u")))
        let rev = try XCTUnwrap(c.revision, "a card added from Mailr carries REV")
        XCTAssertLessThan(abs(rev.timeIntervalSinceNow), 5)
    }
}
