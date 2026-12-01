import Foundation

/// A settings file (`.slyysettings`): accounts, app preferences, local lists and passwords of one device, to set up
/// another (backlog #200, docs/proposals/settings-transfer.md). v1 is unsealed: the passwords are in clear text, so
/// the app writes the file with owner-only permissions and offers to trash it after importing.
/// No snoozes, no mail: mail, calendars and contacts come from the servers.
public struct SettingsTransfer: Codable, Equatable, Sendable {
    public static let formatName = "slyy-mailr-settings"
    /// Rises only for incompatible changes; new optional fields keep it.
    public static let currentVersion = 1
    /// Larger files are refused (a few KB per account; 5000 recent recipients are about 400 KB).
    public static let maxSize = 5 * 1024 * 1024
    public static let typeIdentifier = "ai.slyy.mailr.settings"
    public static let fileExtension = "slyysettings"

    public var format: String
    public var version: Int
    public var exportedAt: Date
    /// "0.12.18 (812)": shown in the preview.
    public var appVersion: String
    /// "macOS" or "iOS".
    public var platform: String?
    public var payload: Payload

    public struct Payload: Codable, Equatable, Sendable {
        /// Exactly as stored (`accounts.v1`), in list order.
        public var accounts: [AccountSettings]
        /// The account shown on the exporting device.
        public var defaultAccount: UUID?
        public var preferences: Preferences
        public var local: LocalLists
        public var secrets: Secrets?

        public init(accounts: [AccountSettings], defaultAccount: UUID? = nil, preferences: Preferences = Preferences(),
                    local: LocalLists = LocalLists(), secrets: Secrets? = nil) {
            self.accounts = accounts
            self.defaultAccount = defaultAccount
            self.preferences = preferences
            self.local = local
            self.secrets = secrets
        }
    }

    /// App preferences as plain keys (the `UserDefaults` keys of the app). nil = not in the file, left as it is.
    public struct Preferences: Codable, Equatable, Sendable {
        public var threaded: Bool?
        public var bodyZoom: Double?
        public var blueReplies: Bool?
        public var replyColor: String?
        public var autoSave: Bool?
        public var sendDelay: Int?
        public var notifyNewMail: Bool?
        public var hiddenCalendarAccounts: [UUID]?
        /// Keys this version does not know (from a newer Mailr): counted, skipped, mentioned once in the preview.
        public var skippedKeys = 0

        public init(threaded: Bool? = nil, bodyZoom: Double? = nil, blueReplies: Bool? = nil, replyColor: String? = nil,
                    autoSave: Bool? = nil, sendDelay: Int? = nil, notifyNewMail: Bool? = nil, hiddenCalendarAccounts: [UUID]? = nil) {
            self.threaded = threaded
            self.bodyZoom = bodyZoom
            self.blueReplies = blueReplies
            self.replyColor = replyColor
            self.autoSave = autoSave
            self.sendDelay = sendDelay
            self.notifyNewMail = notifyNewMail
            self.hiddenCalendarAccounts = hiddenCalendarAccounts
        }

        enum CodingKeys: String, CodingKey, CaseIterable {
            case threaded, bodyZoom, blueReplies, replyColor, autoSave, sendDelay, notifyNewMail, hiddenCalendarAccounts
        }

        struct AnyKey: CodingKey {
            var stringValue: String
            var intValue: Int? { nil }
            init(stringValue: String) { self.stringValue = stringValue }
            init?(intValue: Int) { nil }
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            // A value of an unexpected type is skipped like an unknown key, not a reason to refuse the whole file.
            threaded = try? c.decodeIfPresent(Bool.self, forKey: .threaded)
            bodyZoom = try? c.decodeIfPresent(Double.self, forKey: .bodyZoom)
            blueReplies = try? c.decodeIfPresent(Bool.self, forKey: .blueReplies)
            replyColor = try? c.decodeIfPresent(String.self, forKey: .replyColor)
            autoSave = try? c.decodeIfPresent(Bool.self, forKey: .autoSave)
            sendDelay = try? c.decodeIfPresent(Int.self, forKey: .sendDelay)
            notifyNewMail = try? c.decodeIfPresent(Bool.self, forKey: .notifyNewMail)
            hiddenCalendarAccounts = try? c.decodeIfPresent([UUID].self, forKey: .hiddenCalendarAccounts)
            let known = Set(CodingKeys.allCases.map(\.stringValue))
            skippedKeys = try decoder.container(keyedBy: AnyKey.self).allKeys.filter { !known.contains($0.stringValue) }.count
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encodeIfPresent(threaded, forKey: .threaded)
            try c.encodeIfPresent(bodyZoom, forKey: .bodyZoom)
            try c.encodeIfPresent(blueReplies, forKey: .blueReplies)
            try c.encodeIfPresent(replyColor, forKey: .replyColor)
            try c.encodeIfPresent(autoSave, forKey: .autoSave)
            try c.encodeIfPresent(sendDelay, forKey: .sendDelay)
            try c.encodeIfPresent(notifyNewMail, forKey: .notifyNewMail)
            try c.encodeIfPresent(hiddenCalendarAccounts, forKey: .hiddenCalendarAccounts)
        }

