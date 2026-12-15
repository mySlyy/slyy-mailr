import Foundation

/// One signature of the app-wide library (Settings → Signatures). Brands cross accounts; accounts and their
/// addresses name one as their default (`AccountSettings.signatureID`, `SenderIdentity.signatureID`).
public struct Signature: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var brand: String
    /// Language codes of the text ("de", "de,en"); empty = any.
    public var language: String
    /// The text below the "-- " line (the line itself is added in the mail).
    public var text: String
    /// Pinned: at the top of the writer's menu, on ⌃⌥⌘1…9.
    public var pinned: Bool
    /// Its own colour (#RRGGBB); nil = the library's colour.
    public var colorHex: String?

    public init(id: String = UUID().uuidString, name: String, brand: String = "", language: String = "", text: String,
                pinned: Bool = false, colorHex: String? = nil) {
        (self.id, self.name, self.brand, self.language) = (id, name, brand, language)
        (self.text, self.pinned, self.colorHex) = (text, pinned, colorHex)
    }

    /// The library's colour unless changed in Settings: petrol.
    public static let defaultColorHex = "#1F5F6B"
    /// An address's default that means "no signature" (nil there means: the account's).
    public static let noneID = "none"
}

/// The signature a mail asked for: Auto (rules, then the defaults), none, or one of the library.
public enum SignatureChoice: Codable, Hashable, Sendable {
    case auto, none, id(String)
}

/// One row of Auto's table: every condition that is set has to match (empty = any); the first matching rule wins.
public struct SignatureRule: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable, CaseIterable { case new, reply }

    public var id: UUID
    /// A recipient's domain ("@brunner-it.ch") or address.
    public var recipient: String
    /// The From address, or its domain ("@slyy.ai").
    public var from: String
    /// Language of my text ("de").
    public var language: String
    /// New mail, or reply / forward; nil = either.
    public var kind: Kind?
    public var signatureID: String

    public init(id: UUID = UUID(), recipient: String = "", from: String = "", language: String = "", kind: Kind? = nil,
                signatureID: String) {
        (self.id, self.recipient, self.from, self.language, self.kind) = (id, recipient, from, language, kind)
        self.signatureID = signatureID
    }

    public func matches(_ c: SignatureContext) -> Bool {
        (recipient.isEmpty || c.recipients.contains { Self.address($0, matches: recipient) })
            && Self.address(c.from, matches: from) && (kind == nil || kind == c.kind)
            && (language.isEmpty || c.language?.lowercased() == language.lowercased())
    }

    /// "@domain" or "domain" matches that domain and its subdomains; an address matches itself; "" matches all.
    public static func address(_ address: String, matches pattern: String) -> Bool {
        let p = pattern.trimmingCharacters(in: .whitespaces).lowercased(), a = address.lowercased()
        if p.isEmpty { return true }
        if p.contains("@"), !p.hasPrefix("@") { return a == p }
        let domain = EmailAddress(address: a).domain, d = p.hasPrefix("@") ? String(p.dropFirst()) : p
        return domain == d || domain.hasSuffix("." + d)
    }
}

/// What a chooser looks at: From, recipients, new or reply, the language of my own text (never the quote).
public struct SignatureContext: Sendable {
    public var from: String
    public var recipients: [String]
    public var kind: SignatureRule.Kind
    public var language: String?
    /// The library, to choose from (a chooser never sees more than names, brands and languages of it).
    public var signatures: [Signature]

    public init(from: String, recipients: [String], kind: SignatureRule.Kind, language: String?, signatures: [Signature]) {
        (self.from, self.recipients, self.kind) = (from, recipients, kind)
        (self.language, self.signatures) = (language, signatures)
    }
}

/// Picks the signature for "Auto". Rules now; Slyy Haven later, behind the same seam.
public protocol SignatureChooser: Sendable {
    func choose(_ context: SignatureContext) async -> (id: String, reason: String)?
}

/// Auto's rules, local and instant: the first rule that matches and names a signature of the library; nil if none does.
public struct RulesSignatureChooser: SignatureChooser {
    public var rules: [SignatureRule]
    /// The menu's reason for rule n (1-based); the app passes its localized wording.
    public var reason: @Sendable (Int, SignatureRule) -> String

