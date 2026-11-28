import Foundation

/// Contacts from the account's CardDAV server (read-only), found on the CalDAV server's host.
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

    /// All contacts of all address books, sorted by name.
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
        return Contact.sortedByName(all)
    }
}
