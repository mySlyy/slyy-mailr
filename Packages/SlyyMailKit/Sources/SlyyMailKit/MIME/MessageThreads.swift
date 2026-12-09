import Foundation

/// One conversation: messages linked by Message-ID / In-Reply-To / References (oldest first).
public struct MessageThread: Identifiable, Hashable, Sendable {
    public var id: String
    public var messages: [MessageSummary]

    public init(id: String, messages: [MessageSummary]) {
        self.id = id
        self.messages = messages
    }

    public var latest: MessageSummary { messages.last! }
    public var count: Int { messages.count }
    public var subject: String { MessageThreads.baseSubject(messages.first?.subject ?? "") }
    /// The folder whose list shows this conversation (set when it was completed with messages from elsewhere, e.g.
    /// my replies from Sent): only its messages count as unread, like every unread number of that folder. An unread
    /// copy in Sent (filed by another app) made the row bold and "1 unread" while no count or Unread filter had it.
    public var listedFolder: String?
    public var unreadCount: Int { messages.filter { !$0.isSeen && (listedFolder == nil || $0.folder == listedFolder) }.count }
    public var isFlagged: Bool { messages.contains(where: \.isFlagged) }
    public var hasAttachments: Bool { messages.contains(where: \.hasAttachments) }
    public var isInvite: Bool { messages.contains(where: \.isInvite) }
    public var date: Date { latest.date }

    /// Senders in order of first appearance; any of my addresses shows as "Me".
    public func participants(mine: Set<String>) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for m in messages {
            guard let a = m.from.first else { continue }
            let key = a.address.lowercased()
            let label = mine.contains(key) ? "Me" : (a.name.isEmpty ? a.address : a.name.components(separatedBy: " ").first ?? a.name)
            guard seen.insert(mine.contains(key) ? "me" : key).inserted else { continue }
            out.append(label)
        }
        return out
    }
}

/// The one way Message-ID, In-Reply-To and References are read and compared.
public enum MessageID {
    /// A Message-ID as stored: the first `<…>` id without whitespace; one without brackets is kept, whitespace removed. Nil when empty.
    public static func normalize(_ header: String?) -> String? {
        guard let header else { return nil }
        if let id = MessageThreads.ids(in: header).first { return id }
        let bare = header.filter { !$0.isWhitespace }
        return bare.isEmpty ? nil : bare
    }

    /// Comparison key: the normalized id, lowercased (servers and clients differ in case).
    public static func key(_ id: String?) -> String? { normalize(id)?.lowercased() }

    /// The ids normalized, each once (compared by `key`), in the order given.
    public static func unique(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        return ids.compactMap(normalize).filter { seen.insert($0.lowercased()).inserted }
    }
}

public enum MessageThreads {
    /// "<a@b> <c@d>" → ["<a@b>", "<c@d>"] (also folded, comma-separated or with comments in between).
    public static func ids(in header: String) -> [String] {
        var out: [String] = []
        var current = ""
        var inside = false
        for ch in header {
            if ch == "<" { inside = true; current = "<"; continue }
            if ch == ">" && inside { out.append(current + ">"); inside = false; continue }
            if inside && !ch.isWhitespace { current.append(ch) }
        }
        return out
    }