        /// Nothing set.
        public var isEmpty: Bool {
            threaded == nil && bodyZoom == nil && blueReplies == nil && replyColor == nil && autoSave == nil
                && sendDelay == nil && notifyNewMail == nil && hiddenCalendarAccounts == nil
        }
    }

    /// Lists kept only on the device (not mail): image senders, not-junk senders, recent recipients.
    public struct LocalLists: Codable, Equatable, Sendable {
        public var imageSenders: [String]
        public var notJunkSenders: [String]
        public var recentRecipients: [EmailAddress]

        public init(imageSenders: [String] = [], notJunkSenders: [String] = [], recentRecipients: [EmailAddress] = []) {
            self.imageSenders = imageSenders
            self.notJunkSenders = notJunkSenders
            self.recentRecipients = recentRecipients
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            imageSenders = (try? c.decodeIfPresent([String].self, forKey: .imageSenders)) ?? []
            notJunkSenders = (try? c.decodeIfPresent([String].self, forKey: .notJunkSenders)) ?? []
            recentRecipients = (try? c.decodeIfPresent([EmailAddress].self, forKey: .recentRecipients)) ?? []
        }

        public var isEmpty: Bool { imageSenders.isEmpty && notJunkSenders.isEmpty && recentRecipients.isEmpty }
    }

    public struct Secrets: Codable, Equatable, Sendable {
        /// Password by account id (uuidString). v1: clear text.
        public var passwords: [String: String]

        public init(passwords: [String: String] = [:]) {
            self.passwords = passwords
        }
    }

    public init(payload: Payload, appVersion: String, platform: String?, exportedAt: Date = Date()) {
        format = Self.formatName
        version = Self.currentVersion
        self.exportedAt = exportedAt
        self.appVersion = appVersion
        self.platform = platform
        self.payload = payload
    }

    /// The stored password of an account in the file, if any.
    public func password(for id: UUID) -> String? {
        payload.secrets?.passwords[id.uuidString].flatMap { $0.isEmpty ? nil : $0 }
    }

    public var containsPasswords: Bool { !(payload.secrets?.passwords.isEmpty ?? true) }

    // MARK: Reading and writing

    public enum FileError: Error, Equatable, LocalizedError {
        /// Not JSON, or not our format.
        case notSettingsFile
        /// Written by a newer Mailr with an incompatible version.
        case newerVersion(Int)
        case tooLarge(Int)
        /// Our format, but a required part is missing or broken.
        case damaged(String)

        public var errorDescription: String? {
            switch self {
            case .notSettingsFile: return "This is not a Slyy Mailr settings file."
            case .newerVersion: return "This file is from a newer Slyy Mailr. Update Mailr, then open it again."
            case .tooLarge: return "This file is too large for a Slyy Mailr settings file."
            case .damaged(let detail): return "This settings file is damaged (\(detail))."
            }
        }
    }

    /// UTF-8 JSON, sorted keys, ISO 8601 dates.
    public func encoded() throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .prettyPrinted]
        e.dateEncodingStrategy = .iso8601
        return try e.encode(self)
    }

    /// Reads a file: refuses foreign files, newer versions and files over `maxSize`; migrates older versions;
    /// ignores unknown keys (new optional fields of the same version).
    public static func decode(_ data: Data) throws -> SettingsTransfer {
        guard data.count <= maxSize else { throw FileError.tooLarge(data.count) }
        guard var json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw FileError.notSettingsFile }
        // The spec's draft name is accepted too.
        guard let format = json["format"] as? String, format == formatName || format == typeIdentifier else { throw FileError.notSettingsFile }
        guard let version = json["version"] as? Int, version >= 1 else { throw FileError.damaged("version") }
        guard version <= currentVersion else { throw FileError.newerVersion(version) }
        if version < currentVersion {
            json = migrate(json, from: version)
        }
        guard json["payload"] is [String: Any] else { throw FileError.damaged("payload") }
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        do {
            let normalized = try JSONSerialization.data(withJSONObject: json)
            var t = try d.decode(SettingsTransfer.self, from: normalized)
            t.format = formatName
            t.version = currentVersion
            return t
        } catch let e as DecodingError {
            throw FileError.damaged(Self.describe(e))
        }
    }

    /// One step per older version (none yet: version 1 is the first). Each step rewrites the JSON to the next version.
    static func migrate(_ json: [String: Any], from version: Int) -> [String: Any] {
        var out = json
        var v = version
        while v < currentVersion {
            switch v {
            default: break // future: e.g. case 1: rename a key for version 2
            }
            v += 1
        }
        out["version"] = currentVersion
        return out
    }

    static func describe(_ e: DecodingError) -> String {
        switch e {
        case .keyNotFound(let k, let ctx): return (ctx.codingPath.map(\.stringValue) + [k.stringValue]).joined(separator: ".")
        case .typeMismatch(_, let ctx), .valueNotFound(_, let ctx), .dataCorrupted(let ctx):
            return ctx.codingPath.map(\.stringValue).joined(separator: ".")
        @unknown default: return "?"
        }
    }
}

