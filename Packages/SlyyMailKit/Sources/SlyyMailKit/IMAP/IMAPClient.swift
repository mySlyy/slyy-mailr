import Foundation

public enum IMAPError: Error, LocalizedError, Equatable {
    case greeting(String)
    case commandFailed(command: String, status: String, text: String)
    case startTLSRequired
    case authenticationFailed(String)
    case protocolError(String)

    public var errorDescription: String? {
        switch self {
        case .greeting(let t): return "Unexpected server greeting: \(t)"
        case .commandFailed(let c, let s, let t): return "IMAP \(c) failed (\(s)): \(t)"
        case .startTLSRequired: return "The server does not offer STARTTLS; refusing to send the password unencrypted."
        case .authenticationFailed(let t): return "Login failed: \(t)"
        case .protocolError(let t): return "IMAP protocol error: \(t)"
        }
    }

    /// The server says the folder isn't there (renamed or deleted elsewhere): [NONEXISTENT] or the usual wordings.
    public var isMissingMailbox: Bool {
        guard case .commandFailed(let c, let status, let text) = self, status.uppercased() == "NO",
              ["SELECT", "EXAMINE", "STATUS", "APPEND", "COPY", "MOVE"].contains(c.uppercased()) else { return false }
        let t = text.lowercased()
        return ["nonexistent", "doesn't exist", "does not exist", "not exist", "no such mailbox", "unknown mailbox", "mailbox not found"]
            .contains { t.contains($0) }
    }
}

public enum SpecialUse: String, Codable, Sendable, CaseIterable {
    case inbox, drafts, sent, archive, junk, trash, all, flagged

    /// Display order in the sidebar.
    public var order: Int { Self.allCases.firstIndex(of: self) ?? 99 }

    static func from(flags: [String]) -> SpecialUse? {
        for f in flags.map({ $0.lowercased() }) {
            switch f {
            case "\\sent": return .sent
            case "\\drafts": return .drafts
            case "\\trash": return .trash
            case "\\junk": return .junk
            case "\\archive": return .archive
            case "\\all": return .all
            case "\\flagged": return .flagged
            default: continue
            }
        }
        return nil
    }

    /// Well-known names (English, German, common Outlook/Exchange and other localized names), lowercased,
    /// the server default first: the order is the preference when several folders have one use.
    static let names: [SpecialUse: [String]] = [
        .inbox: ["inbox"],
        .sent: ["sent", "sent items", "sent messages", "sent mail", "gesendet", "gesendete elemente", "gesendete objekte",
                "envoyés", "éléments envoyés", "enviados", "elementos enviados", "itens enviados", "posta inviata", "verzonden", "verzonden items"],
        .drafts: ["drafts", "draft", "entwürfe", "entwurf", "brouillons", "borradores", "rascunhos", "bozze", "concepten"],
        .trash: ["trash", "deleted items", "deleted messages", "papierkorb", "gelöschte elemente", "gelöschte objekte"],
        .junk: ["junk", "spam", "junk e-mail", "junk-e-mail", "junk email"],
        .archive: ["archive", "archiv", "archives"],
    ]

    /// Fallback by well-known names.
    static func from(name: String) -> SpecialUse? {
        let n = name.lowercased()
        return allCases.first { names[$0]?.contains(n) ?? false }
    }

    /// Rank of a folder name among the well-known names of `use` (lower is preferred; unknown names last).
    static func preference(_ name: String, for use: SpecialUse) -> Int {
        names[use]?.firstIndex(of: name.lowercased()) ?? Int.max
    }
}

public struct IMAPFolder: Codable, Hashable, Sendable, Identifiable {
    /// Decoded path, e.g. "INBOX/Entwürfe".
    public var path: String
    /// Path as sent to the server (modified UTF-7).
    public var serverPath: String
    public var name: String
    public var delimiter: String
    public var flags: [String]
    public var specialUse: SpecialUse?
    public var unseen: Int
    public var total: Int

    public init(path: String, serverPath: String, name: String, delimiter: String, flags: [String], specialUse: SpecialUse?, unseen: Int, total: Int) {
        self.path = path
        self.serverPath = serverPath
        self.name = name
        self.delimiter = delimiter
        self.flags = flags
        self.specialUse = specialUse
        self.unseen = unseen
        self.total = total
    }

    public var id: String { serverPath }
    public var isSelectable: Bool { !flags.contains { $0.caseInsensitiveCompare("\\Noselect") == .orderedSame || $0.caseInsensitiveCompare("\\NonExistent") == .orderedSame } }
    /// Nesting level for indentation.
    public var depth: Int { delimiter.isEmpty ? 0 : path.components(separatedBy: delimiter).count - 1 }
}

public struct MessageSummary: Codable, Hashable, Sendable, Identifiable {
    public var uid: UInt32
    public var folder: String
    public var flags: Set<String>
    public var date: Date
    public var size: Int
    public var from: [EmailAddress]
    public var to: [EmailAddress]
    public var cc: [EmailAddress]
    public var subject: String
    public var messageID: String?
    public var hasAttachments: Bool
    public var isInvite: Bool
    /// Threading headers (optional so older caches still decode).
    public var inReplyTo: String?
    public var references: [String]?

