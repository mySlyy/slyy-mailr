import Foundation

/// Which connection an IMAP operation runs on.
public enum ReadPriority: Sendable {
    /// List loads, searches, syncs, prefetches: the main connection, in order.
    case background
    /// What the user is waiting for (opening a mail, an attachment): the reader's own connection, no retry after a timeout.
    case interactive
}

/// High-level mail operations for one account. Keeps a main command connection and a reader connection
/// (`ReadPriority.interactive`), both opened and reopened on demand.
public actor MailService {
    public let account: AccountSettings
    private let password: String
    /// OAuth accounts: a fresh access token for every new connection (tokens live about an hour).
    private let tokenSource: (@Sendable () async throws -> String)?
    private var client: IMAPClient?
    private var folderCache: [IMAPFolder] = []
    public let cache: MessageCache?

    public init(account: AccountSettings, password: String, cache: MessageCache? = nil, tokenSource: (@Sendable () async throws -> String)? = nil) {
        (self.account, self.password, self.cache, self.tokenSource) = (account, password, cache, tokenSource)
    }

    /// The password, or for OAuth accounts a current access token.
    func secret() async throws -> String { try await tokenSource?() ?? password }

    /// Verifies IMAP and SMTP credentials (used by account setup). For OAuth accounts `password` is the access token.
    public static func verify(_ account: AccountSettings, password: String) async throws {
        await (try await connectIMAP(account, password: password, tokenSource: nil)).logout()
        let smtp = SMTPClient(endpoint: account.smtp, heloName: heloName(account))
        try await smtp.connect(user: account.username, password: password, oauth: account.usesOAuth)
        await smtp.quit()
    }

    /// The name this app greets SMTP servers with (EHLO/HELO): the account's domain.
    static func heloName(_ account: AccountSettings) -> String { account.domain.isEmpty ? "slyy-mail.local" : account.domain }

    /// A logged-in IMAP connection: with the password, or for OAuth accounts a fresh access token.
    static func connectIMAP(_ account: AccountSettings, password: String, tokenSource: (@Sendable () async throws -> String)?) async throws -> IMAPClient {
        let c = IMAPClient(endpoint: account.imap)
        try await c.connect(user: account.username, password: try await tokenSource?() ?? password, oauth: account.usesOAuth)
        return c
    }

    func imap(_ priority: ReadPriority = .background) async throws -> IMAPClient {
        if let open = priority == .interactive ? readerClient : client, await open.isConnected { return open }
        let c = try await Self.connectIMAP(account, password: password, tokenSource: tokenSource)
        if priority == .interactive { readerClient = c } else { client = c }
        return c
    }

    /// One IMAP operation at a time per connection: an operation is several commands (SELECT + FETCH) that must not interleave.
    private let lock = AsyncLock()
    /// The reader's connection (`.interactive`): opened on first use, so opening a mail never waits behind list loads, searches or syncs.
    /// With the watcher's IDLE that is 3 per account (Dovecot allows 10 per user and IP by default, mail_max_userip_connections).
    private var readerClient: IMAPClient?
    private let readerLock = AsyncLock()

    /// Runs an IMAP operation exclusively on the connection for `priority`, reconnecting once if the connection dropped. `retry: false` for
    /// operations that are not safe to repeat (APPEND, MOVE/COPY, EXPUNGE, folder CREATE/RENAME/DELETE): the server may have carried them
    /// out before the connection dropped, so a replay could e.g. file a second Sent copy. Those surface the error instead; the dropped
    /// connection is still discarded so the next call reconnects. `.interactive` does not retry after a timeout (the reader offers Try
    /// again instead of waiting twice as long); a connection found closed (e.g. the server's idle logout) is still reopened once. Throws
    /// `CancellationError` when the calling task is cancelled while waiting for the connection, and (interactive) while the operation runs:
    /// see `run(_:on:_:)`. A cancelled operation is never retried.
    func withIMAP<T>(retry: Bool = true, priority: ReadPriority = .background, _ op: (IMAPClient) async throws -> T) async throws -> T {
        try await (priority == .interactive ? readerLock : lock).run {
            do {
                return try await run(op, on: try await imap(priority), priority)
            } catch let e as TransportError {
                if priority == .interactive { readerClient = nil } else { client = nil }
                try Task.checkCancellation()
                guard retry, !(priority == .interactive && e == .timeout) else { throw e }
                return try await run(op, on: try await imap(priority), priority)
            }
        }
    }

    /// The interactive operation running on the reader connection (`run`), so a late cancellation closes only that one.
    private var readerOp = 0
    private var readerRunning: Int?

    /// Runs `op` on `c`. An interactive operation cancelled while it runs (a stale body load, Try again after a timeout,
    /// a closed window, an attachment no longer wanted) closes the reader connection: its read ends at once instead of
    /// holding the reader until the read timeout, and the next interactive read reconnects. It throws `CancellationError`.
    private func run<T>(_ op: (IMAPClient) async throws -> T, on c: IMAPClient, _ priority: ReadPriority) async throws -> T {
        guard priority == .interactive else { return try await op(c) }
        readerOp &+= 1
        let id = readerOp
        readerRunning = id
        defer { if readerRunning == id { readerRunning = nil } }
        do {
            return try await withTaskCancellationHandler {
                try await op(c)
            } onCancel: { Task { await self.closeReader(c, op: id) } }
        } catch where Task.isCancelled {
            await c.disconnect() // a command may be half done (its answer still coming): never reuse the connection
            throw CancellationError()
        }
    }

    private func closeReader(_ c: IMAPClient, op id: Int) async {
        guard readerRunning == id else { return } // finished meanwhile: the connection serves the next read
        await c.disconnect()
    }

    /// Closes both command connections (main and reader).
    public func disconnect() async {
        await client?.logout()
        client = nil
        await readerClient?.logout()
        readerClient = nil
    }

    // MARK: Folders & messages

    public func folders() async throws -> [IMAPFolder] {
        let list = try await withIMAP { try await $0.listFolders() }
        folderCache = list
        return list
    }

    public func folder(_ use: SpecialUse) async throws -> IMAPFolder? {
        if folderCache.isEmpty { _ = try await folders() }
        return folderCache.first { $0.specialUse == use }
    }

    /// Server path of a special folder, creating it if missing (under "INBOX." where every folder lives below the
    /// Inbox, as on Courier and Dovecot with an INBOX. namespace prefix, which refuse folders beside it).
    public func folderPath(_ use: SpecialUse) async throws -> String {
        if let f = try await folder(use) { return f.serverPath }
        guard use != .inbox else { return "INBOX" }
        var name = use.rawValue.capitalized // Sent, Drafts, Trash, Junk, Archive, All, Flagged
        let others = folderCache.filter { $0.specialUse != .inbox }
        if let d = folderCache.first(where: { $0.specialUse == .inbox })?.delimiter, !d.isEmpty, !others.isEmpty,
           others.allSatisfy({ $0.path.uppercased().hasPrefix("INBOX" + d) }) {
            name = "INBOX" + d + name
        }
        try await withIMAP(retry: false) { try await $0.createFolder(name) }
        _ = try await folders()
        return try await folder(use)?.serverPath ?? ModifiedUTF7.encode(name)
    }

    public func messages(in folder: String, page: Int) async throws -> (messages: [MessageSummary], total: Int) {
        try await withIMAP { c in
            let r = try await c.summaries(folder: folder, page: page)
            await checkValidity(c, folder: folder)
            if page == 0 { cache?.storeSummaries(r.messages, folder: folder, account: account.id) }
            return r
        }
    }

    /// The Inbox's unread count by one STATUS (no folder list): cheap to poll for accounts not shown ("3 unread in Privat").
    public func inboxUnread() async throws -> Int { try await withIMAP { try await $0.status("INBOX").1 } }

    /// Unread messages of a folder (the "n unread" filter), newest first, each once.
    public func unread(in folder: String) async throws -> [MessageSummary] { try await withIMAP { try await $0.unread(folder: folder) } }

    public func search(in folder: String, text: String) async throws -> [MessageSummary] {
        try await withIMAP { try await $0.search(folder: folder, text: text) }
    }

    /// Mail exchanged with these addresses in the given folders, newest first; one copy per Message-ID. A folder that fails is skipped.
    public func correspondence(with addresses: [String], in folders: [String], perFolder: Int = 50) async -> [MessageSummary] {
        var all: [MessageSummary] = []
        for f in folders {
            if let r = try? await withIMAP({ try await $0.correspondence(folder: f, addresses: addresses, limit: perFolder) }) { all += r }
        }
        return MessageThreads.unique(all.sorted { $0.date > $1.date })
    }

    /// Full message; served from cache when present (and cached when fetched). Marks it as read on the server.
    /// `priority: .interactive` for the mail the user opened: it runs on the reader connection, not behind background work.
    public func message(_ s: MessageSummary, markSeen: Bool = true, priority: ReadPriority = .background) async throws -> ParsedMessage {
        try await read(s, textFirst: false, markSeen: markSeen, priority: priority)
    }

    /// The message's text first: headers, the text/plain, text/html and calendar parts, and inline cid images while they are small
    /// (`TextFirst.inlineImageBudget`), without the attachments. Two FETCHes (BODYSTRUCTURE + header, then only those sections). Parts left
    /// out are listed in `pendingAttachments` (metadata only; `isComplete` false); load one with `attachmentData`, or everything with
    /// `message` (which caches the source). A cached source, a single-part message, nothing to leave out, or anything unexpected (no usable
    /// BODYSTRUCTURE, a section missing) gives the full message instead (cached like `message`; `isComplete` true). Does not set \Seen
    /// unless `markSeen`.
    public func messageText(_ s: MessageSummary, priority: ReadPriority = .interactive, markSeen: Bool = false) async throws -> ParsedMessage {
        try await read(s, textFirst: true, markSeen: markSeen, priority: priority)
    }

    /// `message` and `messageText`: cached source, else text first (if asked) or whole (cached); then \Seen if asked. Parsed after.
    private func read(_ s: MessageSummary, textFirst wantsText: Bool, markSeen: Bool, priority: ReadPriority) async throws -> ParsedMessage {
        let m: ParsedMessage
        if let cached = cache?.body(uid: s.uid, folder: s.folder, account: account.id) {
            m = ParsedMessage(data: cached)
        } else {
            let (text, source): (ParsedMessage?, Data?) = try await withIMAP(priority: priority) { c in
                if wantsText, let partial = try await textFirst(c, s) { return (partial, nil) }
                let data = try await c.fetchMessage(folder: s.folder, uid: s.uid).source
                await checkValidity(c, folder: s.folder)
                return (nil, data)
            }
            if let source { cache?.storeBody(source, uid: s.uid, folder: s.folder, account: account.id) }
            m = text ?? ParsedMessage(data: source ?? Data())
        }
        if markSeen && !s.isSeen {
            try? await withIMAP(priority: priority) { try await $0.setFlags(folder: s.folder, uids: [s.uid], add: ["\\Seen"]) }
        }
        return m
    }

    /// The text-first message, or nil to fetch whole (also on IMAP errors); a missing folder or transport error passes to `withIMAP`.
    private func textFirst(_ c: IMAPClient, _ s: MessageSummary) async throws -> ParsedMessage? {
        do {
            guard let (structure, header) = try await c.fetchStructure(folder: s.folder, uid: s.uid) else { return nil }
            await checkValidity(c, folder: s.folder)
            guard let plan = TextFirst.plan(structure) else { return nil }
            let bodies = try await c.fetchSections(folder: s.folder, uid: s.uid, sections: plan.fetch.map(\.section))
            return TextFirst.message(header: header, structure: structure, plan: plan, bodies: bodies)
        } catch let e as IMAPError where !e.isMissingMailbox { return nil }
    }

    /// The decoded content of one part (`AttachmentInfo.part`) of a message: from the cached source when there is one,
    /// else `UID FETCH (BODY.PEEK[part.MIME] BODY.PEEK[part])`. An attached mail (message/rfc822) comes as its source.
    public func attachmentData(_ s: MessageSummary, part: String, priority: ReadPriority = .interactive) async throws -> Data {
        if let cached = cache?.body(uid: s.uid, folder: s.folder, account: account.id), let p = MIMEParser.parse(cached).section(part) {
            return p.body
        }
        let sections = try await withIMAP(priority: priority) { try await $0.fetchSections(folder: s.folder, uid: s.uid, sections: [part + ".MIME", part]) }
        guard let raw = sections[part.uppercased()] else { throw IMAPError.protocolError("part \(part) of message \(s.uid) not found") }
        let encoding = sections[part.uppercased() + ".MIME"].flatMap { MessageHeaders(parsing: $0)["Content-Transfer-Encoding"] }
        return MIMEParser.decodeTransfer(raw, encoding: encoding)
    }

    /// Cached UIDs belong to one UIDVALIDITY: when the server reports another (mailbox recreated), the folder's cache is dropped.
    private func checkValidity(_ c: IMAPClient, folder: String) async {
        guard let sel = await c.selected, sel.path == folder else { return }
        cache?.validate(uidValidity: sel.uidValidity, folder: folder, account: account.id)
    }

    /// The message with this Message-ID (e.g. a follow-up task's mail), wherever it is now: `preferring` first, then Inbox, Archive, the
    /// other folders, Sent, last Junk and Trash (Drafts are skipped). nil when no folder has it; a folder that fails is skipped.
    public func message(withID messageID: String, preferring: [String] = []) async throws -> MessageSummary? {
        guard let id = MessageID.normalize(messageID) else { return nil }
        let rank: [SpecialUse?: Int] = [.inbox: 0, .archive: 1, nil: 2, .sent: 3, .all: 4, .flagged: 4, .junk: 5, .trash: 6]
        let list = try await folders().filter { $0.isSelectable && $0.specialUse != .drafts }
        let ordered = list.sorted { (rank[$0.specialUse] ?? 2) < (rank[$1.specialUse] ?? 2) }.map(\.serverPath)
        for folder in preferring.filter(ordered.contains) + ordered.filter({ !preferring.contains($0) }) {
            let hits = try? await withIMAP { c in try await c.summaries(folder: folder, uids: try await c.uids(withMessageIDs: [id], in: folder)) }
            if let newest = hits?.max(by: { $0.uid < $1.uid }) { return newest }
        }
        return nil
    }

    /// The whole conversation of a message: from its folder and from Sent (your replies), oldest first.
    public func conversation(of s: MessageSummary) async throws -> [MessageSummary] {
        // Root first, the message itself second, then its parent and the newer references (only 8 are searched).
        let ids = MessageID.unique([s.references?.first, s.messageID, s.inReplyTo].compactMap { $0 } + (s.references ?? []).reversed())
        guard !ids.isEmpty else { return [s] }
        // The message's folder, Sent (my replies), the Inbox (their replies, when a Sent message is opened) and the archive
        // (earlier mails of an archived conversation; All Mail without an Archive, as `archive` uses), never created here.
        var folders = [s.folder]
        for use in [SpecialUse.sent, .inbox] { if let f = try? await folderPath(use), !folders.contains(f) { folders.append(f) } }
        var archive = try? await folder(.archive)
        if archive == nil { archive = try? await folder(.all) }
        if let f = archive?.serverPath, !folders.contains(f) { folders.append(f) }
        func search(_ ids: [String]) async -> [MessageSummary] {
            var found: [MessageSummary] = []
            for f in folders { found += (try? await withIMAP { try await $0.conversation(folder: f, messageIDs: ids) }) ?? [] }
            return found
        }
        var all = await search(ids)
        // Second round: replies to replies that only reference intermediate messages.
        let asked = Set(ids.compactMap(MessageID.key))
        let more = MessageID.unique(all.filter { $0.threadKey.map { !asked.contains($0) } ?? false }.compactMap(\.messageID))
        if !more.isEmpty { all += await search(more) }
        return MessageThreads.conversation(of: s, among: all)
    }

    public func setFlag(_ flag: String, on: Bool, for messages: [MessageSummary]) async throws {
        try await setFlags(add: on ? [flag] : [], remove: on ? [] : [flag], for: messages)
    }

    /// Adds and removes flags in one go per folder (e.g. $NotJunk instead of $Junk). All folders in one turn on the connection:
    /// a list fetched between two of them would show the old flags again.
    public func setFlags(add: [String] = [], remove: [String] = [], for messages: [MessageSummary]) async throws {
        guard !messages.isEmpty else { return }
        try await withIMAP { c in
            for (folder, group) in Dictionary(grouping: messages, by: \.folder) {
                let uids = group.map(\.uid)
                try await c.setFlags(folder: folder, uids: uids, add: add, remove: remove)
                cache?.changeFlags(add: add, remove: remove, uids: uids, folder: folder, account: account.id)
            }
        }
    }

    public func move(_ messages: [MessageSummary], to target: String) async throws {
        for (folder, group) in Dictionary(grouping: messages, by: \.folder) where folder != target {
            let uids = group.map(\.uid)
            try await withIMAP(retry: false) { try await $0.move(folder: folder, uids: uids, to: target) }
            for u in uids { cache?.removeBody(uid: u, folder: folder, account: account.id) }
        }
    }

    /// Moves messages to `target` of another account (`other`): each one's source, flags (\Seen, \Flagged, \Answered, \Draft) and
    /// INTERNALDATE are appended there; per folder, those appended then go here for good (UID STORE \Deleted + UID EXPUNGE).
    /// Needs UIDPLUS here (a plain EXPUNGE would also remove what other clients marked), checked before anything is copied.
    /// The first failure is thrown once the mail appended before it is gone here; the rest stays.
    public func move(_ messages: [MessageSummary], to target: String, in other: MailService) async throws {
        for (folder, group) in Dictionary(grouping: messages, by: \.folder) {
            var appended: [UInt32] = []
            var failure: (any Error)?
            for s in group where failure == nil {
                do {
                    let m = try await withIMAP { c in
                        guard await c.has("UIDPLUS") else { throw IMAPError.unsupported("UID EXPUNGE") }
                        return try await c.fetchMessage(folder: folder, uid: s.uid)
                    }
                    let flags = m.flags.filter { ["\\seen", "\\flagged", "\\answered", "\\draft"].contains($0.lowercased()) }
                    _ = try await other.withIMAP(retry: false) {
                        try await $0.append(folder: target, message: m.source, flags: flags, date: m.date)
                    }
                    appended.append(s.uid)
                } catch { failure = error }
            }
            try await withIMAP(retry: false) { try await $0.expunge(folder: folder, uids: appended) }
            for u in appended { cache?.removeBody(uid: u, folder: folder, account: account.id) }
            if let failure { throw failure }
        }
    }

    /// Moves to Trash, or deletes permanently when already in Trash.
    public func delete(_ messages: [MessageSummary]) async throws {
        let trash = try await folderPath(.trash)
        let inTrash = messages.filter { $0.folder == trash }
        let others = messages.filter { $0.folder != trash }
        if !others.isEmpty { try await move(others, to: trash) }
        if !inTrash.isEmpty { try await withIMAP(retry: false) { try await $0.expunge(folder: trash, uids: inTrash.map(\.uid)) } }
    }

    /// Undo of `delete`: moves messages that were moved to the Trash back to the folder they came from (each summary's `folder`), found in
    /// the Trash by Message-ID (newest copy). Returns how many came back; one without Message-ID, or no longer in the Trash, is skipped.
    @discardableResult
    public func restoreFromTrash(_ messages: [MessageSummary]) async throws -> Int {
        let trash = try await folderPath(.trash)
        let wanted = messages.filter { $0.folder != trash && $0.threadKey != nil }
        guard !wanted.isEmpty else { return 0 }
        // One SEARCH for all Message-IDs, then their headers tell which Trash copy is which (newest wins).
        let copies = try await withIMAP { c in
            try await c.summaries(folder: trash, uids: try await c.uids(withMessageIDs: wanted.compactMap(\.messageID), in: trash))
        }
        var newest = Dictionary(copies.compactMap { c in c.threadKey.map { ($0, c.uid) } }) { max($0, $1) }
        let back = wanted.compactMap { m in m.threadKey.flatMap { newest.removeValue(forKey: $0) }.map { (m.folder, $0) } }
        let byFolder = Dictionary(grouping: back, by: \.0).mapValues { $0.map(\.1) }
        for (folder, uids) in byFolder { try await withIMAP(retry: false) { try await $0.move(folder: trash, uids: uids, to: folder) } }
        return back.count
    }

    /// Archive folder; on Gmail (no \\Archive, but \\All) archiving means moving to All Mail, which removes the Inbox label.
    public func archive(_ messages: [MessageSummary]) async throws {
        if try await folder(.archive) == nil, let all = try await folder(.all) { return try await move(messages, to: all.serverPath) }
        try await move(messages, to: try await folderPath(.archive))
    }

    public func createFolder(_ name: String) async throws { try await withIMAP(retry: false) { try await $0.createFolder(name) } }

    public func renameFolder(_ f: IMAPFolder, to name: String) async throws {
        let newPath = f.delimiter.isEmpty || f.depth == 0 ? name : (f.path.components(separatedBy: f.delimiter).dropLast() + [name]).joined(separator: f.delimiter)
        try await withIMAP(retry: false) { try await $0.renameFolder(f.serverPath, to: newPath) }
    }

    public func deleteFolder(_ f: IMAPFolder) async throws { try await withIMAP(retry: false) { try await $0.deleteFolder(f.serverPath) } }

    // MARK: Sending

    /// Sends via SMTP, then files a copy in Sent and removes the draft it came from. Throws only when the mail did not go out. Returns why
    /// the copy could not be filed in Sent (the folder could not be found or created, the server refused the APPEND, e.g. over quota), nil
    /// when it was filed (or the server files it itself): the mail is out either way, but the user should know the copy is missing.
    @discardableResult
    public func send(_ message: OutgoingMessage, replacingDraft draftUID: UInt32? = nil) async throws -> (any Error)? {
        let data = try await deliver(message)
        var copyError: (any Error)?
        if !account.serverSavesSent {
            func fileCopy() async throws {
                let sent = try await folderPath(.sent)
                _ = try await withIMAP(retry: false) { try await $0.append(folder: sent, message: data, flags: ["\\Seen"]) }
            }
            do {
                do { try await fileCopy() } catch let e as IMAPError where e.isMissingMailbox {
                    folderCache = [] // Sent renamed or deleted in another app since the folder list: find or create it anew
                    try await fileCopy()
                }
            } catch { copyError = error }
        }
        // The draft this came from: its UID if known and every copy with its Message-ID (drafts keep one across
        // autosaves), so no older copy (a failed expunge, a lost UID) shows up in Drafts after sending.
        if let drafts = try? await folderPath(.drafts) {
            try? await withIMAP(retry: false) { c in
                var uids = Set((try? await c.uids(withMessageIDs: [message.messageID], in: drafts)) ?? [])
                if let draftUID { uids.insert(draftUID) }
                try await c.expunge(folder: drafts, uids: uids.sorted(), markOnly: true)
            }
        }
        return copyError
    }

    /// Saves a draft (replacing the previous version); returns the new UID. Without UIDPLUS the APPEND reports no UID, so the copy is found
    /// by its Message-ID: pass the same `messageID` for every save of one draft. Without a previous UID (a recovered or reopened draft
    /// whose UID was lost) older copies are found by the Message-ID too, so none stays behind in Drafts.
    public func saveDraft(_ message: OutgoingMessage, replacing oldUID: UInt32?) async throws -> UInt32? {
        let drafts = try await folderPath(.drafts)
        var uid = try await withIMAP(retry: false) { try await $0.append(folder: drafts, message: message.render(bcc: true), flags: ["\\Draft", "\\Seen"]) }
        var stale = oldUID.map { [$0] } ?? []
        if uid == nil || oldUID == nil {
            // Every copy of this draft; without UIDPLUS the newest (highest UID) is the one just appended.
            let found = (try? await withIMAP { try await $0.uids(withMessageIDs: [message.messageID], in: drafts) }) ?? []
            if uid == nil { uid = found.max() }
            stale += found
        }
        stale = Array(Set(stale.filter { $0 != uid })).sorted()
        if !stale.isEmpty { try? await withIMAP(retry: false) { try await $0.expunge(folder: drafts, uids: stale, markOnly: true) } }
        return uid
    }

    /// Deletes every copy of a draft from Drafts: the known UID and all with its Message-ID (Discard in the writer).
    public func deleteDraft(messageID: String, uid: UInt32?) async throws {
        let drafts = try await folderPath(.drafts)
        try await withIMAP(retry: false) { c in
            var uids = Set(try await c.uids(withMessageIDs: [messageID], in: drafts))
            if let uid { uids.insert(uid) }
            try await c.expunge(folder: drafts, uids: uids.sorted(), markOnly: true)
        }
    }

    /// Sends an iTIP message (REQUEST/CANCEL/REPLY) as an email.
    public func sendCalendarMail(to recipients: [EmailAddress], subject: String, text: String, method: String, ics: String, from: EmailAddress? = nil) async throws {
        guard !recipients.isEmpty else { return }
        var msg = OutgoingMessage(from: from ?? account.address, to: recipients, subject: subject, text: text)
        msg.calendar = CalendarAttachment(method: method, ics: ics)
        try await deliver(msg)
    }

    /// Connect, send, quit over SMTP (quit also after a failed send); returns the rendered message.
    @discardableResult
    private func deliver(_ message: OutgoingMessage) async throws -> Data {
        let data = message.render()
        let smtp = SMTPClient(endpoint: account.smtp, heloName: Self.heloName(account))
        try await smtp.connect(user: account.username, password: try await secret(), oauth: account.usesOAuth)
        do {
            try await smtp.send(from: message.from.address, recipients: message.envelopeRecipients, data: data)
        } catch {
            await smtp.quit()
            throw error
        }
        await smtp.quit()
        return data
    }
}

