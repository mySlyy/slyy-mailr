import XCTest
@testable import SlyyMailKit

/// Merged calendars and contacts of several accounts: records tagged by account, keys unique, merged and filtered by account.
final class MergedAccountsTests: XCTestCase {
    let a = UUID()
    let b = UUID()

    func event(_ uid: String, at minutes: Double, account: UUID?, calendar: String = "https://dav.example.org/u/cal/") -> CalendarEvent {
        let start = Date(timeIntervalSince1970: 1_800_000_000 + minutes * 60)
        var e = CalendarEvent(uid: uid, summary: uid, start: start, end: start.addingTimeInterval(1800))
        e.calendarURL = calendar
        e.accountID = account
        return e
    }

    func contact(_ name: String, account: UUID?, id: String? = nil, revision: Double? = nil) -> Contact {
        var c = Contact(id: id ?? "https://dav.example.org/u/book/\(name).vcf")
        c.fullName = name
        c.accountID = account
        c.revision = revision.map { Date(timeIntervalSince1970: $0) }
        return c
    }

    func testKeysAreUniqueAcrossAccounts() {
        // The same calendar URL in two accounts (a shared login, or the same path on another host): two calendars.
        var ca = CalDAVCalendar(url: "https://dav.example.org/u/cal/", name: "Kalender", color: nil, ctag: nil, isReadOnly: false)
        var cb = ca
        XCTAssertEqual(ca.id, ca.url, "untagged (single account, samples): the URL as before")
        ca.accountID = a
        cb.accountID = b
        XCTAssertNotEqual(ca.id, cb.id)
        XCTAssertEqual(AccountScope.key(a, ca.url), ca.id)

        // An invitation between two of my accounts: one UID in both calendars, two records.
        let ea = event("same-uid", at: 0, account: a)
        let eb = event("same-uid", at: 0, account: b)
        XCTAssertNotEqual(ea.id, eb.id)
        XCTAssertEqual(ea.calendarKey, ca.id, "an event finds its own account's calendar")
        XCTAssertEqual(eb.calendarKey, cb.id)
        XCTAssertEqual(event("x", at: 0, account: nil).id, "x", "untagged ids unchanged")

        var ta = CalendarTask(uid: "t", summary: "T", due: Date())
        var tb = ta
        XCTAssertEqual(ta.id, "t")
        ta.accountID = a
        tb.accountID = b
        XCTAssertNotEqual(ta.id, tb.id)

        let k1 = contact("Anna", account: a), k2 = contact("Anna", account: b)
        XCTAssertEqual(k1.id, k2.id, "the card's own id (its URL) is untouched")
        XCTAssertNotEqual(k1.key, k2.key)
        XCTAssertEqual(contact("Anna", account: nil).key, k1.id)
    }

    func testMergeReplacesLoadedAccountsKeepsFailedOnesAndDropsRemovedOnes() {
        let removed = UUID()
        let old = [event("a-old", at: 10, account: a), event("b-old", at: 5, account: b), event("gone", at: 1, account: removed)]
        // Account a loaded again (untagged as a server returns them: merge tags them); b failed this time.
        let fresh: [UUID: [CalendarEvent]] = [a: [event("a-new2", at: 30, account: nil), event("a-new1", at: 0, account: nil)]]
        let merged = AccountScope.mergeEvents(old, fresh: fresh, accounts: [a, b])
        XCTAssertEqual(merged.map(\.uid), ["a-new1", "b-old", "a-new2"], "by start; b keeps what it had; a's old one replaced")
        XCTAssertEqual(merged.map(\.accountID), [a, b, a], "every record tagged with its account")
        XCTAssertFalse(merged.contains { $0.uid == "gone" }, "a removed account's records go")

        // Same start in two accounts: a stable order whichever account answered first.
        let tie1 = AccountScope.mergeEvents([], fresh: [a: [event("x", at: 0, account: nil)], b: [event("y", at: 0, account: nil)]], accounts: [a, b])
        let tie2 = AccountScope.mergeEvents([], fresh: [b: [event("y", at: 0, account: nil)], a: [event("x", at: 0, account: nil)]], accounts: [b, a])
        XCTAssertEqual(tie1.map(\.id), tie2.map(\.id))

        // Calendars: grouped in account order, each account's own order kept.
        let cal = { (name: String) in CalDAVCalendar(url: "https://dav.example.org/\(name)/", name: name, color: nil, ctag: nil, isReadOnly: false) }
        let calendars = AccountScope.merge([CalDAVCalendar](), fresh: [b: [cal("b2"), cal("b1")], a: [cal("a1")]], accounts: [a, b])
        XCTAssertEqual(calendars.map(\.name), ["a1", "b2", "b1"])
        XCTAssertEqual(calendars.map(\.accountID), [a, b, b])

        // Tasks: by due date.
        var t1 = CalendarTask(uid: "t1", summary: "1", due: Date(timeIntervalSince1970: 200))
        let t2 = CalendarTask(uid: "t2", summary: "2", due: Date(timeIntervalSince1970: 100))
        t1.accountID = b
        let tasks = AccountScope.mergeTasks([t1], fresh: [a: [t2]], accounts: [a, b])
        XCTAssertEqual(tasks.map(\.uid), ["t2", "t1"])
        XCTAssertEqual(tasks.map(\.accountID), [a, b])
    }