    public init(uid: UInt32, folder: String, flags: Set<String>, date: Date, size: Int, from: [EmailAddress], to: [EmailAddress], cc: [EmailAddress], subject: String, messageID: String?, hasAttachments: Bool, isInvite: Bool, inReplyTo: String? = nil, references: [String]? = nil) {
        self.inReplyTo = inReplyTo
        self.references = references
        self.uid = uid
        self.folder = folder
        self.flags = flags
        self.date = date
        self.size = size
        self.from = from
        self.to = to
        self.cc = cc
        self.subject = subject
        self.messageID = messageID
        self.hasAttachments = hasAttachments
        self.isInvite = isInvite
    }

    public var id: String { "\(folder)#\(uid)" }
    public var isSeen: Bool { flags.contains("\\Seen") }
    public var isFlagged: Bool { flags.contains("\\Flagged") }
    public var isAnswered: Bool { flags.contains("\\Answered") }
    public var isDraft: Bool { flags.contains("\\Draft") }
    /// Lowercased normalized Message-ID: the key every comparison of "same message" uses.
    public var threadKey: String? { MessageID.key(messageID) }
    /// Same message (e.g. found in two folders): its Message-ID, else folder and UID.
    public var identity: String { threadKey ?? "uid:\(id)" }
    /// Keys of In-Reply-To and References.
    public var parentKeys: [String] { ((references ?? []) + [inReplyTo].compactMap { $0 }).compactMap(MessageID.key) }
}

public struct SelectedMailbox: Sendable, Equatable {
    public var path: String
    public var exists: Int
    public var uidValidity: UInt32
}

public enum IdleResult: Sendable {
    /// Messages arrived or were removed (EXISTS, EXPUNGE, RECENT).
    case changed
    /// Only flags changed (FETCH): no new or removed mail, e.g. read elsewhere or the echo of our own STORE.
    case flagsChanged
    case timeout

    /// The stronger of two results: a message change wins over a flag change, which wins over nothing.
    func merged(_ other: IdleResult) -> IdleResult {
        self == .changed || other == .changed ? .changed : self == .flagsChanged || other == .flagsChanged ? .flagsChanged : .timeout
    }

    /// The result an untagged response stands for (`.timeout`: none).
    static func of(_ v: [IMAPValue]) -> IdleResult {
        guard v.count >= 2, let kind = v[1].text?.uppercased() else { return .timeout }
        if ["EXISTS", "EXPUNGE", "RECENT"].contains(kind) { return .changed }
        return kind == "FETCH" ? .flagsChanged : .timeout
    }
}