    /// Reply and forward prefixes as mailers write them (English, German, Scandinavian, Finnish); used for replies, forwards and threads.
    static let replyPrefixes = ["re:", "aw:", "antw:", "sv:", "vs:"]
    static let forwardPrefixes = ["fwd:", "fw:", "wg:"]
    /// "Re[2]:" / "Re(2):", compiled once.
    private static let numberedReply = try! NSRegularExpression(pattern: #"^(re|aw)\s*[\[\(]\d+[\]\)]\s*:\s*"#, options: .caseInsensitive)
    /// Subject in titles and rows: the base subject, else `placeholder` (the app's localized "(no subject)", MessageBody.displaySubject).
    public static func displaySubject(_ subject: String, placeholder: String) -> String {
        let base = baseSubject(subject)
        return base.isEmpty ? placeholder : base
    }

    /// "Re: AW: Fwd: Angebot" → "Angebot"
    public static func baseSubject(_ subject: String) -> String { stripPrefixes(subject, replyPrefixes + forwardPrefixes) }

    /// The subject without the leading `prefixes` (and "Re[2]:" when replies are among them), repeatedly.
    static func stripPrefixes(_ subject: String, _ prefixes: [String]) -> String {
        var s = subject.trimmingCharacters(in: .whitespaces)
        var changed = true
        while changed {
            changed = false
            for p in prefixes where s.lowercased().hasPrefix(p) {
                s = String(s.dropFirst(p.count)).trimmingCharacters(in: .whitespaces)
                changed = true
            }
            if prefixes.contains("re:"), let m = numberedReply.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)).flatMap({ Range($0.range, in: s) }) {
                s.removeSubrange(m)
                changed = true
            }
        }
        return s
    }

    /// Oldest first; a message that references another sorts after it even when clocks or second-resolution Date headers say otherwise.
    static func inConversationOrder(_ a: MessageSummary, _ b: MessageSummary) -> Bool {
        if let ida = a.threadKey, b.parentKeys.contains(ida) { return true }
        if let idb = b.threadKey, a.parentKeys.contains(idb) { return false }
        if a.date != b.date { return a.date < b.date }
        return (a.references ?? []).count < (b.references ?? []).count
    }

    /// Conversations of a folder, completed with related messages from elsewhere (my replies in Sent): a companion joins only a
    /// conversation with at least one message of the folder, and one also in the folder (Bcc to myself) is not shown twice.
    public static func group(_ messages: [MessageSummary], companions: [MessageSummary]) -> [MessageThread] {
        guard !companions.isEmpty else { return group(messages) }
        let primary = Set(messages.map(\.id))
        let folder = Set(messages.map(\.folder)).count == 1 ? messages.first?.folder : nil
        return group(unique(messages + companions.filter { $0.threadKey != nil })).filter { t in t.messages.contains { primary.contains($0.id) } }
            .map { var t = $0; t.listedFolder = folder; return t }
    }

    /// `s`'s conversation among `messages` (oldest first; just `s` when none has it): the one rule the list and the reader group by.
    public static func conversation(of s: MessageSummary, among messages: [MessageSummary]) -> [MessageSummary] {
        let t = group(unique(messages)).first { t in t.messages.contains { $0.id == s.id || ($0.threadKey != nil && $0.threadKey == s.threadKey) } }
        return t?.messages ?? [s]
    }

    /// Each message once (first occurrence wins), by `identity`: a copy in another folder (Bcc to myself, Sent and Inbox) is left out.
    static func unique(_ messages: [MessageSummary]) -> [MessageSummary] {
        var seen = Set<String>()
        return messages.filter { seen.insert($0.identity).inserted }
    }

    /// Groups messages into conversations, newest conversation first. Links come from Message-ID, In-Reply-To and References; a reply
    /// without those headers joins the conversation with the same base subject (as many clients strip them).
    public static func group(_ messages: [MessageSummary]) -> [MessageThread] {
        var parent: [String: String] = [:]
        func find(_ x: String) -> String {
            var r = x
            while let p = parent[r], p != r { r = p }
            var c = x
            while let p = parent[c], p != r { parent[c] = r; c = p }
            return r
        }
        func union(_ a: String, _ b: String) {
            if parent[a] == nil { parent[a] = a }
            if parent[b] == nil { parent[b] = b }
            let ra = find(a), rb = find(b)
            if ra != rb { parent[max(ra, rb)] = min(ra, rb) }
        }

        for m in messages {
            let k = m.identity
            if parent[k] == nil { parent[k] = k }
            for ref in m.parentKeys { union(k, ref) }
        }
        // Subject fallback for replies that carry no threading headers.
        var bySubject: [String: String] = [:]
        for m in messages.sorted(by: { $0.date < $1.date }) {
            let stripped = baseSubject(m.subject)
            let base = stripped.lowercased()
            guard !base.isEmpty else { continue }
            let k = m.identity
            let isReply = m.subject.count != stripped.count
            let hasHeaders = !(m.references ?? []).isEmpty || m.inReplyTo != nil
            if let existing = bySubject[base], isReply && !hasHeaders {
                union(k, existing)
            } else if bySubject[base] == nil { bySubject[base] = k }
        }
        var groups: [String: [MessageSummary]] = [:]
        for m in messages { groups[find(m.identity), default: []].append(m) }
        return groups.map { root, list in MessageThread(id: root, messages: list.sorted(by: inConversationOrder)) }
        .sorted { $0.date > $1.date }
    }
}
