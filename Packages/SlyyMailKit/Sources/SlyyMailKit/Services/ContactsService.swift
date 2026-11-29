import Foundation

/// Contacts from the account's CardDAV server, found on the CalDAV server's host; new ones can be added.
/// Contacts it returns carry the account's id (`accountID`), for the merged contacts of all accounts.
public actor ContactsService {
    public let account: AccountSettings
    private let carddav: CardDAVClient?
    private(set) var books: [AddressBook] = []

    public init(account: AccountSettings, password: String) {
        self.account = account
        if let url = URL(string: account.caldavURL), !account.caldavURL.isEmpty {
            carddav = CardDAVClient(baseURL: url, username: account.username, password: password)
        } else {
            carddav = nil
        }
    }

    init(account: AccountSettings, client: CardDAVClient?) {
        self.account = account
        self.carddav = client
    }

    /// Whether the account has a DAV server to ask (its CalDAV address).
    public var isAvailable: Bool { carddav != nil }

    public func addressBooks() async throws -> [AddressBook] {
        guard let carddav else { return [] }
        books = try await carddav.addressBooks()
        return books
    }

    /// All contacts of all address books, newest first.
    public func contacts() async throws -> [Contact] {
        guard let carddav else { return [] }
        let list = try await addressBooks()
        var all: [Contact] = []
        try await withThrowingTaskGroup(of: [Contact].self) { group in
            for book in list {
                group.addTask { try await carddav.contacts(in: book) }
            }
            for try await chunk in group { all += chunk }
        }
        return Contact.sortedByNewest(AccountScope.tag(all, account.id))
    }

    /// Stores a new contact for a mail address on the server, in the default address book (SOGo's
    /// "personal", else the first one; a "Contacts" book is made when there is none). Returns it as stored.
    @discardableResult
    public func add(_ address: EmailAddress) async throws -> Contact {
        guard let carddav else { throw CardDAVError.http(0, "no address book server") }
        let list = books.isEmpty ? try await addressBooks() : books
        let book: AddressBook
        if let b = list.first(where: { $0.url.lowercased().contains("/personal") }) ?? list.first {
            book = b
        } else {
            book = try await carddav.makeAddressBook(name: "Contacts")
            books = [book]
        }
        let uid = UUID().uuidString.lowercased()
        let card = VCard.make(name: address.name, email: address.address, uid: uid)
        let url = try await carddav.put(vcard: card, uid: uid, in: book)
        var c = VCard.parseOne(card) ?? Contact(uid: uid)
        c.href = url
        c.addressBookURL = book.url
        c.accountID = account.id
        return c
    }
}