    func testMergedContactsNewestFirstEvenWithOneCardInTwoAccounts() {
        // Two accounts sharing a DAV login see the same card (same id): both kept, no crash, told apart by key.
        let shared = "https://dav.example.org/u/book/same.vcf"
        let fresh: [UUID: [Contact]] = [
            a: [contact("Zoe", account: nil, id: shared), contact("Old", account: nil, revision: 100)],
            b: [contact("Zoe", account: nil, id: shared), contact("New", account: nil, revision: 300), contact("Mid", account: nil, revision: 200)],
        ]
        let merged = AccountScope.mergeContacts([], fresh: fresh, accounts: [a, b])
        XCTAssertEqual(merged.map(\.displayName), ["New", "Mid", "Old", "Zoe", "Zoe"], "newest first (REV), then by name")
        XCTAssertEqual(Set(merged.map(\.key)).count, merged.count, "keys unique across accounts")
        XCTAssertEqual(merged.first?.accountID, b)
    }

    func testFilterByAccount() {
        let list = [event("a", at: 0, account: a), event("b", at: 1, account: b), event("sample", at: 2, account: nil)]
        XCTAssertEqual(AccountScope.shown(list, hiding: []).map(\.uid), ["a", "b", "sample"], "nothing hidden: all")
        XCTAssertEqual(AccountScope.shown(list, hiding: [b]).map(\.uid), ["a", "sample"], "untagged records always show")
        XCTAssertEqual(AccountScope.only(list, account: nil).map(\.uid), ["a", "b", "sample"], "nil: every account")
        XCTAssertEqual(AccountScope.only(list, account: a).map(\.uid), ["a"])
        XCTAssertTrue(AccountScope.shows(nil, hiding: [a, b]))
        XCTAssertFalse(AccountScope.shows(a, hiding: [a]))
    }

    func testContactSearchAlsoMatchesTheAccountLabel() {
        var c = contact("Jürgen Müller", account: a)
        c.emails = [Contact.Value(value: "j@example.com")]
        XCTAssertTrue(c.matches("privat muller", alsoIn: ["Privat"]), "every word somewhere: one in the label")
        XCTAssertFalse(c.matches("privat muller"), "without the label")
        XCTAssertFalse(c.matches("arbeit muller", alsoIn: ["Privat"]))
    }

    func testAccountIsNeverWrittenAndOldCachesStillDecode() throws {
        var e = event("cache", at: 0, account: a)
        e.organizer = EmailAddress(name: "Me", address: "me@example.com")
        XCTAssertFalse(ICalendarWriter.object(e).contains(a.uuidString), "not in iCalendar")
        var t = CalendarTask(uid: "t", summary: "T", due: Date())
        t.accountID = a
        XCTAssertFalse(ICalendarWriter.object(t).contains(a.uuidString))

        // JSON written before records had an account (no accountID key) decodes, untagged.
        func withoutAccount<T: Encodable>(_ value: T) throws -> Data {
            var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any])
            json["accountID"] = nil
            return try JSONSerialization.data(withJSONObject: json)
        }
        XCTAssertNil(try JSONDecoder().decode(CalendarEvent.self, from: withoutAccount(e)).accountID)
        XCTAssertNil(try JSONDecoder().decode(CalendarTask.self, from: withoutAccount(t)).accountID)
        XCTAssertNil(try JSONDecoder().decode(Contact.self, from: withoutAccount(contact("C", account: a))).accountID)
        XCTAssertNil(try JSONDecoder().decode(CalDAVCalendar.self, from: withoutAccount(CalDAVCalendar(url: "u", name: "n", color: nil, ctag: nil, isReadOnly: false))).accountID)
        // And a tagged record round-trips with its account.
        let back = try JSONDecoder().decode(CalendarEvent.self, from: JSONEncoder().encode(e))
        XCTAssertEqual(back.accountID, a)
    }
}
