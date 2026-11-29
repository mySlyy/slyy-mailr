import Foundation

/// A record of one of several accounts in the merged calendar and contacts: `accountID` says whose it is.
/// It is set when the record is loaded (by CalendarService / ContactsService) and never written into iCalendar or vCard.
public protocol AccountScoped {
    var accountID: UUID? { get set }
}

extension CalendarEvent: AccountScoped {}
extension CalendarTask: AccountScoped {}
extension CalDAVCalendar: AccountScoped {}
extension Contact: AccountScoped {}

/// Merging and filtering the calendars and contacts of several accounts.
public enum AccountScope {
    /// A key that stays unique across accounts for something at `url`: two accounts can have a calendar at the same
    /// URL (a shared login) or the same path on other hosts. Untagged records keep the bare URL.
    public static func key(_ account: UUID?, _ url: String) -> String { prefix(account) + url }

    /// What `key` puts before a URL or UID: "<uuid> " for a tagged record, nothing for an untagged one.
    public static func prefix(_ account: UUID?) -> String { account.map { $0.uuidString + " " } ?? "" }

    /// The records marked as the account's.
    public static func tag<T: AccountScoped>(_ list: [T], _ account: UUID?) -> [T] {
        list.map { var r = $0; r.accountID = account; return r }
    }

    /// One merged list from per-account loads, grouped in the order of `accounts` (each account's own order kept):
    /// the records of an account in `fresh` replace its old ones (and are tagged with it); an account missing from
    /// `fresh` (its load failed) keeps what it had; records of accounts not in `accounts` (removed) are dropped.
    public static func merge<T: AccountScoped>(_ old: [T], fresh: [UUID: [T]], accounts: [UUID]) -> [T] {
        accounts.flatMap { id in fresh[id].map { tag($0, id) } ?? old.filter { $0.accountID == id } }
    }

    /// Merged events by start (ties: by id, so the order is stable whatever account answered first).
    public static func mergeEvents(_ old: [CalendarEvent], fresh: [UUID: [CalendarEvent]], accounts: [UUID]) -> [CalendarEvent] {
        merge(old, fresh: fresh, accounts: accounts).sorted { ($0.start, $0.id) < ($1.start, $1.id) }
    }

    /// Merged tasks by due date, as CalendarService lists them.
    public static func mergeTasks(_ old: [CalendarTask], fresh: [UUID: [CalendarTask]], accounts: [UUID]) -> [CalendarTask] {
        merge(old, fresh: fresh, accounts: accounts).sorted { ($0.due, $0.id) < ($1.due, $1.id) }
    }

    /// Merged contacts, newest first (`Contact.sortedByNewest`).
    public static func mergeContacts(_ old: [Contact], fresh: [UUID: [Contact]], accounts: [UUID]) -> [Contact] {
        Contact.sortedByNewest(merge(old, fresh: fresh, accounts: accounts))
    }

    /// Whether a record shows when the accounts in `hidden` are switched off (untagged records always show).
    public static func shows(_ account: UUID?, hiding hidden: Set<UUID>) -> Bool {
        account.map { !hidden.contains($0) } ?? true
    }

    /// The records of the accounts not in `hidden` (empty: all).
    public static func shown<T: AccountScoped>(_ list: [T], hiding hidden: Set<UUID>) -> [T] {
        hidden.isEmpty ? list : list.filter { shows($0.accountID, hiding: hidden) }
    }

    /// Only one account's records; nil: every account's.
    public static func only<T: AccountScoped>(_ list: [T], account: UUID?) -> [T] {
        guard let account else { return list }
        return list.filter { $0.accountID == account }
    }
}