/// What a watcher saw change in its folder.
public enum MailChange: Sendable, Equatable {
    /// Mail arrived or was removed.
    case messages
    /// Only flags changed (read, flagged elsewhere, or the echo of this app's own flag change).
    case flags
}

/// Watches one folder with IDLE on its own connection and calls `onChange` for new/removed mail and flag changes.
public actor MailWatcher {
    private let account: AccountSettings
    private let password: String
    private let tokenSource: (@Sendable () async throws -> String)?
    private var task: Task<Void, Never>?
    private var client: IMAPClient?
    /// Length of one backoff step (the delay doubles from 2 steps up to 300). Tests shorten it.
    var backoffUnit: UInt64 = 1_000_000_000
    /// A connection that worked this long counts as healthy even without IDLE (the backoff starts over).
    var healthyAfter: TimeInterval = 60

    public init(account: AccountSettings, password: String, tokenSource: (@Sendable () async throws -> String)? = nil) {
        (self.account, self.password, self.tokenSource) = (account, password, tokenSource)
    }

    /// `onLoginRejected`: password refused (changed elsewhere); the watcher stops, not retrying a dead password (could lock the account).
    public func start(folder: String = "INBOX", onChange: @escaping @Sendable (MailChange) async -> Void,
                      onLoginRejected: (@Sendable () async -> Void)? = nil) {
        task?.cancel()
        task = Task { [account, password, tokenSource, backoffUnit, healthyAfter] in
            var backoff: UInt64 = 2
            while !Task.isCancelled {
                // nil until logged in: a failed connect has already closed its connection.
                var c: IMAPClient?
                var connectedAt = Date()
                do {
                    let client = try await MailService.connectIMAP(account, password: password, tokenSource: tokenSource)
                    c = client
                    connectedAt = Date()
                    self.setClient(client)
                    while !Task.isCancelled {
                        let r = try await client.idle(folder: folder, timeout: 25 * 60)
                        backoff = 2 // the folder is watched: a later failure retries soon
                        if r == .changed { await onChange(.messages) } else if r == .flagsChanged { await onChange(.flags) }
                    }
                    await client.logout()
                } catch IMAPError.authenticationFailed {
                    await c?.logout()
                    await onLoginRejected?()
                    return
                } catch {
                    // A login alone does not reset the backoff: a server that then refuses SELECT or IDLE would
                    // otherwise be hit every 2 s forever. Only an accepted IDLE or a long-lived connection does.
                    if let c, await c.idleAccepted || Date().timeIntervalSince(connectedAt) >= healthyAfter { backoff = 2 }
                    // Each failed iteration (transport error, NO/BAD, cancel) frees its connection before retrying, or a login leaks.
                    await c?.logout()
                    try? await Task.sleep(nanoseconds: backoff * backoffUnit)
                    backoff = min(backoff * 2, 300)
                }
            }
        }
    }

    private func setClient(_ c: IMAPClient) { client = c }

    func setBackoffUnit(_ nanoseconds: UInt64, healthyAfter: TimeInterval = 60) {
        backoffUnit = nanoseconds
        self.healthyAfter = healthyAfter
    }

    public func stop() async {
        task.take()?.cancel()
        if let client {
            await client.stopIdle()
            await client.disconnect()
        }
        client = nil
    }
}
