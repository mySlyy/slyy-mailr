import Foundation

/// Flags changed on this device. A list asked for before such a change still carries the old flags and must not bring them back.
public struct OwnFlagChanges: Sendable {
    private var changes: [(at: Date, flag: String, on: Bool, ids: Set<String>)] = []

    public init() {}

    public var latest: Date { changes.last?.at ?? .distantPast }

    /// Remembers a change; those older than any fetch takes are forgotten.
    public mutating func add(_ flag: String, on: Bool, ids: Set<String>, at: Date = Date()) {
        changes.removeAll { at.timeIntervalSince($0.at) > 600 }
        changes.append((at, flag, on, ids))
    }

    /// `list`, asked of the server at `asked`, with the changes made since.
    public func applied(to list: [MessageSummary], since asked: Date) -> [MessageSummary] {
        changes.filter { $0.at >= asked }.reduce(list) { list, c in list.setting(c.flag, on: c.on) { c.ids.contains($0.id) } }
    }
}

extension [MessageSummary] {
    /// The list with `flag` set (`on`) or removed on the messages that match.
    public func setting(_ flag: String, on: Bool, where matches: (MessageSummary) -> Bool) -> [MessageSummary] {
        var list = self
        for i in list.indices where matches(list[i]) {
            if on { list[i].flags.insert(flag) } else { list[i].flags.remove(flag) }
        }
        return list
    }
}