/// IMAP4rev1 client. One instance = one connection; commands are serialised by the actor.
public actor IMAPClient {
    public let endpoint: ServerEndpoint
    private var io: BufferedStream?
    private var tagCounter = 0
    private func nextTag() -> String { tagCounter += 1; return "S\(tagCounter)" }
    public private(set) var capabilities: Set<String> = []
    public private(set) var selected: SelectedMailbox?
    /// The server accepted an IDLE on this connection ("+ idling"): the connection works, not just the login.
    public private(set) var idleAccepted = false
    /// Set while an IDLE is running. A command issued meanwhile ends the IDLE (DONE) and runs after it.
    private var idleDone: DoneSender?
    /// The connection's exclusive slot: held by one command or one IDLE from writing its tag to reading its tagged reply.
    private var commandInFlight = false
    /// Callers waiting for the slot, served in order.
    private var slotWaiters: [CheckedContinuation<Void, Never>] = []

    public init(endpoint: ServerEndpoint) {
        self.endpoint = endpoint
    }

    public var isConnected: Bool { io != nil }

    // MARK: Connection

    /// Logs in with a password, or with an OAuth access token (`oauth: true`, SASL XOAUTH2).
    public func connect(user: String, password: String, oauth: Bool = false) async throws {
        do {
            try await openSession()
            do {
                if oauth {
                    _ = try await command([.text("AUTHENTICATE XOAUTH2 " + XOAUTH2.initialResponse(user: user, accessToken: password))], name: "AUTHENTICATE")
                } else {
                    _ = try await command([.text("LOGIN "), .astring(user), .text(" "), .astring(password)], name: "LOGIN")
                }
            } catch IMAPError.commandFailed(_, _, let text) {
                throw IMAPError.authenticationFailed(text)
            }
            try await refreshCapabilities()
        } catch {
            disconnect()
            throw error
        }
    }

    /// Opens the connection, checks the greeting, reads the capabilities and upgrades with STARTTLS if configured.
    /// The caller disconnects on failure.
    func openSession() async throws {
        let stream = try await Transport.connect(endpoint)
        let io = BufferedStream(stream)
        self.io = io
        let greeting = try await readResponse()
        guard case .untagged(let g) = greeting, let status = g.first?.text?.uppercased(), status == "OK" || status == "PREAUTH" else {
            throw IMAPError.greeting("\(greeting)")
        }
        try await refreshCapabilities()
        if endpoint.security == .startTLS {
            guard capabilities.contains("STARTTLS") else { throw IMAPError.startTLSRequired }
            _ = try await command("STARTTLS")
            try await io.startTLS()
            try await refreshCapabilities()
        }
    }

    public func disconnect() {
        io?.close()
        io = nil
        selected = nil
    }

    public func logout() async {
        _ = try? await command("LOGOUT")
        disconnect()
    }

    private func refreshCapabilities() async throws {
        let r = try await command("CAPABILITY")
        for line in r.untagged where line.first?.text?.uppercased() == "CAPABILITY" {
            capabilities = Set(line.dropFirst().compactMap { $0.text?.uppercased() })
        }
    }

    public func has(_ cap: String) -> Bool { capabilities.contains(cap.uppercased()) }

    // MARK: Low level

    public enum Part: Sendable {
        case text(String)
        /// atom/quoted/literal as needed
        case astring(String)
        case literal(Data)
    }

    public struct Result: Sendable {
        public var untagged: [[IMAPValue]]
        public var code: [IMAPValue]?
        public var text: String
    }

    @discardableResult
    public func command(_ text: String) async throws -> Result {
        try await command([.text(text)], name: String(text.split(separator: " ").first ?? ""))
    }

    @discardableResult
    public func command(_ parts: [Part], name: String) async throws -> Result {
        // A second command while one is waiting for its reply would steal that reply: wait for the slot.
        await acquireSlot()
        defer { releaseSlot() }
        guard let io else { throw TransportError.closed }
        let tag = nextTag()
        var pending = Data("\(tag) ".utf8)
        let literalPlus = capabilities.contains("LITERAL+")
        for part in parts {
            switch part {
            case .text(let t):
                pending.append(Data(t.utf8))
            case .astring(let s):
                if IMAPClient.isSafeQuoted(s) {
                    pending.append(Data(IMAPClient.quote(s).utf8))
                } else {
                    try await sendLiteral(Data(s.utf8), before: &pending, io: io, nonSync: literalPlus)
                }
            case .literal(let d):
                try await sendLiteral(d, before: &pending, io: io, nonSync: literalPlus)
            }
        }
        pending.append(Data("\r\n".utf8))
        do {
            try await io.write(pending)
            var untagged: [[IMAPValue]] = []
            while true {
                let r = try await readResponse()
                switch r {
                case .untagged(let values):
                    untagged.append(values)
                    track(values)
                case .continuation:
                    // A failed XOAUTH2 login sends its error as a challenge; an empty answer ends the exchange.
                    if name == "AUTHENTICATE" { try await io.write(Data("\r\n".utf8)) }
                    continue
                case .tagged(let t, let status, let code, let text):
                    guard t == tag else { continue }
                    if status != "OK" {
                        throw IMAPError.commandFailed(command: name, status: status, text: text)
                    }
                    return Result(untagged: untagged, code: code, text: text)
                }
            }
        } catch let e as TransportError {
            disconnect()
            throw e
        }
    }

    /// Takes the connection's exclusive slot, waiting (in order) while a command or IDLE holds it.
    /// A running IDLE is ended with DONE so the waiting command does not sit behind it until its timeout.
    private func acquireSlot() async {
        guard commandInFlight else {
            commandInFlight = true
            return
        }
        if let idleDone { Task { await idleDone.send() } }
        await withCheckedContinuation { slotWaiters.append($0) }
        // The releasing holder handed the slot over without clearing `commandInFlight`.
    }

    private func releaseSlot() {
        if slotWaiters.isEmpty {
            commandInFlight = false
        } else {
            slotWaiters.removeFirst().resume()
        }
    }

    private func sendLiteral(_ data: Data, before pending: inout Data, io: BufferedStream, nonSync: Bool) async throws {
        if nonSync {
            pending.append(Data("{\(data.count)+}\r\n".utf8))
            pending.append(data)
            return
        }
        pending.append(Data("{\(data.count)}\r\n".utf8))
        try await io.write(pending)
        pending = Data()
        // Wait for the continuation request before sending the literal.
        while true {
            let r = try await readResponse()
            if case .continuation = r { break }
            if case .tagged(_, let status, _, let text) = r {
                throw IMAPError.commandFailed(command: "literal", status: status, text: text)
            }
            if case .untagged(let v) = r { track(v) }
        }
        pending.append(data)
    }

    /// Reads a full response including any literals.
    func readResponse() async throws -> IMAPResponse {
        guard let io else { throw TransportError.closed }
        var raw: [UInt8] = []
        while true {
            let line = try await io.readLine()
            raw.append(contentsOf: line)
            if let n = IMAPParser.trailingLiteralLength(line) {
                raw.append(contentsOf: [0x0D, 0x0A])
                try await io.readExactly(n, appendingTo: &raw)
                continue
            }
            break
        }
        return IMAPParser.parse(raw)
    }

    private func track(_ values: [IMAPValue]) {
        guard values.count >= 2, var sel = selected else { return }
        if values[1].text?.uppercased() == "EXISTS", let n = values[0].int {
            sel.exists = n
            selected = sel
        } else if values[1].text?.uppercased() == "EXPUNGE" {
            sel.exists = max(0, sel.exists - 1)
            selected = sel
        }
    }

    static func isSafeQuoted(_ s: String) -> Bool {
        s.utf8.count < 1000 && s.unicodeScalars.allSatisfy { $0.isASCII && $0.value >= 0x20 && $0.value != 0x7F }
    }

    static func quote(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    // MARK: Folders

    public func listFolders() async throws -> [IMAPFolder] {
        let useListStatus = has("LIST-STATUS")
        let useSpecial = has("SPECIAL-USE") && has("LIST-EXTENDED")
        var cmd = "LIST \"\" \"*\""
        var returns: [String] = []
        if useSpecial { returns.append("SPECIAL-USE") }
        if useListStatus { returns.append("STATUS (MESSAGES UNSEEN)") }
        if !returns.isEmpty { cmd += " RETURN (\(returns.joined(separator: " ")))" }
        let r = try await command(cmd)
        var folders: [IMAPFolder] = []
        var status: [String: (Int, Int)] = [:]
        for line in r.untagged {
            guard let kind = line.first?.text?.uppercased() else { continue }
            if kind == "LIST", line.count >= 4 {
                let flags = line[1].list?.compactMap(\.text) ?? []
                let delimiter = line[2].text ?? ""
                let serverPath = line[3].text ?? ""
                let path = ModifiedUTF7.decode(serverPath)
                let name = delimiter.isEmpty ? path : (path.components(separatedBy: delimiter).last ?? path)
                var special = SpecialUse.from(flags: flags)
                if serverPath.uppercased() == "INBOX" { special = .inbox }
                folders.append(IMAPFolder(path: serverPath.uppercased() == "INBOX" ? "INBOX" : path, serverPath: serverPath, name: serverPath.uppercased() == "INBOX" ? "Inbox" : name, delimiter: delimiter, flags: flags, specialUse: special, unseen: 0, total: 0))
            } else if kind == "STATUS", line.count >= 3, let mailbox = line[1].text {
                status[mailbox] = IMAPClient.statusCounts(line[2])
            }
        }
        // Name-based special-use detection only where the server did not mark one.
        let marked = Set(folders.compactMap(\.specialUse))
        for idx in folders.indices where folders[idx].specialUse == nil {
            if let guess = SpecialUse.from(name: folders[idx].name), !marked.contains(guess), folders[idx].depth <= 1 {
                folders[idx].specialUse = guess
            }
        }
        for idx in folders.indices {
            if let s = status[folders[idx].serverPath] {
                folders[idx].total = s.0
                folders[idx].unseen = s.1
            } else if !useListStatus, folders[idx].isSelectable {
                if let s = try? await self.status(folders[idx].serverPath) {
                    folders[idx].total = s.0
                    folders[idx].unseen = s.1
                }
            }
        }
        // Several folders with one use (mailcow marks "Sent", "Sent Items", "Gesendete Objekte" … all \Sent): the
        // well-known default name first, so every `first { $0.specialUse == use }` picks the one other clients use.
        return folders.sorted { a, b in
            let ao = a.specialUse?.order ?? 50, bo = b.specialUse?.order ?? 50
            if ao != bo { return ao < bo }
            if let use = a.specialUse {
                let ap = SpecialUse.preference(a.name, for: use), bp = SpecialUse.preference(b.name, for: use)
                if ap != bp { return ap < bp }
            }
            return a.path.localizedStandardCompare(b.path) == .orderedAscending
        }
    }

    /// (messages, unseen)
    public func status(_ serverPath: String) async throws -> (Int, Int) {
        let r = try await command([.text("STATUS "), .astring(serverPath), .text(" (MESSAGES UNSEEN)")], name: "STATUS")
        for line in r.untagged where line.first?.text?.uppercased() == "STATUS" && line.count >= 3 {
            return IMAPClient.statusCounts(line[2])
        }
        return (0, 0)
    }

    static func statusCounts(_ v: IMAPValue) -> (Int, Int) {
        let items = v.list ?? []
        var messages = 0, unseen = 0
        var k = 0
        while k + 1 < items.count {
            switch items[k].text?.uppercased() {
            case "MESSAGES": messages = items[k + 1].int ?? 0
            case "UNSEEN": unseen = items[k + 1].int ?? 0
            default: break
            }
            k += 2
        }
        return (messages, unseen)
    }

    public func createFolder(_ path: String) async throws {
        try await command([.text("CREATE "), .astring(ModifiedUTF7.encode(path))], name: "CREATE")
        _ = try? await command([.text("SUBSCRIBE "), .astring(ModifiedUTF7.encode(path))], name: "SUBSCRIBE")
    }

    public func renameFolder(_ serverPath: String, to newPath: String) async throws {
        if selected?.path == serverPath { _ = try? await command("CLOSE"); selected = nil }
        try await command([.text("RENAME "), .astring(serverPath), .text(" "), .astring(ModifiedUTF7.encode(newPath))], name: "RENAME")
    }

    public func deleteFolder(_ serverPath: String) async throws {
        if selected?.path == serverPath { _ = try? await command("CLOSE"); selected = nil }
        try await command([.text("DELETE "), .astring(serverPath)], name: "DELETE")
    }

    // MARK: Messages

    @discardableResult
    public func select(_ serverPath: String, force: Bool = false) async throws -> SelectedMailbox {
        if !force, let s = selected, s.path == serverPath { return s }
        let r = try await command([.text("SELECT "), .astring(serverPath)], name: "SELECT")
        var sel = SelectedMailbox(path: serverPath, exists: 0, uidValidity: 0)
        for line in r.untagged {
            if line.count >= 2, line[1].text?.uppercased() == "EXISTS" { sel.exists = line[0].int ?? 0 }
            if let code = line.first(where: { $0.list?.first == .atom("[") })?.list, code.count >= 3, code[1].text?.uppercased() == "UIDVALIDITY" {
                sel.uidValidity = UInt32(code[2].text ?? "") ?? 0
            }
        }
        selected = sel
        return sel
    }

    static let summaryItems = "(UID FLAGS INTERNALDATE RFC822.SIZE BODY.PEEK[HEADER.FIELDS (FROM TO CC SUBJECT DATE MESSAGE-ID CONTENT-TYPE CONTENT-CLASS IN-REPLY-TO REFERENCES)])"

    /// Newest-first page of summaries. Page 0 = most recent `pageSize` messages.
    public func summaries(folder serverPath: String, page: Int, pageSize: Int = 50) async throws -> (messages: [MessageSummary], total: Int) {
        let sel = try await select(serverPath, force: page == 0)
        guard sel.exists > 0 else { return ([], 0) }
        let high = sel.exists - page * pageSize
        guard high >= 1 else { return ([], sel.exists) }
        let low = max(1, high - pageSize + 1)
        let r = try await command("FETCH \(low):\(high) \(IMAPClient.summaryItems)")
        let list = r.untagged.compactMap { IMAPClient.summary(from: $0, folder: serverPath) }
        return (list.sorted { $0.date > $1.date }, sel.exists)
    }

    public func summaries(folder serverPath: String, uids: [UInt32]) async throws -> [MessageSummary] {
        guard !uids.isEmpty else { return [] }
        try await select(serverPath)
        let r = try await command("UID FETCH \(IMAPClient.uidSet(uids)) \(IMAPClient.summaryItems)")
        return r.untagged.compactMap { IMAPClient.summary(from: $0, folder: serverPath) }.sorted { $0.date > $1.date }
    }

    /// Unread messages of a folder (UID SEARCH UNSEEN), newest `limit`.
    public func unread(folder serverPath: String, limit: Int = 300) async throws -> [MessageSummary] {
        try await searchSummaries([.text("UID SEARCH UNSEEN")], in: serverPath, limit: limit)
    }

    /// Server-side search in subject, from, to and body. Returns newest `limit` matches.
    public func search(folder serverPath: String, text: String, limit: Int = 100) async throws -> [MessageSummary] {
        // "a phrase" in quotes is one term, other words each one term; every term must match (IMAP ANDs the
        // criteria), each in subject, sender, recipient or text. IMAP SEARCH ignores case.
        let terms = SearchQuery(text).terms
        guard !terms.isEmpty else { return [] }
        let ascii = terms.allSatisfy { $0.unicodeScalars.allSatisfy(\.isASCII) }
        var parts: [Part] = [.text(ascii ? "UID SEARCH" : "UID SEARCH CHARSET UTF-8")]
        for term in terms {
            parts.append(.text(" OR OR OR SUBJECT "))
            for key in ["FROM", "TO", "BODY"] {
                parts.append(.astring(term))
                parts.append(.text(" \(key) "))
            }
            parts.append(.astring(term))
        }
        return try await searchSummaries(parts, in: serverPath, limit: limit)
    }

    /// Messages from, to or copied to any of these addresses (a contact's mail), newest `limit`.
    public func correspondence(folder serverPath: String, addresses: [String], limit: Int = 50) async throws -> [MessageSummary] {
        let list = Array(Set(addresses.map { $0.lowercased() }.filter { !$0.isEmpty })).sorted()
        guard !list.isEmpty else { return [] }
        let keys = list.flatMap { a in ["FROM", "TO", "CC"].map { [Part.text("\($0) "), .astring(a)] } }
        return try await searchSummaries(IMAPClient.anyOf(keys), in: serverPath, limit: limit)
    }

    /// Messages in a folder that belong to a conversation: the given Message-IDs themselves,
    /// and anything whose References or In-Reply-To mention them. Only the first 8 distinct ids are searched,
    /// so callers put the important ones (root, the message itself) first.
    public func conversation(folder serverPath: String, messageIDs: [String]) async throws -> [MessageSummary] {
        let ids = MessageID.unique(messageIDs).prefix(8)
        guard !ids.isEmpty else { return [] }
        let keys = ids.flatMap { id in ["Message-ID", "References", "In-Reply-To"].map { [Part.text("HEADER \($0) "), .astring(id)] } }
        return try await searchSummaries(IMAPClient.anyOf(keys), in: serverPath, limit: 200)
    }

    /// UIDs of the messages in a folder with any of these Message-IDs (one SEARCH for all of them).
    public func uids(withMessageIDs messageIDs: [String], in serverPath: String) async throws -> [UInt32] {
        let ids = Array(Set(messageIDs.compactMap(MessageID.normalize))).sorted()
        guard !ids.isEmpty else { return [] }
        try await select(serverPath)
        return try await searchUIDs(IMAPClient.anyOf(ids.map { [.text("HEADER Message-ID "), .astring($0)] }))
    }

    /// `UID SEARCH k1` or `UID SEARCH OR k1 OR k2 … kn`.
    static func anyOf(_ keys: [[Part]]) -> [Part] {
        var parts: [Part] = [.text("UID SEARCH")]
        for (i, k) in keys.enumerated() {
            parts.append(.text(i < keys.count - 1 ? " OR " : " "))
            parts += k
        }
        return parts
    }

    /// Selects the folder, runs a UID SEARCH and fetches the summaries of the newest `limit` hits.
    private func searchSummaries(_ parts: [Part], in serverPath: String, limit: Int) async throws -> [MessageSummary] {
        try await select(serverPath)
        let uids = try await searchUIDs(parts)
        return try await summaries(folder: serverPath, uids: Array(uids.sorted().suffix(limit)))
    }

    /// Runs a UID SEARCH and returns the UIDs of its `* SEARCH` lines.
    private func searchUIDs(_ parts: [Part]) async throws -> [UInt32] {
        let r = try await command(parts, name: "SEARCH")
        return r.untagged.filter { $0.first?.text?.uppercased() == "SEARCH" }
            .flatMap { $0.dropFirst().compactMap { $0.text.flatMap { UInt32($0) } } }
    }

    /// Full RFC 5322 source of one message (does not set \Seen).
    public func fetchMessage(folder serverPath: String, uid: UInt32) async throws -> Data {
        try await select(serverPath)
        let r = try await command("UID FETCH \(uid) (UID BODY.PEEK[])")
        for line in r.untagged {
            guard line.count >= 3, line[1].text?.uppercased() == "FETCH", let items = line[2].list else { continue }
            let map = IMAPClient.fetchMap(items)
            if map["UID"]?.int.map(UInt32.init) == uid, let body = map["BODY[]"]?.data { return body }
        }
        throw IMAPError.protocolError("message \(uid) not found")
    }

    /// A message's BODYSTRUCTURE and header (BODY.PEEK[HEADER]); nil when the server sent no usable structure.
    public func fetchStructure(folder serverPath: String, uid: UInt32) async throws -> (structure: BodyStructure, header: Data)? {
        try await select(serverPath)
        let map = try await fetchItems(uid: uid, "(UID BODYSTRUCTURE BODY.PEEK[HEADER])")
        guard let s = map["BODYSTRUCTURE"].flatMap(BodyStructure.parse), let header = map["BODY[HEADER]"]?.data else { return nil }
        return (s, header)
    }

    /// Raw (still transfer-encoded) content of some sections of one message, keyed by section as given
    /// (e.g. "1.2", "2.MIME"); a section the server did not send is missing. Does not set \Seen.
    public func fetchSections(folder serverPath: String, uid: UInt32, sections: [String]) async throws -> [String: Data] {
        let sections = sections.map { $0.uppercased() }
        guard !sections.isEmpty else { return [:] }
        guard sections.allSatisfy({ s in !s.isEmpty && s.unicodeScalars.allSatisfy { ("0"..."9").contains($0) || ("A"..."Z").contains($0) || $0 == "." } }) else {
            throw IMAPError.protocolError("invalid section")
        }
        try await select(serverPath)
        let map = try await fetchItems(uid: uid, "(UID " + sections.map { "BODY.PEEK[\($0)]" }.joined(separator: " ") + ")")
        var out: [String: Data] = [:]
        for s in sections { if let d = map["BODY[\(s)]"]?.data { out[s] = d } }
        return out
    }

    /// The items of the FETCH responses for this UID (merged if the server splits them over several lines).
    private func fetchItems(uid: UInt32, _ items: String) async throws -> [String: IMAPValue] {
        let r = try await command("UID FETCH \(uid) \(items)")
        var map: [String: IMAPValue] = [:]
        for line in r.untagged {
            guard line.count >= 3, line[1].text?.uppercased() == "FETCH", let items = line[2].list else { continue }
            let m = IMAPClient.fetchMap(items)
            if m["UID"]?.int.map(UInt32.init) == uid { map.merge(m) { $1 } }
        }
        return map
    }

    public func setFlags(folder serverPath: String, uids: [UInt32], add: [String] = [], remove: [String] = []) async throws {
        guard !uids.isEmpty else { return }
        try await select(serverPath)
        if !add.isEmpty { try await command("UID STORE \(IMAPClient.uidSet(uids)) +FLAGS.SILENT (\(add.joined(separator: " ")))") }
        if !remove.isEmpty { try await command("UID STORE \(IMAPClient.uidSet(uids)) -FLAGS.SILENT (\(remove.joined(separator: " ")))") }
    }

    public func move(folder serverPath: String, uids: [UInt32], to target: String) async throws {
        guard !uids.isEmpty else { return }
        try await select(serverPath)
        let set = IMAPClient.uidSet(uids)
        if has("MOVE") {
            try await command([.text("UID MOVE \(set) "), .astring(target)], name: "MOVE")
        } else {
            try await command([.text("UID COPY \(set) "), .astring(target)], name: "COPY")
            try await expunge(uids: uids)
        }
    }

    /// Permanently removes messages.
    public func expunge(folder serverPath: String, uids: [UInt32]) async throws {
        guard !uids.isEmpty else { return }
        try await select(serverPath)
        try await expunge(uids: uids)
    }

    private func expunge(uids: [UInt32]) async throws {
        let set = IMAPClient.uidSet(uids)
        try await command("UID STORE \(set) +FLAGS.SILENT (\\Deleted)")
        if has("UIDPLUS") {
            try await command("UID EXPUNGE \(set)")
            return
        }
        // A plain EXPUNGE removes every message flagged \Deleted, including ones another client
        // only marked. Unmark those for the duration of the EXPUNGE and mark them again afterwards.
        let ours = Set(uids)
        let others = try await searchUIDs([.text("UID SEARCH DELETED")]).filter { !ours.contains($0) }
        guard !others.isEmpty else {
            try await command("EXPUNGE")
            return
        }
        let otherSet = IMAPClient.uidSet(others)
        try await command("UID STORE \(otherSet) -FLAGS.SILENT (\\Deleted)")
        do {
            try await command("EXPUNGE")
        } catch {
            _ = try? await command("UID STORE \(otherSet) +FLAGS.SILENT (\\Deleted)")
            throw error
        }
        try await command("UID STORE \(otherSet) +FLAGS.SILENT (\\Deleted)")
    }

    /// Appends a message; returns its UID when the server supports UIDPLUS.
    @discardableResult
    public func append(folder serverPath: String, message: Data, flags: [String] = []) async throws -> UInt32? {
        let f = flags.isEmpty ? "" : "(\(flags.joined(separator: " "))) "
        let r = try await command([.text("APPEND "), .astring(serverPath), .text(" \(f)"), .literal(message)], name: "APPEND")
        if let code = r.code, code.count >= 3, code[0].text?.uppercased() == "APPENDUID" {
            return code[2].text.flatMap { UInt32($0) }
        }
        if selected?.path == serverPath { selected = nil } // force re-select to see the new message
        return nil
    }

    // MARK: IDLE

    /// Waits for mailbox changes with IDLE (or polls with NOOP if unsupported). Returns after a change or `timeout`.
    /// IDLE holds the connection's command slot from writing `IDLE` until the server's tagged reply to DONE,
    /// so no other command is written in between; a command issued meanwhile ends the IDLE and runs after it.
    public func idle(folder serverPath: String, timeout: TimeInterval = 25 * 60) async throws -> IdleResult {
        while true {
            try await select(serverPath)
            guard has("IDLE") else {
                try await Task.sleep(nanoseconds: UInt64(min(timeout, 60) * 1_000_000_000))
                let before = selected?.exists
                let r = try await command("NOOP")
                if before != selected?.exists { return .changed }
                return r.untagged.reduce(IdleResult.timeout) { $0.merged(.of($1)) }
            }
            await acquireSlot()
            // Another command may have selected a different folder while we waited for the slot.
            if selected?.path == serverPath { break }
            releaseSlot()
        }
        defer { releaseSlot() }
        guard let io else { throw TransportError.closed }
        let tag = nextTag()
        // Set before the first suspension point: a command issued from here on sees the IDLE and ends it.
        let done = DoneSender(io: io)
        idleDone = done
        defer { idleDone = nil }
        // Commands queued behind this IDLE before it took the slot must not wait for its timeout.
        if !slotWaiters.isEmpty { await done.send() }
        // IDLE waits for the server for up to `timeout`; normal commands keep the short read timeout.
        let normalTimeout = io.readTimeout
        io.readTimeout = timeout + 60
        defer { io.readTimeout = normalTimeout }
        let timer = Task {
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            await done.send()
        }
        defer { timer.cancel() }
        var result = IdleResult.timeout
        do {
            try await io.write("\(tag) IDLE\r\n")
            while true {
                let r = try await readResponse()
                switch r {
                case .continuation:
                    // "+ idling": from now on DONE may be written (a stop requested earlier is sent now).
                    idleAccepted = true
                    await done.idling()
                case .untagged(let v):
                    track(v)
                    let change = IdleResult.of(v)
                    if change != .timeout {
                        // Replies read after DONE still count: a FETCH followed by EXISTS is new mail.
                        result = result.merged(change)
                        await done.send()
                    }
                case .tagged(let t, let status, _, let text):
                    guard t == tag else { continue }
                    if status != "OK" { throw IMAPError.commandFailed(command: "IDLE", status: status, text: text) }
                    return result
                }
            }
        } catch {
            // Cancelled or cut off mid-IDLE: the connection may still be idling, so it can't be reused.
            if !(error is IMAPError) { disconnect() }
            throw error
        }
    }

    /// Stops IDLE from outside the read loop (timer, change or cancellation).
    public func stopIdle() async {
        await idleDone?.send()
    }

    // MARK: Helpers

    static func uidSet(_ uids: [UInt32]) -> String {
        let sorted = Array(Set(uids)).sorted()
        var ranges: [String] = []
        var start = sorted.first ?? 0
        var prev = start
        for u in sorted.dropFirst() {
            if u == prev + 1 { prev = u; continue }
            ranges.append(start == prev ? "\(start)" : "\(start):\(prev)")
            start = u
            prev = u
        }
        if !sorted.isEmpty { ranges.append(start == prev ? "\(start)" : "\(start):\(prev)") }
        return ranges.joined(separator: ",")
    }

    static func fetchMap(_ items: [IMAPValue]) -> [String: IMAPValue] {
        var map: [String: IMAPValue] = [:]
        var k = 0
        while k + 1 < items.count {
            var key = items[k].text?.uppercased() ?? ""
            // BODY[HEADER.FIELDS (FROM ...)] → normalise to BODY[HEADER.FIELDS]; strip partial "<0>"
            if key.hasPrefix("BODY[HEADER.FIELDS") { key = "BODY[HEADER.FIELDS]" }
            if let lt = key.firstIndex(of: "<"), key.hasSuffix(">") { key = String(key[..<lt]) }
            map[key] = items[k + 1]
            k += 2
        }
        return map
    }

    static let imapDate = DateFormatter.posix("d-MMM-yyyy HH:mm:ss Z", timeZone: nil)

    /// Invitations are usually multipart, so the top-level type alone misses most of them.
    static func looksLikeInvite(contentType: HeaderValue, contentClass: String?, subject: String) -> Bool {
        if contentType.value == "text/calendar" || contentType.params["method"] != nil { return true }
        if contentClass?.lowercased().contains("calendarmessage") == true { return true }
        let prefixes = ["invitation:", "updated invitation:", "einladung:", "aktualisierte einladung:", "invitation updated:"]
        let lower = subject.lowercased()
        return prefixes.contains { lower.hasPrefix($0) }
    }

    static func summary(from line: [IMAPValue], folder: String) -> MessageSummary? {
        guard line.count >= 3, line[1].text?.uppercased() == "FETCH", let items = line[2].list else { return nil }
        let map = fetchMap(items)
        guard let uid = map["UID"]?.int else { return nil }
        let headers = MessageHeaders(parsing: map["BODY[HEADER.FIELDS]"]?.data ?? Data())
        let internalDate = map["INTERNALDATE"]?.text.flatMap { imapDate.date(from: $0.trimmingCharacters(in: .whitespaces)) }
        let date = headers["Date"].flatMap(RFC822Date.parse) ?? internalDate ?? Date(timeIntervalSince1970: 0)
        let ct = HeaderValue(headers["Content-Type"] ?? "text/plain")
        let subject = EncodedWord.decode(headers["Subject"] ?? "")
        return MessageSummary(
            uid: UInt32(uid),
            folder: folder,
            flags: Set(map["FLAGS"]?.list?.compactMap(\.text) ?? []),
            date: date,
            size: map["RFC822.SIZE"]?.int ?? 0,
            from: EmailAddress.parseList(headers["From"] ?? ""),
            to: EmailAddress.parseList(headers["To"] ?? ""),
            cc: EmailAddress.parseList(headers["Cc"] ?? ""),
            subject: subject,
            messageID: MessageID.normalize(headers["Message-ID"]),
            hasAttachments: ct.value == "multipart/mixed",
            isInvite: IMAPClient.looksLikeInvite(contentType: ct, contentClass: headers["Content-Class"], subject: subject),
            inReplyTo: MessageID.normalize(headers["In-Reply-To"]),
            references: MessageThreads.ids(in: headers["References"] ?? "")
        )
    }
}

/// Ensures DONE is written exactly once per IDLE, and only after the server's "+ idling" continuation.
actor DoneSender {
    private let io: BufferedStream
    private var requested = false
    private var isIdling = false
    private var sent = false

    init(io: BufferedStream) {
        self.io = io
    }

    /// Asks to end the IDLE; deferred until the server has acknowledged it.
    func send() async {
        requested = true
        await flush()
    }

    /// The server answered IDLE with a continuation.
    func idling() async {
        isIdling = true
        await flush()
    }

    private func flush() async {
        guard requested, isIdling, !sent else { return }
        sent = true
        try? await io.write("DONE\r\n")
    }
}