    public init(rules: [SignatureRule],
                reason: @escaping @Sendable (Int, SignatureRule) -> String = { n, _ in "rule \(n)" }) {
        (self.rules, self.reason) = (rules, reason)
    }

    public func pick(_ c: SignatureContext) -> (id: String, reason: String)? {
        guard let i = rules.firstIndex(where: { r in r.matches(c) && c.signatures.contains { $0.id == r.signatureID } })
        else { return nil }
        return (rules[i].signatureID, reason(i + 1, rules[i]))
    }

    public func choose(_ context: SignatureContext) async -> (id: String, reason: String)? { pick(context) }
}

/// Choosers asked in order (rules first or Haven first); each gets `timeout` seconds, then the next one is asked.
public struct SignatureChain: SignatureChooser {
    public var choosers: [any SignatureChooser]
    public var timeout: Double

    public init(_ choosers: [any SignatureChooser], timeout: Double = 1.5) {
        (self.choosers, self.timeout) = (choosers, timeout)
    }

    public func choose(_ context: SignatureContext) async -> (id: String, reason: String)? {
        for chooser in choosers {
            let answer = await withTaskGroup(of: (id: String, reason: String)??.self) { g in
                g.addTask { await chooser.choose(context) }
                g.addTask { try? await Task.sleep(nanoseconds: UInt64(timeout * 1e9)); return .some(nil) }
                let first = await g.next() ?? nil
                g.cancelAll()
                return first ?? nil
            }
            if let answer { return answer }
        }
        return nil
    }
}

/// The library's defaults and the move of the old per-account and per-address texts into it.
public enum SignatureLibrary {
    /// The default signature of From address `id` in account `a`: the address's own, else the account's; nil = none.
    public static func defaultID(for id: SenderIdentity, in a: AccountSettings?) -> String? {
        let own = (a?.identities.first { $0.email.caseInsensitiveCompare(id.email) == .orderedSame } ?? id).signatureID
        if let own { return own == Signature.noneID ? nil : own }
        return a?.signatureID
    }

    /// Moves the texts of `AccountSettings.signature` and `SenderIdentity.signature` into the library (an identical text
    /// once; named after the account's label or the address, branded with the label) and makes them those defaults.
    /// Idempotent: a moved text is emptied. nil when there was nothing to move.
    public static func migrate(_ accounts: [AccountSettings], library: [Signature],
                               label: (AccountSettings) -> String) -> (accounts: [AccountSettings], library: [Signature])? {
        var lib = library, out = accounts, moved = false
        func entry(_ text: String, name: String, brand: String) -> String {
            moved = true
            if let same = lib.first(where: { $0.text == text }) { return same.id }
            lib.append(Signature(name: name, brand: brand, text: text))
            return lib[lib.count - 1].id
        }
        for i in out.indices {
            let brand = label(out[i])
            if !out[i].signature.isEmpty {
                out[i].signatureID = entry(out[i].signature, name: brand, brand: brand)
                out[i].signature = ""
            }
            for j in (out[i].aliases ?? []).indices where !out[i].aliases![j].signature.isEmpty {
                let alias = out[i].aliases![j]
                out[i].aliases![j].signatureID = entry(alias.signature, name: alias.email, brand: brand)
                out[i].aliases![j].signature = ""
            }
        }
        return moved ? (out, lib) : nil
    }
}

extension HTMLText {
    /// `html` in a block of colour `hex` (#RRGGBB; anything else gives `fallback`: never raw text in the CSS).
    public static func colored(_ html: String, _ hex: String, fallback: String) -> String {
        "<div style=\"color:\(AccountList.isHex(hex) ? hex : fallback)\">\(html)</div>"
    }

    /// The text above the signature block, and the block from its "-- " line on (nil without one).
    public static func splitSignature(_ text: String) -> (text: String, signature: String?) {
        guard let r = text.range(of: "\n-- \n") else { return (text, nil) }
        return (String(text[..<r.lowerBound]) + "\n", String(text[text.index(after: r.lowerBound)...]))
    }
}
