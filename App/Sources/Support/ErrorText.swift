import Foundation

extension Error {
    /// The error as text for the user: its own description when it has one.
    var userText: String { (self as? LocalizedError)?.errorDescription ?? localizedDescription }
}
