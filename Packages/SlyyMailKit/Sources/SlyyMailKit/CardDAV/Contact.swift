import Foundation

/// A person or company from an address book (read from a vCard).
public struct Contact: Identifiable, Hashable, Sendable, Codable {
    /// An email address, phone number or URL with its vCard types (lower-cased, e.g. ["work", "pref"]).
    public struct Value: Hashable, Sendable, Codable {
        public var value: String
        public var types: [String]

        public init(value: String, types: [String] = []) {
            self.value = value
            self.types = types
        }

        public var isPreferred: Bool { types.contains("pref") }

        /// The type worth showing ("work", "home", "cell", "fax", …), nil if only technical types are given.
        public var label: String? {
            types.first { !["pref", "internet", "voice", "x400", "x-internet"].contains($0) }
        }
    }

    public struct PostalAddress: Hashable, Sendable, Codable {
        public var poBox = ""
        public var extended = ""
        public var street = ""
        public var locality = ""
        public var region = ""
        public var postalCode = ""
        public var country = ""
        public var types: [String] = []

        public init(poBox: String = "", extended: String = "", street: String = "", locality: String = "", region: String = "",
                    postalCode: String = "", country: String = "", types: [String] = []) {
            self.poBox = poBox
            self.extended = extended
            self.street = street
            self.locality = locality
            self.region = region
            self.postalCode = postalCode
            self.country = country
            self.types = types
        }

        public var label: String? { types.first { !["pref", "postal", "parcel", "intl", "dom"].contains($0) } }

        /// Lines as printed on a letter (European order: postal code before the city).
        public var lines: [String] {
            let city = [postalCode, locality].filter { !$0.isEmpty }.joined(separator: " ")
            return [poBox, extended, street, city, region, country]
                .flatMap { $0.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) } }
                .filter { !$0.isEmpty }
        }

        public var isEmpty: Bool { lines.isEmpty }
    }

    /// The resource URL when loaded from a server, else the UID (or a random one).
    public var id: String
    public var uid: String?
    /// Server resource of the vCard.
    public var href: String?
    public var etag: String?
    public var addressBookURL: String?

    public var fullName = ""
    public var familyName = ""
    public var givenName = ""
    public var additionalNames = ""
    public var prefix = ""
    public var suffix = ""
    public var nickname = ""
    /// First ORG component (the company); further components (departments) are in `department`.
    public var organization = ""
    public var department = ""
    public var title = ""
    public var emails: [Value] = []
    public var phones: [Value] = []
    public var addresses: [PostalAddress] = []
    public var urls: [Value] = []
    public var note = ""
    /// BDAY as written (e.g. "1980-04-12", "19800412", "--0412"); see `birthdayComponents`.
    public var birthday = ""
    /// When the card was last saved (vCard REV); newest first in the list. nil when the server keeps none.
    public var revision: Date?
    /// Inline photo (base64 or data: URI); linked photos are not fetched.
    public var photo: Data?

    public init(id: String = UUID().uuidString, uid: String? = nil) {
        self.id = id
        self.uid = uid
    }

    /// "Given Family" from N, with prefix/suffix.
    public var structuredName: String {
        [prefix, givenName, additionalNames, familyName, suffix]
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// FN → N → ORG → first email.
    public var displayName: String {
        let fn = fullName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !fn.isEmpty { return fn }
        let n = structuredName
        if !n.isEmpty { return n }
        let org = organization.trimmingCharacters(in: .whitespacesAndNewlines)
        if !org.isEmpty { return org }
        return emails.first?.value ?? ""
    }

    /// The preferred email (PREF), else the first.
    public var primaryEmail: String? {
        (emails.first { $0.isPreferred } ?? emails.first)?.value
    }

    /// Emails as addresses with the contact's name, preferred first.
    public var emailAddresses: [EmailAddress] {
        let name = displayName == primaryEmail ? "" : displayName
        let sorted = emails.filter(\.isPreferred) + emails.filter { !$0.isPreferred }
        return sorted.map { EmailAddress(name: name, address: $0.value) }
    }

    /// Year (if known), month and day of BDAY.
    public var birthdayComponents: DateComponents? {
        var s = birthday.trimmingCharacters(in: .whitespaces)
        if let t = s.firstIndex(of: "T") { s = String(s[..<t]) }
        let noYear = s.hasPrefix("--")
        let digits = s.filter(\.isNumber)
        if noYear, digits.count == 4, let m = Int(digits.prefix(2)), let d = Int(digits.suffix(2)), (1...12).contains(m), (1...31).contains(d) {
            return DateComponents(month: m, day: d)
        }
        guard !noYear, digits.count == 8, let y = Int(digits.prefix(4)),
              let m = Int(digits.dropFirst(4).prefix(2)), let d = Int(digits.suffix(2)), (1...12).contains(m), (1...31).contains(d) else { return nil }
        return DateComponents(year: y, month: m, day: d)
    }

    /// Search over name, organisation, title, emails and phones; every word of `query` must match somewhere.
    /// Case and accents are ignored ("muller" finds "Müller"); phone numbers also match by digits only.
    public func matches(_ query: String) -> Bool {
        let words = query.split(whereSeparator: \.isWhitespace).map { SearchResults.fold(String($0)) }
        guard !words.isEmpty else { return true }
        let texts = ([displayName, structuredName, nickname, organization, department, title] + emails.map(\.value) + phones.map(\.value)).map(SearchResults.fold)
        let phoneDigits = phones.map { $0.value.filter(\.isNumber) }
        return words.allSatisfy { w in
            if texts.contains(where: { $0.contains(w) }) { return true }
            let digits = w.filter(\.isNumber)
            return digits.count >= 3 && digits.count == w.filter({ !"+-/() .".contains($0) }).count
                && phoneDigits.contains { $0.contains(digits) }
        }
    }

    /// Newest first (by REV, the last save of the card, which for a contact never edited is when it was added);
    /// cards without REV after them, by name.
    public static func sortedByNewest(_ list: [Contact]) -> [Contact] {
        let byName = sortedByName(list)
        let rank = Dictionary(uniqueKeysWithValues: byName.enumerated().map { ($1.id, $0) })
        return list.sorted { a, b in
            switch (a.revision, b.revision) {
            case let (x?, y?) where x != y: return x > y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return rank[a.id]! < rank[b.id]!
            }
        }
    }

    /// Sorts by display name, ignoring case and accents; contacts without any name last.
    public static func sortedByName(_ list: [Contact]) -> [Contact] {
        list.sorted { a, b in
            let x = a.displayName, y = b.displayName
            if x.isEmpty != y.isEmpty { return !x.isEmpty }
            let r = x.compare(y, options: [.caseInsensitive, .diacriticInsensitive, .numeric])
            if r != .orderedSame { return r == .orderedAscending }
            return a.id < b.id
        }
    }
}
