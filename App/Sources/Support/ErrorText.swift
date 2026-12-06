import Foundation
import SlyyMailKit

extension Error {
    /// The error as text for the user: its own description when it has one.
    var userText: String {
        switch self as? SMTPError {
        case .senderRejected(let from, let reply)?:
            return String(localized: "Your mail server does not let this account send as \(from). Choose another From address, or ask whoever runs the mail server to allow it for this mailbox. The mail is still in Drafts.") + details(reply)
        case .recipientRejected(let to, let reply)?:
            return String(localized: "The mail server did not accept the address \(to). Check it for typos, or remove it and send again. The mail is still in Drafts.") + details(reply)
        case .unexpectedReply(_, let code, let reply)? where (400..<500).contains(code):
            return String(localized: "The mail server is busy or briefly unavailable. Please try again in a few minutes. The mail is still in Drafts.") + details(reply)
        default: return (self as? LocalizedError)?.errorDescription ?? localizedDescription
        }
    }

    /// The server's own words, last and short, for whoever helps with the problem.
    private func details(_ reply: String) -> String { "\n\n" + String(localized: "Server reply: \(reply)") }
}
