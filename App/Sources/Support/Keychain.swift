import Foundation
import SlyyMailKit
import Security
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Account passwords in the system Keychain (never in UserDefaults or files).
enum Keychain {
    static let service = "ai.slyy.mailr"

    private static func baseQuery(_ account: UUID) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account.uuidString,
        ]
    }

    /// Updates the stored password in place (a failure leaves the old one working), or adds it when there is none.
    static func setPassword(_ password: String, for account: UUID) throws {
        let query = baseQuery(account)
        let value: [String: Any] = [kSecValueData as String: Data(password.utf8), kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock]
        var status = SecItemUpdate(query as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound { status = SecItemAdd(query.merging(value) { $1 } as CFDictionary, nil) }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    static func password(for account: UUID) -> String? {
        var query = baseQuery(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete(for account: UUID) {
        SecItemDelete(baseQuery(account) as CFDictionary)
    }

    struct KeychainError: LocalizedError {
        let status: OSStatus
        var errorDescription: String? { "Keychain error \(status)" }
    }
}

/// Recipients I've written to or received from, for address autocomplete. Kept in first-seen order (the order
/// suggestions rank them in), at most `limit` of them: past it the ones seen longest ago go. Written to disk at most
/// every `writeDelay` seconds, and when the app quits or goes to the background.
@MainActor
final class ContactsStore {
    private(set) var contacts: [EmailAddress] = []
    /// Position in `contacts` by address id (lowercased address).
    private var index: [String: Int] = [:]
    /// When each contact was last met, as a counter (higher: more recent), by address id; in `contacts-seen.json`.
    private var lastSeen: [String: Int] = [:]
    private var tick = 0
    private let url: URL
    private var seenURL: URL { url.deletingLastPathComponent().appendingPathComponent("contacts-seen.json") }
    let limit: Int
    private let writeDelay: TimeInterval
    /// Something new to write (a contact, a name, a newer last-seen); `flush` writes it.
    private var dirty = false
    private var writeTask: Task<Void, Never>?

    init(url: URL? = nil, limit: Int = 5000, writeDelay: TimeInterval = 2) {
        if let url {
            self.url = url
        } else {
            let dir = DraftJournal.appFolder
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            self.url = dir.appendingPathComponent("contacts.json")
        }
        self.limit = limit
        self.writeDelay = writeDelay
        if let data = try? Data(contentsOf: self.url), let list = try? JSONDecoder().decode([EmailAddress].self, from: data) {
            contacts = list
        }
        if let data = try? Data(contentsOf: seenURL), let s = try? JSONDecoder().decode([String: Int].self, from: data) {
            lastSeen = s
            tick = (s.values.max() ?? 0) + 1
        }
        reindex()
        // Contacts of the last `writeDelay` seconds reach the disk before the app ends.
        #if os(macOS)
        let names = [NSApplication.willTerminateNotification]
        #else
        let names = [UIApplication.didEnterBackgroundNotification, UIApplication.willTerminateNotification]
        #endif
        for name in names {
            _ = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.flush() }
            }
        }
    }

    private func reindex() {
        index = [:]
        index.reserveCapacity(contacts.count)
        for (i, c) in contacts.enumerated() where index[c.id] == nil { index[c.id] = i }
    }

    func add(_ addresses: [EmailAddress]) {
        var added = false, named = false
        for a in addresses where a.isValid {
            let id = a.id
            if lastSeen[id] != tick { lastSeen[id] = tick; dirty = true }
            if let i = index[id] {
                if contacts[i].name.isEmpty && !a.name.isEmpty { contacts[i].name = a.name; named = true }
            } else {
                index[id] = contacts.count
                contacts.append(a)
                added = true
            }
        }
        tick += 1
        if added, contacts.count > limit { prune() }
        // A newer last-seen alone waits for the next change or the app's end; it only matters for pruning.
        if added || named { dirty = true; scheduleWrite() }
    }

    /// Keeps the `limit` contacts seen most recently, in their order (ties: the ones added first go first).
    private func prune() {
        let order = contacts.indices.sorted { (lastSeen[contacts[$0].id] ?? -1, $0) < (lastSeen[contacts[$1].id] ?? -1, $1) }
        let drop = Set(order.prefix(contacts.count - limit))
        let kept = contacts.indices.filter { !drop.contains($0) }.map { contacts[$0] }
        for i in drop { lastSeen.removeValue(forKey: contacts[i].id) }
        contacts = kept
        reindex()
    }

    private func scheduleWrite() {
        guard writeTask == nil else { return }
        writeTask = Task { [weak self, writeDelay] in
            try? await Task.sleep(nanoseconds: UInt64(writeDelay * 1_000_000_000))
            guard !Task.isCancelled else { return } // flushed already
            self?.flush()
        }
    }

    /// Writes what changed now (the delayed write, app quit or background).
    func flush() {
        writeTask?.cancel()
        writeTask = nil
        guard dirty else { return }
        dirty = false
        if let data = try? JSONEncoder().encode(contacts) { try? data.write(to: url, options: .atomic) }
        if let data = try? JSONEncoder().encode(lastSeen) { try? data.write(to: seenURL, options: .atomic) }
    }

    /// Addresses from the server's address books (CardDAV), kept in memory only: replaced on each load,
    /// so contacts deleted on the server stop being suggested.
    private(set) var directory: [EmailAddress] = []

    func setDirectory(_ addresses: [EmailAddress]) {
        var seen = Set<String>()
        directory = addresses.filter { $0.isValid && seen.insert($0.id).inserted }
    }

    func suggestions(for query: String, limit: Int = 6) -> [EmailAddress] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard q.count >= 1 else { return [] }
        let folded = q.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        var hits = contacts.filter { $0.address.lowercased().contains(q) || $0.name.lowercased().contains(q) }
        if hits.count < limit {
            // Address-book entries: names match without accents too ("muller" finds "Müller").
            let known = Set(hits.map(\.id))
            hits += directory.filter { a in
                !known.contains(a.id) && (a.address.lowercased().contains(q)
                    || a.name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).contains(folded))
            }
        }
        return Array(hits.prefix(limit))
    }
}
