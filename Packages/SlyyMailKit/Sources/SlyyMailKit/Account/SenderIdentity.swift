import Foundation

/// A From address the user may send as: the account address or an alias on the same mailbox.
public struct SenderIdentity: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var email: String
    /// The signature text of versions before the library (empty = the account's); moved into it once, then empty.
    public var signature: String
    /// Default signature of this address (`Signature.id`, or `Signature.noneID`); nil = the account's.
    public var signatureID: String?

    public init(id: UUID = UUID(), name: String = "", email: String, signature: String = "", signatureID: String? = nil) {
        (self.id, self.name, self.email, self.signature, self.signatureID) = (id, name, email, signature, signatureID)
    }

    public var address: EmailAddress { EmailAddress(name: name, address: email) }
}