// MARK: Merge

/// How the accounts of a settings file join the accounts on this device. Pure, so the preview and the import can be
/// tested without Keychain or servers.
public enum SettingsMerge {
    /// What happens to one account of the file.
    public enum Choice: String, Sendable, Equatable {
        /// New on this device: added at the end.
        case add
        /// Already here (same address): the account on this device stays as it is (the default).
        case keepMine
        /// Already here: the imported settings replace it, under the local id (Keychain, snoozes and cache stay attached).
        case replace
        /// Not ticked in the preview.
        case skip
    }

    /// The account on this device with the same address (case-insensitive, the rule sign-in uses: never two
    /// accounts with one address).
    public static func match(_ incoming: AccountSettings, in existing: [AccountSettings]) -> AccountSettings? {
        existing.first { $0.email.caseInsensitiveCompare(incoming.email) == .orderedSame }
    }

    /// Whether a conflicting account points at other servers than the local one (shown in the preview row).
    public static func serversDiffer(_ a: AccountSettings, _ b: AccountSettings) -> Bool {
        a.imap.host.lowercased() != b.imap.host.lowercased() || a.smtp.host.lowercased() != b.smtp.host.lowercased()
            || a.imap.port != b.imap.port || a.smtp.port != b.smtp.port
    }

    public struct Result: Equatable, Sendable {
        /// The account list to store: this device's in its order, replaced ones in place, added ones at the end.
        public var accounts: [AccountSettings]
        /// Ids (on this device) of the accounts added and replaced, in file order: these get the file's passwords
        /// and are tested.
        public var imported: [UUID]
        public var added: [UUID]
        public var replaced: [UUID]
        public var kept: [UUID]
        /// File id → id on this device, for imported accounts (passwords, hidden calendar accounts).
        public var idMap: [UUID: UUID]
        /// The account to show afterwards: on a device without accounts the file's default (if imported), else the
        /// first imported; otherwise the shown account stays.
        public var active: UUID?
    }

    /// Merges `incoming` (file order) into `existing`. `choices` by file id; an account without a choice is added when
    /// new and kept when its address is already here. A file id that clashes with another local account gets a new id.
    public static func merge(_ incoming: [AccountSettings], into existing: [AccountSettings], choices: [UUID: Choice] = [:],
                             fileDefault: UUID? = nil, currentActive: UUID? = nil) -> Result {
        var out = existing
        var r = Result(accounts: [], imported: [], added: [], replaced: [], kept: [], idMap: [:], active: nil)
        for a in incoming {
            let choice = choices[a.id]
            if choice == .skip { continue }
            if let local = match(a, in: out) {
                // Also a second account with the same address in the file: it meets the first one here.
                if choice == .replace, !r.replaced.contains(local.id), !r.added.contains(local.id) {
                    var s = a
                    s.id = local.id
                    if !AccountList.isHex(s.colorHex) { s.colorHex = AccountList.colorHex(of: a, in: incoming) }
                    out = AccountList.upsert(s, into: out)
                    r.replaced.append(local.id)
                    r.imported.append(local.id)
                    r.idMap[a.id] = local.id
                } else if !r.added.contains(local.id) && !r.replaced.contains(local.id) {
                    r.kept.append(local.id)
                }
                continue
            }
            var s = a
            if out.contains(where: { $0.id == s.id }) { s.id = UUID() }
            // The colour it showed on the other device (a palette colour by its place there when it had none).
            if !AccountList.isHex(s.colorHex) { s.colorHex = AccountList.colorHex(of: a, in: incoming) }
            out.append(s)
            r.added.append(s.id)
            r.imported.append(s.id)
            r.idMap[a.id] = s.id
        }
        r.accounts = out
        if existing.isEmpty || currentActive == nil || !out.contains(where: { $0.id == currentActive }) {
            r.active = fileDefault.flatMap { r.idMap[$0] } ?? r.imported.first ?? out.first?.id
        } else {
            r.active = currentActive
        }
        return r
    }

    /// Hidden calendar accounts of the file, as ids on this device (only imported accounts).
    public static func remap(_ ids: [UUID], with idMap: [UUID: UUID]) -> [UUID] {
        ids.compactMap { idMap[$0] }
    }
}
