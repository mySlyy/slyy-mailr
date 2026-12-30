import SwiftUI
import SlyyMailKit
import UserNotifications
import Security

enum SidebarItem: Hashable {
    case folder(String)
    case calendar
    case contacts
}

enum CalendarMode: String, CaseIterable, Identifiable {
    case agenda, day, week, month, year
    var id: String { rawValue }
    /// Its name: the raw value capitalised (Agenda, Day, Week, Month, Year; each a key in Localizable.strings).
    var title: LocalizedStringKey { LocalizedStringKey(rawValue.capitalized) }
    /// Modes offered in the switcher (Mac and iPad; the iPhone offers the agenda and the day).
    static let switcher: [CalendarMode] = [.day, .week, .month, .agenda]
    /// Days shown by the agenda list; ‹ › page by as many.
    static let agendaDays = 30
    /// Its key in the calendar, no modifier (not while typing): the first letter (d, w, a, y), but C for Month (M is Mail).
    var shortcut: KeyboardShortcut { KeyboardShortcut(KeyEquivalent(self == .month ? "c" : rawValue.first!), modifiers: []) }
    /// Day, Week and Month show the agenda panel on their right (Mac and iPad; Agenda already is one, Year has none).
    var hasAgendaPanel: Bool { [.day, .week, .month].contains(self) }

    /// The ISO 8601 week number: weeks start on Monday, as in every calendar view; week 1 holds the first Thursday.
    static func week(of date: Date) -> Int {
        var cal = Calendar(identifier: .iso8601)
        cal.timeZone = .current
        return cal.component(.weekOfYear, from: date)
    }

    /// One fetch for the shown range and the agenda panel's window; the panel is left out when that spans over a year.
    static func loadSpan(_ shown: (Date, Date), panel: (Date, Date)?) -> (Date, Date) {
        guard let panel else { return shown }
        let span = (min(shown.0, panel.0), max(shown.1, panel.1))
        return span.1.timeIntervalSince(span.0) <= 400 * 86_400 ? span : shown
    }
}

/// Where the calendar's right column (an open event or task, else the agenda beside Day, Week and Month) goes.
enum SidePanelPlacement: Equatable {
    case docked, overlay, hidden
    /// Window width that docks it (`wide`): the sidebar (232), the calendar at its narrowest with a header that fits
    /// (720) and the column (310). Narrower, the column would push the window's content past its edges.
    static let dockWidth: CGFloat = 232 + 720 + 310

    /// Wide: docked while something is open, or the agenda when the user keeps it there. Narrow: over the calendar
    /// while something is open, or the agenda the header's toggle opened. Otherwise (or nothing to show): hidden.
    static func of(wide: Bool, detail: Bool, agenda: Bool, docked: Bool, overlayOpen: Bool) -> Self {
        guard detail || agenda && (wide ? docked : overlayOpen) else { return .hidden }
        return wide ? .docked : .overlay
    }
}

enum ComposeKind {
    case new
    case to(EmailAddress)
    case reply(ParsedMessage)
    case replyAll(ParsedMessage)
    case forward(ParsedMessage)
    case draft(MessageSummary)
    /// A copy of any message as a new mail (same recipients, subject, text and attachments), to change and send again.
    case again(MessageSummary)
    case mailto(URL)
}

/// Editable state of a message being written.
struct ComposeDraft: Identifiable, Codable {
    var id = UUID()
    /// Send Later: when it goes out (kept in the crash journal, so it waits across quitting Mailr).
    var sendAt: Date?
    var to = ""
    var cc = ""
    var bcc = ""
    var subject = ""
    var body = ""
    var attachments: [OutgoingAttachment] = []
    var inReplyTo: String?
    var references: [String] = []
    var draftUID: UInt32?
    /// Message-ID of a draft reopened from Drafts; nil = from `id`. Same for every autosave, so a copy can be found without UIDPLUS.
    var messageID: String?
    var showCcBcc = false
    /// Meeting sent with this mail as an invitation (to To and Cc); nil = none. Optional so older journals (no meetings) still decode.
    var meeting: MeetingInvite?
    /// Video call link shown as a card while writing; added at the top of the text when sent.
    var videoURL: URL?
    var lastSaved: Date?
    /// Sender address (account address or an alias); nil = the account address.
    var from: SenderIdentity?
    /// Quoted original of a reply or forward, kept below the new text (shown and sent in the normal colour).
    var quoted = ""
    /// The original as HTML for the HTML part of a reply/forward (plain `quoted` stays for the text part and the editor).
    var quotedHTML: String?
    /// `quoted` as it came with `quotedHTML`: once the quote is edited (a signature removed), the edited text is sent.
    var quotedSource: String?
    /// Reopened after a crash (the editor says so).
    var recovered = false
    /// My reply text is written and sent in blue (Settings → Mail).
    var blueReply = false
    /// Colour of my reply text (#RRGGBB), taken from Settings when the reply is started.
    var replyColor = Slyy.replyDefaultHex
    /// The account the mail goes out through and is saved in: the one it was opened in, or the account of the From
    /// address picked (`switchSender`). A window left open while switching accounts keeps it. nil = the active account.
    var accountID: UUID?
    /// The mail this one answers (Reply, Reply all), remembered when the reply is started: it is marked answered once
    /// the reply has gone out, whatever the reader shows by then. nil for new mails, forwards and older journals.
    var repliedTo: RepliedMessage?
    /// The writer's signature chip: Auto (nil, also in older journals), none, or one of the library.
    var signatureChoice: SignatureChoice?
    /// The signature text last put in below "-- " (nil = the sender's default), to swap it and to see if it was edited.
    var signatureText: String?
    /// Colour of the signature block (#RRGGBB) in the HTML part; nil = petrol.
    var signatureColor: String?

    var fullBody: String {
        guard let videoURL else { return body }
        return JitsiRoom.descriptionBlock(videoURL) + "\n" + body
    }

    /// Text part: "[text](url)" links (⌘K) as "text (url)".
    var plainText: String { LinkMarkup.toPlain(fullBody) + quoted }

    /// HTML part: my text (blue for replies), the signature block in its colour, then the quote in the default colour.
    var html: String {
        // Markdown (bold, italic, code, lists, headings) only in my text; pasted snippets in the normal colour.
        let parts = HTMLText.splitSignature(fullBody)
        let mine = HTMLText.fromPlain(parts.text, quoteColor: blueReply ? "#1a1a1a" : "inherit", markdown: true)
        var top = blueReply ? HTMLText.colored(mine, replyColor, fallback: Slyy.replyDefaultHex) : mine
        if let sig = parts.signature {
            top += HTMLText.colored(HTMLText.fromPlain(sig), signatureColor ?? "", fallback: Signature.defaultColorHex)
        }
        if let quotedHTML, quoted == quotedSource { return top + quotedHTML }
        guard !quoted.isEmpty else { return top }
        return top + HTMLText.fromPlain(quoted)
    }

    var isEmpty: Bool { to.isEmpty && cc.isEmpty && subject.isEmpty && body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && attachments.isEmpty && videoURL == nil && meeting == nil }

    /// The signature as it goes below my text ("-- " line, then the signature); empty without one.
    static func signatureBlock(_ signature: String) -> String { signature.isEmpty ? "" : "\n\n" + signatureDelimiter + signature }
    static let signatureDelimiter = "-- \n"

    /// Changes the sender to `id` of account `accountID` (another account's address: the mail is sent and saved through it) and swaps the
    /// signature block if the old one is still in the text. Moving accounts forgets the old Drafts copy (its UID means nothing there).
    mutating func switchSender(to id: SenderIdentity, account accountID: UUID?, oldSignature: String, newSignature: String) {
        swapSignature(oldSignature, newSignature)
        from = id
        if let accountID, accountID != self.accountID {
            self.accountID = accountID
            draftUID = nil
            lastSaved = nil
        }
    }

    /// Puts signature `new` in place of the block of `old` if that is still in the text (else a new block goes at the end).
    /// `force`: an edited block (all from its "-- " line on) is replaced too, and a deleted one comes back.
    mutating func swapSignature(_ old: String, _ new: String, force: Bool = false) {
        let delimiter = Self.signatureDelimiter
        if !old.isEmpty, body.contains(delimiter + old) {
            // No signature: the whole block goes, with the blank line above it.
            let gone = new.isEmpty && body.contains(Self.signatureBlock(old)) ? Self.signatureBlock(old) : delimiter + old
            body = body.replacingOccurrences(of: gone, with: new.isEmpty ? "" : delimiter + new)
        } else if force {
            body = HTMLText.splitSignature(body).text.trimmingCharacters(in: .newlines) + Self.signatureBlock(new)
        } else if old.isEmpty, !new.isEmpty, !body.contains(delimiter) { body += Self.signatureBlock(new) }
        signatureText = new
    }

    /// The block holds something else than the signature `old` that was put in (edited or deleted by hand).
    func signatureEdited(_ old: String) -> Bool { !old.isEmpty && !body.contains(Self.signatureDelimiter + old) }

    /// Everything the user can change (quote and sender included): equal fingerprints mean nothing changed.
    /// The one "changed?" test for autosave, the crash journal and (via `contentKey`) closing without asking.
    var fingerprint: String { key(body: body) }

    /// The fingerprint without the signature block: equal keys mean nothing was written.
    func contentKey(signature: String) -> String {
        let text = signature.isEmpty ? body : body.replacingOccurrences(of: Self.signatureDelimiter + signature, with: "")
        return key(body: text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func key(body: String) -> String {
        let files = attachments.map { "\($0.filename):\($0.data.count)" }.joined(separator: "/")
        let invite = meeting.map { m in "\(m.uid)|\(m.title)|\(m.start.timeIntervalSince1970)|\(m.minutes)|\(m.videoURL?.absoluteString ?? "")" }
        return [to, cc, bcc, subject, body, quoted, from?.email ?? "", accountID?.uuidString ?? "", files,
                videoURL?.absoluteString ?? "", invite ?? ""].joined(separator: "\u{1F}")
    }

    func message(from fallback: EmailAddress) -> OutgoingMessage {
        OutgoingMessage(
            from: from.map { EmailAddress(name: $0.name.isEmpty ? fallback.name : $0.name, address: $0.email) } ?? fallback,
            to: EmailAddress.parseList(to), cc: EmailAddress.parseList(cc), bcc: EmailAddress.parseList(bcc), subject: subject,
            text: plainText, html: html, attachments: attachments, inReplyTo: inReplyTo, references: references,
            messageID: messageID ?? OutgoingMessage.newMessageID(domain: fallback.domain, id: id)
        )
    }

    init() {}

    init(_ m: OutgoingMessage, signature: String) {
        to = Self.headerList(m.to)
        cc = Self.headerList(m.cc)
        subject = m.subject
        // Reply or forward: my text above (editable, in my colour if on), the original below in normal colour (forwards too).
        let sig = Self.signatureBlock(signature)
        body = sig.isEmpty ? "\n" : sig
        quoted = m.text
        attachments = m.attachments
        inReplyTo = m.inReplyTo
        references = m.references
        showCcBcc = !m.cc.isEmpty
    }

    /// Addresses as they go into the To or Cc field.
    static func headerList(_ list: [EmailAddress]) -> String { list.map(\.headerValue).joined(separator: ", ") }
}

/// The original of a reply: the message (folder and UID) and the account it lies in.
struct RepliedMessage: Codable, Equatable {
    var summary: MessageSummary
    var accountID: UUID
}

@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    // Account
    /// The account shown in the mail window (one at a time; switch with `switchAccount`).
    private(set) var account: AccountSettings?
    /// All accounts on this device, in stored order (the switcher's order and ⌃⌘1…9).
    private(set) var accounts: [AccountSettings] = []
    /// Unread mail in the Inbox of each account that is not shown (STATUS INBOX, checked on refresh and every 5 minutes).
    private(set) var otherUnread: [UUID: Int] = [:]
    /// Folders of the accounts not shown ("Move to"'s submenus), listed once per account by `checkOtherAccounts`.
    private(set) var otherFolders: [UUID: [IMAPFolder]] = [:]
    @ObservationIgnored private var otherUnreadLoop: Task<Void, Never>?
    @ObservationIgnored private var checkingOthers = false
    /// Settings should open on this section (the switcher's "Manage accounts…"); SettingsView takes it and clears it.
    var settingsRequest: SettingsSection?
    private(set) var mail: MailService?
    private(set) var calendarService: CalendarService?
    private(set) var contactsService: ContactsService?
    private var watcher: MailWatcher?
    /// Counts activations (and account removals): an activation that finds a newer one started meanwhile stops
    /// before starting a watcher, so overlapping switches never leave a second IDLE connection running.
    @ObservationIgnored private var activation = 0
    /// Push changes become one sync at a time (see ChangeCoalescer): a burst of mails or flag echoes is one reload.
    private let mailSync = ChangeCoalescer(interval: 3) { change in await AppModel.shared.syncMail(change) }
    /// Flags changed here: the server's echo of a change (IDLE FETCH) needs no sync, and a list asked for before it must not undo it.
    @ObservationIgnored private(set) var ownFlags = OwnFlagChanges()
    let contacts = ContactsStore()
    let cache = MessageCache.standard()

    // Mail
    /// Another screen leaves any search field behind: its typing flag would keep that screen's letter keys off.
    /// It also notes the mail folder shown last, where M (`showSection`) comes back to.
    var sidebarSelection: SidebarItem? = .folder("INBOX") {
        didSet {
            typingInField = false
            if let f = currentFolder { lastMailFolder = f }
        }
    }
    private var lastMailFolder = "INBOX"
    /// The main window's sections on a bare letter (no modifier, not while typing). Tasks will be T.
    static let sectionKeys: [Character: SidebarItem] = ["c": .calendar, "m": .folder("INBOX"), "n": .contacts]
    private(set) var folders: [IMAPFolder] = []
    private(set) var messages: [MessageSummary] = [] { didSet { rebuildThreads() } }
    var totalMessages = 0
    private var page = 0
    var selectedMessageIDs: Set<String> = []
    /// The selected conversation row (its newest message's id; only while that is the whole selection): Y and the reader's buttons act on it.
    var selectedThreadRow: String?
    private(set) var openSummary: MessageSummary?
    private(set) var openMessage: ParsedMessage?
    private(set) var isLoadingMessage = false
    /// Messages whose body could not be loaded (an error, or no answer within `bodyTimeout`), with what went wrong:
    /// the reader shows "Couldn't load this mail · Try again" for them, never a spinner without end.
    private(set) var bodyErrors: [String: String] = [:]
    /// Longest wait for a mail's text (`MailService.messageText`); then the fetch and its connection close, Try again opens anew.
    static let bodyTimeout: Double = 45
    /// Bodies fetched lately, by MessageSummary.id: a mail opened again shows at once (text-first bodies have no disk cache).
    @ObservationIgnored private var recentBodies = RecentCache<ParsedMessage>(limit: 30)
    /// Body fetches still running, by MessageSummary.id (one per message; emptied with the conversation).
    @ObservationIgnored private var bodyLoads: [String: Task<ParsedMessage, Error>] = [:]
    /// The newest open(): only it ends the reader's spinner (an older, slower one must not end it early).
    @ObservationIgnored private var openToken = 0
    /// Which conversation the reader shows: bumped on each change, so work for the previous one never writes into the new one.
    @ObservationIgnored private var conversationToken = 0
    /// open()'s follow-up for its conversation (the server lookup); cancelled when another conversation opens.
    @ObservationIgnored private var conversationWork: Task<Void, Never>?
    /// Background fetches of whole messages for large inline images (`bodyWithInlineImages`) of the shown conversation; cancelled with it.
    @ObservationIgnored private var inlineImageLoads: [Task<Void, Never>] = []
    /// open() waits this long after the click before it searches the conversation: clicking (or arrowing) on through
    /// the list cancels the search before it queues up on the one IMAP connection. The clicked mail never waits for it.
    static let conversationDelay: Duration = .milliseconds(200)
    /// Attached mails opened in a window of their own (Mac), by AttachedMailRef.id; only while the app runs.
    @ObservationIgnored private var attachedMails = RecentCache<Attachment>(limit: 5)
    var searchText = ""
    private(set) var isSearching = false
    /// The query the list shows results for (nil: the folder). Refreshes search again, not put the folder back under the search field.
    private(set) var activeSearch: String?
    /// Results that only mention the query in the text (shown after the sender/subject hits, under a divider).
    private(set) var searchMentionIDs: Set<String> = []
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    var isSearchActive: Bool { activeSearch != nil }
    /// The list shows only unread mail of the folder (click on "n unread"); fetched from the server, so older unread
    /// mail beyond the loaded pages shows too. Mail read meanwhile stays until the next refresh.
    private(set) var unreadOnly = false

    func toggleUnreadOnly() {
        unreadOnly.toggle()
        selectedMessageIDs = []
        Task { await loadMessages(reset: true) }
    }
    /// Conversations in the list (not while showing search results, which are single messages).
    var showsThreads: Bool { threaded && !isSearchActive }
    /// Index of the first "mentioned in the text" result (the list's divider). Search: those results folded away (divider click).
    var mentionsFolded = false
    func foldedMention(_ m: MessageSummary) -> Bool { mentionsFolded && searchMentionIDs.contains(m.id) }
    var firstMentionID: String? { searchMentionIDs.isEmpty ? nil : messages.first { searchMentionIDs.contains($0.id) }?.id }
    private(set) var isRefreshing = false
    /// The message being written in a sheet (iOS, and the Mac's fallback before a window can be opened).
    var composeDraft: ComposeDraft?
    #if os(macOS)
    /// Messages being written in their own resizable windows ("compose" WindowGroup), by window value.
    var composeWindows: [UUID: ComposeDraft] = [:]
    /// Opens a compose window for an entry of `composeWindows`; set by the views from `@Environment(\.openWindow)`.
    @ObservationIgnored var openComposeWindow: ((UUID) -> Void)?
    @ObservationIgnored private var lastComposeWindow: UUID?
    #endif

    // Conversations
    /// Group the list by conversation (saved per device).
    var threaded: Bool = UserDefaults.standard.object(forKey: "threaded") as? Bool ?? true {
        didSet { UserDefaults.standard.set(threaded, forKey: "threaded") }
    }
    /// Text size of mail bodies (⌘+ / ⌘− / ⌘0), kept between launches.
    var bodyZoom: Double = UserDefaults.standard.object(forKey: "bodyZoom") as? Double ?? 1 {
        didSet { UserDefaults.standard.set(bodyZoom, forKey: "bodyZoom") }
    }
    static let zoomSteps: [Double] = [0.75, 0.85, 1, 1.15, 1.3, 1.5, 1.75, 2]
    func zoomIn() { bodyZoom = Self.zoomSteps.first { $0 > bodyZoom + 0.001 } ?? bodyZoom }
    func zoomOut() { bodyZoom = Self.zoomSteps.last { $0 < bodyZoom - 0.001 } ?? bodyZoom }
    func zoomReset() { bodyZoom = 1 }

    /// A question about the whole mailbox ("Ask Haven" from the search field): its answer replaces the reader.
    var havenQuestion: String?

    /// A message's text without marking it as read (a reply to a mail Haven cited), on the reader connection.
    /// Text first: attachments may be left out (`isComplete`); a forward or reopen uses `completeMessage` instead.
    func parsedMessage(_ s: MessageSummary) async -> ParsedMessage? { try? await mail?.messageText(s, priority: .interactive) }

    /// A text field has the keyboard: shortcuts like ⌘A (select all mail) and U step aside for the field's own.
    var typingInField = false

    /// Senders whose remote images load without asking ("Always from this sender"), lower-cased; on this device.
    var imageSenders: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "imageSenders") ?? []) {
        didSet { UserDefaults.standard.set(imageSenders.sorted(), forKey: "imageSenders") }
    }

    /// Senders taken out of Junk ("Not Junk"): their mail that lands in Junk again goes to the Inbox; on this device.
    var notJunkSenders: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "notJunkSenders") ?? []) {
        didSet { UserDefaults.standard.set(notJunkSenders.sorted(), forKey: "notJunkSenders") }
    }

    var junkFolder: IMAPFolder? { folders.first { $0.specialUse == .junk } }
    var inboxFolder: IMAPFolder? { folders.first { $0.specialUse == .inbox } }
    func isInJunk(_ m: MessageSummary) -> Bool { junkFolder.map { m.folder == $0.serverPath } ?? false }

    /// "Not Junk": back to the Inbox, sender trusted, server told ($NotJunk not $Junk; leaving Junk trains mailcow's filter).
    func notJunk(_ list: [MessageSummary]) async { await setJunk(false, list.filter(isInJunk)) }

    /// Junk (⇧⌘J): into Junk, sender untrusted, server told ($Junk not $NotJunk; moving into Junk trains mailcow's filter).
    func junk(_ list: [MessageSummary]) async { await setJunk(true, list.filter { !isInJunk($0) }) }

    private func setJunk(_ junk: Bool, _ mails: [MessageSummary]) async {
        guard let mail, let target = junk ? junkFolder : inboxFolder, !mails.isEmpty else { return }
        let senders = mails.flatMap { Self.senderKeys($0) }
        if junk { notJunkSenders.subtract(senders) } else { notJunkSenders.formUnion(senders) }
        try? await mail.setFlags(add: [junk ? "$Junk" : "$NotJunk"], remove: [junk ? "$NotJunk" : "$Junk"], for: mails)
        await move(mails, to: target)
    }

    /// A message's sender addresses as `notJunkSenders` keeps them (lower-cased).
    private static func senderKeys(_ m: MessageSummary) -> [String] { m.from.map { $0.address.lowercased() } }

    /// The Junk folder as last checked by rescueFromJunk: Junk is fetched again only when its counts changed.
    @ObservationIgnored private var junkChecked: IMAPFolder?

    /// Mail from "Not Junk" senders that landed in Junk again goes to the Inbox (checked with new mail and on refresh).
    func rescueFromJunk() async {
        guard let mail, !notJunkSenders.isEmpty, let junk = junkFolder, let inbox = inboxFolder, junk != junkChecked,
              let r = try? await mail.messages(in: junk.serverPath, page: 0) else { return }
        junkChecked = junk
        let back = r.messages.filter { m in Self.senderKeys(m).contains { notJunkSenders.contains($0) } }
        guard !back.isEmpty else { return }
        try? await mail.setFlags(add: ["$NotJunk"], remove: ["$Junk"], for: back)
        guard (try? await mail.move(back, to: inbox.serverPath)) != nil else { return }
        if currentFolder == junk.serverPath { removeLocally(back) }
        if currentFolder == inbox.serverPath, !isSearchActive { await loadMessages(reset: true) }
        try? await reloadFolders()
        junkChecked = junkFolder // what is left in Junk was just checked
    }

    func loadsImages(from m: ParsedMessage) -> Bool { m.from.first.map { imageSenders.contains($0.address.lowercased()) } ?? false }

    func alwaysLoadImages(from m: ParsedMessage) { if let a = m.from.first?.address.lowercased(), !a.isEmpty { imageSenders.insert(a) } }

    /// My reply colour (#RRGGBB); default the Slyy dot blue.
    var replyColorHex: String = AppModel.storedHex("replyColor") ?? Slyy.replyDefaultHex {
        didSet { UserDefaults.standard.set(replyColorHex, forKey: "replyColor") }
    }
    var replyColor: Color { Color(sixDigitHex: replyColorHex) ?? Slyy.accent }
    /// Colour of signature blocks (#RRGGBB), in the writer and the HTML part; a signature may have its own. Default petrol.
    var signatureColorHex: String = AppModel.storedHex("signatureColor") ?? Signature.defaultColorHex {
        didSet { UserDefaults.standard.set(signatureColorHex, forKey: "signatureColor") }
    }
    private nonisolated static func storedHex(_ key: String) -> String? {
        UserDefaults.standard.string(forKey: key).flatMap { AccountList.isHex($0) ? $0 : nil }
    }
    /// The signature library (Settings → Signatures), for all accounts on this device.
    var signatures: [Signature] = AppModel.stored("signatures") ?? [] {
        didSet { AppModel.store(signatures, "signatures") }
    }
    /// Auto's rules, first match wins.
    var signatureRules: [SignatureRule] = AppModel.stored("signatureRules") ?? [] {
        didSet { AppModel.store(signatureRules, "signatureRules") }
    }

    /// Auto-save: open drafts are kept on disk (crash-safe) and in the server's Drafts folder. Default on.
    var autoSave: Bool = UserDefaults.standard.object(forKey: "autoSave") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(autoSave, forKey: "autoSave")
            if !autoSave { DraftJournal.standard.clear() }
        }
    }
    /// Drafts found on disk after a crash, opened one after the other.
    private(set) var recovered: [ComposeDraft] = []
    @ObservationIgnored private var recoveryDone = false

    /// Write replies in blue, rgba(0, 0, 255, 1) (Settings → Mail).
    var blueReplies: Bool = UserDefaults.standard.object(forKey: "blueReplies") as? Bool ?? true {
        didSet { UserDefaults.standard.set(blueReplies, forKey: "blueReplies") }
    }
    /// The open message's whole conversation (this folder + Sent), oldest first.
    private(set) var openConversation: [MessageSummary] = []
    /// Reader accordion: which messages of the open conversation are unfolded, and their loaded bodies.
    var expandedMessages: Set<String> = []
    /// The reader's header shows every address (a click on it toggles); the next mail opens the same way, until the app quits.
    var showHeaderDetails = false
    private(set) var conversationBodies: [String: ParsedMessage] = [:]
    /// List accordion: conversations unfolded in the message list.
    var expandedThreads: Set<String> = []

    /// My recent replies (first page of Sent), so a conversation in the Inbox also shows what I answered.
    private(set) var companions: [MessageSummary] = [] { didSet { rebuildThreads() } }
    /// Mail conversation lookups found that the list lacked (older pages, other folders), grouped in like companions (until the folder changes).
    private(set) var lookedUp: [MessageSummary] = [] { didSet { rebuildThreads() } }

    // Snooze
    /// This account's snoozed messages (per device, not synced: see SnoozeStore). Hidden from the list until due.
    private(set) var snoozes: [SnoozeEntry] = []
    /// A snooze being chosen from a menu ("Snooze…"); RootView shows the date picker for it.
    var snoozeRequest: SnoozeRequest?
    /// Messages of the loaded pages that are hidden because they are snoozed (keeps "Load more" right).
    @ObservationIgnored private var hiddenLoaded = 0
    /// Wakes the app when the next snooze is due (while it runs; the notification covers the rest).
    @ObservationIgnored private var snoozeWake: Task<Void, Never>?
    /// Dates found in a message's text, by MessageSummary.id (cheap, but the reader asks on every redraw).
    @ObservationIgnored private var mentionCache: [String: [DateMention]] = [:]
    /// A shown message's HTML, invite, remote-content flag and chips, by MessageSummary.id; emptied with the conversation,
    /// and at most the 30 most recently shown (it holds inline images and attachments).
    @ObservationIgnored private var renderedCache = RecentCache<RenderedMessage>(limit: 30)
    /// Conversations of the list, regrouped only when messages or companions change (the list reads them per row).
    private(set) var threads: [MessageThread] = []
    /// Message id → index in `threads`.
    @ObservationIgnored private var threadIndex: [String: Int] = [:]

    private func rebuildThreads() {
        let before = threads
        threads = MessageThreads.group(messages, companions: companions + lookedUp)
        var index: [String: Int] = [:]
        for (i, t) in threads.enumerated() { for m in t.messages where index[m.id] == nil { index[m.id] = i } }
        threadIndex = index
        // A conversation regrouped with more mail can get another id: its unfolded row stays unfolded.
        let kept = Set(expandedThreads.map { id in
            return before.first { $0.id == id }?.messages.compactMap { index[$0.id] }.first.map { threads[$0].id } ?? id
        })
        if kept != expandedThreads { expandedThreads = kept }
    }

    /// `s`'s conversation, the same set the list shows: its row's messages, else (not listed) its conversation among what lookups found.
    func conversation(of s: MessageSummary) -> [MessageSummary] {
        if showsThreads, let i = threadIndex[s.id] { return threads[i].messages }
        return MessageThreads.conversation(of: s, among: [s] + lookedUp)
    }

    /// Looks `s`'s conversation up on the server (its folder, Sent, Inbox) and adds what the list lacks, then returns it as the list shows it.
    func lookUpConversation(of s: MessageSummary) async -> [MessageSummary] {
        if let found = try? await mail?.conversation(of: s) { addLookedUp(found) }
        return conversation(of: s)
    }

    /// Mail found for a conversation, as far as the list lacks it (and would show it: not snoozed, deleted or an older copy).
    func addLookedUp(_ found: [MessageSummary]) {
        let known = Set((messages + companions + lookedUp).map(\.id))
        let new = listable(found).filter { !known.contains($0.id) }
        if !new.isEmpty { lookedUp += new }
    }

    /// The messages of a conversation that live in the current folder: list actions (archive, delete, move) never touch my copies in Sent.
    func actionable(_ list: [MessageSummary]) -> [MessageSummary] {
        let own = list.filter { $0.folder == currentFolder }
        return own.isEmpty ? list : own
    }

    // Calendar
    /// The calendars of every account with a calendar server (merged; each tagged with its account), by account order.
    private(set) var calendars: [CalDAVCalendar] = []
    /// Calendars switched off, by `CalDAVCalendar.id` (account and URL: unique across accounts).
    var hiddenCalendars: Set<String> = []
    /// Accounts with all calendars off (the account's sidebar switch), on this device; only with several calendar accounts.
    var hiddenCalendarAccounts: Set<UUID> = AppModel.storedIDs("hiddenCalendarAccounts") {
        didSet { UserDefaults.standard.set(hiddenCalendarAccounts.map(\.uuidString).sorted(), forKey: "hiddenCalendarAccounts") }
    }
    /// Why an account's calendar could not be loaded (several accounts: shown quietly at the account in the sidebar).
    private(set) var calendarErrors: [UUID: String] = [:]
    /// Events of all calendar accounts, by start; each tagged with its account.
    private(set) var events: [CalendarEvent] = []
    var calendarDate = Date()
    var calendarMode: CalendarMode = .week
    /// iPhone navigation stack (lets notifications open a message).
    var phonePath: [MessageSummary] = []
    /// The iPhone layout (compact width, set by RootView): the reader is pushed per message, so it does not move on by itself.
    @ObservationIgnored var compactLayout = false

    // Assistant (Slyy Haven)
    enum HavenState: Equatable {
        case unknown, notInstalled, connected
        case failed(String)
    }
    /// The "Ask Haven" bars only show when this is `.connected`; without Haven, Mailr has no AI features.
    var havenState: HavenState = .unknown
    /// Haven's own state once connected: Slyy (the DART link) not connected, or Haven restarting (spec 003).
    var havenLink: HavenClient.Status = .ready
    private var haven: HavenClient?
    var editingEvent: CalendarEvent?
    var selectedEvent: CalendarEvent? { didSet { if selectedEvent != nil { selectedTask = nil } } }
    /// The first day of the agenda panel beside Day, Week and Month: today, paged on its own (`pageAgendaPanel`).
    var agendaPanelStart = Date()
    /// The calendar's right column (`sidePanel`): whether the window docks it (DesktopShell measures; a change
    /// closes the overlay), the user's choice to keep the agenda docked, and the agenda opened over the calendar.
    var calendarWide = true { didSet { if calendarWide != oldValue { agendaOverlay = false } } }
    var agendaDocked: Bool = UserDefaults.standard.object(forKey: "agendaDocked") as? Bool ?? true {
        didSet { UserDefaults.standard.set(agendaDocked, forKey: "agendaDocked") }
    }
    var agendaOverlay = false
    var sidePanel: SidePanelPlacement {
        .of(wide: calendarWide, detail: selectedEvent != nil || selectedTask != nil, agenda: calendarMode.hasAgendaPanel,
            docked: agendaDocked, overlayOpen: agendaOverlay)
    }
    private var loadedRange: (Date, Date)?
    /// Meetings already stored by a Send whose mail then failed, by UID (a retry updates them).
    @ObservationIgnored private var savedMeetings: [String: CalendarEvent] = [:]

    // Contacts
    /// The contacts of every account with a DAV server (merged, newest first; each tagged with its account).
    private(set) var addressBookContacts: [Contact] = []
    /// Their email addresses, lowercased (`isInAddressBook`); set with them by `setAddressBook`.
    private var addressBookEmails: Set<String> = []
    /// The contacts load running now: another caller waits for it instead of returning before it is done.
    @ObservationIgnored private var contactsLoad: Task<Void, Never>?
    /// A contact's conversations by its addresses (`correspondence`), until the account changes.
    @ObservationIgnored private var correspondenceCache: [[String]: [MessageThread]] = [:]
    private(set) var isLoadingContacts = false
    private(set) var contactsLoaded = false
    /// Contacts' number in the sidebar: the contacts its list shows (account filter applied); none before the address
    /// book has loaded or when it holds none (no address book on the server shows no "0" either).
    var contactsCount: Int? {
        guard contactsLoaded else { return nil }
        let n = AccountScope.only(addressBookContacts, account: shownContactsAccount).count
        return n > 0 ? n : nil
    }
    /// Why the last load of an account's contacts failed, by account; emptied for an account once it loads.
    private(set) var contactsErrors: [UUID: String] = [:]
    /// Contacts shows only this account's contacts (nil: every account's); on this device.
    var contactsAccountFilter: UUID? = UserDefaults.standard.string(forKey: "contactsAccountFilter").flatMap(UUID.init(uuidString:)) {
        didSet { UserDefaults.standard.set(contactsAccountFilter?.uuidString, forKey: "contactsAccountFilter") }
    }
    var selectedContactID: String?
    var contactSearch = ""

    // Video
    /// iOS: presented full screen. macOS: RootView opens a window and clears it.
    var videoCall: URL?

    var errorMessage: String?
    /// The alert's title for `errorMessage`; nil: "Something went wrong".
    var errorTitle: String?

    private init() {
        // The stored account and cached Inbox from the first frame (no setup flash); `activate` then connects and syncs.
        accounts = storedAccounts()
        migrateSignatures()
        guard let launch = launchAccount() else { return }
        account = launch.account
        showCached(launch.account)
        Task { await activate(launch.account, password: launch.password) }
    }

    /// Model that never touches the Keychain or servers (tests, previews).
    private init(sample: Bool) {}

    var currentFolder: String? {
        if case .folder(let f) = sidebarSelection { return f }
        return nil
    }

    var currentFolderInfo: IMAPFolder? { folders.first { $0.serverPath == currentFolder } }

    /// Events of the calendars switched on, without accounts switched off.
    var visibleEvents: [CalendarEvent] {
        AccountScope.shown(events.filter { !hiddenCalendars.contains($0.calendarKey) }, hiding: hiddenAccountsInCalendar)
    }

    func report(_ error: Error) {
        // Work cancelled because it is no longer wanted (another mail opened, a search typed over, a window closed).
        if error is CancellationError { return }
        if let e = error as? IMAPError, e.isMissingMailbox {
            Task { await folderVanished() }
            return
        }
        if SignInError.isAuthFailure(error) { loginRejected(); return }
        errorMessage = error.userText
    }

    /// The server refused the stored password: the sidebar says so, the prompt opens once; mail resumes once a new one is saved.
    private(set) var passwordRejected = false
    var askPassword = false
    /// The account the password prompt is for if not the shown one (no password here yet, `switchAccount`); nil: shown one's.
    var passwordFor: UUID?

    func loginRejected() {
        if !passwordRejected { askPassword = true }
        passwordRejected = true
    }

    /// Saves a new password after a rejection: verified against the servers, then mail syncs again.
    func retryLogin(password: String) async -> String? {
        guard let a = passwordFor.flatMap({ id in accounts.first { $0.id == id } }) ?? account else { return nil }
        do {
            try await updateAccount(a, password: password)
            passwordFor = nil
            return nil
        } catch { return SignInError.explain(error, settings: a) }
    }

    /// A folder was renamed or deleted on the server (e.g. in webmail): reload the folder list; if the open folder
    /// is gone, go to the Inbox and say so plainly instead of showing the server's raw answer.
    private func folderVanished() async {
        guard mail != nil else { return }
        let missing = currentFolder
        try? await reloadFolders()
        if let missing, !folders.contains(where: { $0.serverPath == missing }) {
            select(.folder("INBOX"))
            errorMessage = String(localized: "The folder \u{201C}\(missing)\u{201D} no longer exists on the server. It was probably renamed or deleted in another mail app; the folder list is up to date again.")
        } else {
            errorMessage = String(localized: "A folder could not be found on the server. The folder list is up to date again; please try once more.")
        }
    }

    // MARK: Accounts

    private static let accountsKey = "accounts.v1"

    private func storedAccounts() -> [AccountSettings] { Self.stored(Self.accountsKey) ?? [] }

    /// A value stored as JSON under `key`; nil when there is none (or it no longer decodes).
    nonisolated static func stored<T: Decodable>(_ key: String) -> T? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    nonisolated static func store<T: Encodable>(_ value: T, _ key: String) {
        if let data = try? JSONEncoder().encode(value) { UserDefaults.standard.set(data, forKey: key) }
    }

    /// Id of the account shown last (restored at launch).
    private nonisolated static let activeKey = "activeAccount"

    /// Stores the account list and which one is shown (`active`; default the shown one).
    private func persistAccounts(active: UUID?? = nil) {
        Self.store(accounts, Self.accountsKey)
        let id = active ?? account?.id
        if let id { UserDefaults.standard.set(id.uuidString, forKey: Self.activeKey) } else { UserDefaults.standard.removeObject(forKey: Self.activeKey) }
    }

    /// The account to show and its password: `preferred` (default the one shown last) if its password is stored, else the first that has one.
    private func launchAccount(preferred: UUID? = UserDefaults.standard.string(forKey: AppModel.activeKey).flatMap(UUID.init(uuidString:))) -> (account: AccountSettings, password: String)? {
        AccountList.launchOrder(accounts, preferred: preferred).lazy // one Keychain read per account until one has a password
            .compactMap { a in Keychain.password(for: a.id).map { (account: a, password: $0) } }.first
    }

    /// Verifies the servers, stores the account (a new one at the end of the list, a known one in its place) and shows it.
    func addAccount(_ settings: AccountSettings, password: String) async throws {
        try await MailService.verify(settings, password: password)
        try Keychain.setPassword(password, for: settings.id)
        var s = settings
        let isNew = !accounts.contains { $0.id == s.id }
        if isNew, s.colorHex == nil { s.colorHex = AccountList.freeColor(in: accounts) } // keeps its colour when others go
        if s.id != account?.id { await flushPendingSends() }
        accounts = AccountList.upsert(s, into: accounts)
        persistAccounts(active: s.id) // stored before the (slow) first sync
        await activate(s, password: password)
    }

    /// Shows another stored account. Mails of the old one still waiting for their send delay go out first (see
    /// `flushPendingSends`); per-account state (lists, calendar, contacts, snoozes) is reset by `activate`.
    func switchAccount(_ id: UUID) async {
        guard id != account?.id, let a = accounts.first(where: { $0.id == id }) else { return }
        guard let pw = Keychain.password(for: id) else {
            // E.g. imported without a password: ask for it; saving it verifies, stores and shows the account.
            passwordFor = a.id
            askPassword = true
            return
        }
        await flushPendingSends()
        persistAccounts(active: id)
        await activate(a, password: pw)
    }

    // MARK: Settings export and import (#200)

    /// A settings file to import (opened by double-click, AirDrop, Files or the file picker): the import sheet shows it.
    var importRequest: SettingsImportRequest?
    /// "Import settings…" (setup screen, File menu): the file picker.
    var pickSettingsFile = false
    /// File ▸ Export Settings… (Mac): the export sheet.
    var showExport = false
    /// After an import: the account to show when the import sheet closes, and whether the shown account was replaced.
    @ObservationIgnored private var importActivation: UUID?
    @ObservationIgnored private var importReactivate = false
    /// Accounts the last import left out because their password could not be stored (shown after the import).
    private(set) var importFailures: [String] = []

    /// Reads a settings file and opens the import sheet; a wrong or damaged file is said plainly, nothing changes.
    func openSettingsFile(_ url: URL) {
        do {
            importRequest = SettingsImportRequest(transfer: try SettingsFile.read(url), url: url)
        } catch { errorMessage = SettingsFile.explain(error) }
    }

    /// The app preferences as they travel in a settings file.
    var currentPreferences: SettingsTransfer.Preferences {
        SettingsTransfer.Preferences(
            threaded: threaded, bodyZoom: bodyZoom, blueReplies: blueReplies, replyColor: replyColorHex, autoSave: autoSave,
            sendDelay: sendDelay, notifyNewMail: UserDefaults.standard.object(forKey: "notifyNewMail") as? Bool ?? true,
            hiddenCalendarAccounts: hiddenCalendarAccounts.sorted { $0.uuidString < $1.uuidString },
            signatureColor: signatureColorHex)
    }

    /// A settings file: all accounts in order, the shown one, preferences, local lists, passwords (v1, clear text). No snoozes or mail.
    func exportTransfer(recentRecipients: Bool) -> SettingsTransfer {
        let passwords = accounts.reduce(into: [String: String]()) { p, a in p[a.id.uuidString] = Keychain.password(for: a.id) }
        let local = SettingsTransfer.LocalLists(imageSenders: imageSenders.sorted(), notJunkSenders: notJunkSenders.sorted(),
                                                recentRecipients: recentRecipients ? contacts.contacts : [])
        let payload = SettingsTransfer.Payload(accounts: accounts, defaultAccount: account?.id, preferences: currentPreferences,
                                               local: local, secrets: SettingsTransfer.Secrets(passwords: passwords),
                                               signatures: signatures, signatureRules: signatureRules)
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
        return SettingsTransfer(payload: payload, appVersion: "\(short) (\(build))", platform: Slyy.onMac ? "macOS" : "iOS")
    }

    /// Saves what the import preview chose: accounts (merged, see `SettingsMerge`), their passwords in the Keychain, and optionally the
    /// preferences and local lists. Accounts are saved whatever the connection test says later. An account whose password cannot be stored
    /// is not imported (a replaced one keeps its settings and password); `importFailures` names it, the others are imported. The account to
    /// show starts when the sheet closes (`finishImport`).
    @discardableResult
    func importSettings(_ t: SettingsTransfer, choices: [UUID: SettingsMerge.Choice], preferences: Bool, lists: Bool,
                        storePassword: (String, UUID) throws -> Void = { try Keychain.setPassword($0, for: $1) }) -> SettingsMerge.Result {
        var r = SettingsMerge.merge(t.payload.accounts, into: accounts, choices: choices,
                                    fileDefault: t.payload.defaultAccount, currentActive: account?.id)
        importFailures = []
        for (fileID, localID) in r.idMap {
            guard let pw = t.password(for: fileID) else { continue }
            do { try storePassword(pw, localID) } catch {
                let email = r.accounts.first { $0.id == localID }?.email ?? ""
                importFailures.append(String(localized: "\(email) was not imported: the password could not be stored (\(error.localizedDescription))."))
                if let mine = accounts.first(where: { $0.id == localID }) {
                    r.accounts = r.accounts.map { $0.id == localID ? mine : $0 }
                } else { r.accounts.removeAll { $0.id == localID } }
                for k in [\SettingsMerge.Result.imported, \.added, \.replaced] { r[keyPath: k].removeAll { $0 == localID } }
                r.idMap[fileID] = nil
                if r.active == localID { r.active = account?.id ?? r.imported.first ?? r.accounts.first?.id }
            }
        }
        accounts = r.accounts
        // The file's signatures and rules join these (by id; the accounts' defaults name them); old texts move in.
        signatures += (t.payload.signatures ?? []).filter { n in !signatures.contains { $0.id == n.id } }
        signatureRules += (t.payload.signatureRules ?? []).filter { n in !signatureRules.contains { $0.id == n.id } }
        migrateSignatures()
        if let shown = account, r.replaced.contains(shown.id) { importReactivate = true }
        importActivation = r.active
        persistAccounts(active: .some(account?.id ?? r.active))
        if preferences { applyPreferences(t.payload.preferences, idMap: r.idMap) }
        if lists { addLists(t.payload.local) }
        return r
    }

    /// Imported preferences; values out of range are clamped or skipped. Hidden calendar accounts only for imported ids.
    func applyPreferences(_ p: SettingsTransfer.Preferences, idMap: [UUID: UUID]) {
        if let v = p.threaded { threaded = v }
        if let v = p.bodyZoom, v.isFinite { bodyZoom = min(max(v, Self.zoomSteps[0]), Self.zoomSteps[Self.zoomSteps.count - 1]) }
        if let v = p.blueReplies { blueReplies = v }
        if let v = p.replyColor, AccountList.isHex(v) { replyColorHex = v }
        if let v = p.signatureColor, AccountList.isHex(v) { signatureColorHex = v }
        if let v = p.autoSave { autoSave = v }
        if let v = p.sendDelay { sendDelay = min(max(v, 0), 600) }
        if let v = p.notifyNewMail { UserDefaults.standard.set(v, forKey: "notifyNewMail") }
        if let ids = p.hiddenCalendarAccounts {
            let mapped = SettingsMerge.remap(ids, with: idMap)
            if !mapped.isEmpty { hiddenCalendarAccounts.formUnion(mapped) }
        }
    }

    /// Imported local lists join the ones here (union).
    func addLists(_ l: SettingsTransfer.LocalLists) {
        let images = Set(l.imageSenders.map { $0.lowercased() }), notJunk = Set(l.notJunkSenders.map { $0.lowercased() })
        if !images.isSubset(of: imageSenders) { imageSenders.formUnion(images) }
        if !notJunk.isSubset(of: notJunkSenders) { notJunkSenders.formUnion(notJunk) }
        if !l.recentRecipients.isEmpty { contacts.add(l.recentRecipients) }
    }

    /// The import sheet closed ("Done"): the account chosen by the import is shown and syncs (on a device without
    /// accounts the file's default; a replaced shown account restarts with its new settings). Once per import.
    func finishImport() async {
        guard let target = importActivation.take() else { return }
        let reactivate = importReactivate
        importReactivate = false
        guard account == nil || reactivate || target != account?.id else { return }
        guard let launch = launchAccount(preferred: target) else { return }
        if account != nil, launch.account.id != account?.id { await flushPendingSends() }
        persistAccounts(active: launch.account.id)
        await activate(launch.account, password: launch.password)
    }

    /// "Fix" in the connection checklist: shows that account (its forms are under "For …") and asks Settings to open
    /// on the section. Without a password on this device the password prompt opens instead.
    func fix(_ id: UUID, section: SettingsSection) async {
        await finishImport() // Fix from the import sheet: the import's account first, then the one to fix
        if id != account?.id {
            let hasPassword = Keychain.password(for: id) != nil
            await switchAccount(id)
            guard hasPassword else { return }
        }
        settingsRequest = section
    }

    /// Before the shown account changes or an account is removed: mails waiting for their send delay (all, or those `matching`) go out now
    /// through their own account instead of being lost. One that can't be sent is kept in Drafts, else in the crash copy (see `deliver`).
    func flushPendingSends(matching: (ComposeDraft) -> Bool = { _ in true }) async {
        let waiting = pendingSends.filter { matching($0.draft) }
        guard !waiting.isEmpty else { return }
        for p in waiting { sendTasks[p.id]?.cancel(); sendTasks[p.id] = nil }
        pendingSends.removeAll { p in waiting.contains { $0.id == p.id } }
        for p in waiting { await deliver(p.draft) }
    }

    /// The name of an account in the switcher and Settings (its label, else the domain; see `AccountList.label`).
    func label(of a: AccountSettings) -> String { AccountList.label(of: a, among: accounts) }

    /// The account's colour (its dot in the sidebar and switcher).
    func color(of a: AccountSettings) -> Color {
        Color(sixDigitHex: AccountList.colorHex(of: a, in: accounts.contains { $0.id == a.id } ? accounts : accounts + [a])) ?? Slyy.accent
    }

    /// Unread mail in the other accounts, for the line above the account row ("3 unread in Privat"); nil when none.
    var otherUnreadSummary: String? {
        let hits = accounts.filter { $0.id != account?.id && (otherUnread[$0.id] ?? 0) > 0 }
        guard let first = hits.first else { return nil }
        if hits.count == 1 { return String(localized: "\(otherUnread[first.id] ?? 0) unread in \(label(of: first))") }
        let total = hits.reduce(0) { $0 + (otherUnread[$1.id] ?? 0) }
        return String(localized: "\(total) unread in \(hits.count) other accounts")
    }

    /// Checks the Inbox of every account not shown (one STATUS each, on its own short connection). The badge keeps the shown account's.
    func checkOtherAccounts() async {
        guard !checkingOthers else { return }
        checkingOthers = true
        defer { checkingOthers = false }
        let others = accounts.filter { $0.id != account?.id }
        otherUnread = otherUnread.filter { entry in others.contains { $0.id == entry.key } }
        for a in others {
            guard let pw = Keychain.password(for: a.id) else { continue }
            let service = MailService(account: a, password: pw)
            let n = try? await service.inboxUnread()
            if otherFolders[a.id] == nil { otherFolders[a.id] = try? await service.folders() }
            await service.disconnect()
            // Still another account (not removed or switched to meanwhile).
            if let n, a.id != account?.id, accounts.contains(where: { $0.id == a.id }) { otherUnread[a.id] = n }
        }
    }

    /// Checks the other accounts every 5 minutes while the app runs (only with more than one account).
    private func startOtherUnreadLoop() {
        otherUnreadLoop?.cancel()
        otherUnreadLoop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(300))
                guard !Task.isCancelled, let self else { return }
                if self.accounts.count > 1 { await self.checkOtherAccounts() }
            }
        }
    }

    func updateAccount(_ settings: AccountSettings, password: String?) async throws {
        let pw = password?.isEmpty == false ? password! : (Keychain.password(for: settings.id) ?? "")
        try await addAccount(settings, password: pw)
    }

    /// Reopens mails that were being written when Mailr quit unexpectedly. Once per launch: activating again (switching accounts,
    /// reconnecting) must not reopen mails whose windows are still open (they keep their crash copy while open).
    func recoverUnsentDrafts() {
        guard recovered.isEmpty, !recoveryDone else { return }
        recoveryDone = true
        // Not the mails waiting for their send delay right now (their crash copies stay until they are out).
        let left = journal.leftovers().filter { d in !pendingSends.contains { $0.draft.id == d.id } }
        for d in left where d.sendAt != nil { queueSend(d, at: d.sendAt) } // Send Later: back in the queue (overdue: now)
        guard autoSave else { return }
        recovered = left.filter { $0.sendAt == nil }
        openNextRecovered()
    }

    /// Called when the editor closes: the next recovered draft, if any.
    func openNextRecovered() {
        guard composeDraft == nil, !recovered.isEmpty else { return }
        #if os(macOS)
        // One recovered mail at a time, as with the sheet: the next opens when this one closes.
        guard !composeWindows.values.contains(where: \.recovered) else { return }
        #endif
        var d = recovered.removeFirst()
        d.recovered = true
        present(d)
    }

    /// Shows a message to write: on the Mac in its own resizable window, else (iOS, or no window opener yet) in the sheet.
    private func present(_ draft: ComposeDraft) {
        var d = draft
        // My text in the Settings colour in all I write (new, reply, forward, reopened draft); a crash-recovered draft keeps its own.
        if !d.recovered {
            d.blueReply = blueReplies
            d.replyColor = replyColorHex
            d.signatureColor = signatureColorHex
        }
        if d.accountID == nil { d.accountID = account?.id }
        #if os(macOS)
        // A saved draft opens once: opened again (a double-click on it is a click and a double-click) its writer comes
        // to the front. Two writers of one draft left a crash copy behind when one of them sent it.
        if let open = openComposeWindow {
            if let uid = d.draftUID, let id = composeWindows.first(where: { $0.value.draftUID == uid && $0.value.accountID == d.accountID })?.key {
                return open(id)
            }
            composeWindows[d.id] = d
            lastComposeWindow = d.id
            return open(d.id)
        }
        #endif
        composeDraft = d
    }

    /// Changes the message just opened by `compose(_:)` (e.g. Haven's text for a reply), in the sheet or its window.
    func amendComposed(_ change: (inout ComposeDraft) -> Void) {
        if composeDraft != nil { return change(&composeDraft!) }
        #if os(macOS)
        if let id = lastComposeWindow, composeWindows[id] != nil { change(&composeWindows[id]!) }
        #endif
    }

    /// Saves settings that need no reconnect (name, signature, sender addresses, video server; label and colour of any account).
    func saveSettings(_ settings: AccountSettings) {
        accounts = AccountList.upsert(settings, into: accounts)
        guard settings.id == account?.id else { persistAccounts(); return } // another account: label or colour only
        account = settings
        persistAccounts()
        // Invitations are answered as the invited alias: the calendar service needs the new addresses.
        if let pw = Keychain.password(for: settings.id) { startCalendarService(password: pw) }
    }

    /// The calendar service for the current account and its mail connection.
    private func startCalendarService(password: String) {
        if let account, let mail { calendarService = CalendarService(account: account, password: password, mail: mail) }
    }

    /// Removes one account from this device (password, cached mail, snoozes; mail on the server stays). When it was
    /// the shown one, the next account is shown (`AccountList.nextActive`), or the setup when none is left.
    func removeAccount(_ id: UUID) async {
        guard id == account?.id || accounts.contains(where: { $0.id == id }) else { return }
        let wasActive = id == account?.id
        let next = AccountList.nextActive(afterRemoving: id, from: accounts, active: account?.id)
        // Send was pressed: its mails go out before the account goes (all of them when it is the shown one).
        await flushPendingSends { wasActive || $0.accountID == id }
        if wasActive {
            activation &+= 1 // an activation still running for this account must not start its watcher
            otherUnreadLoop?.cancel()
            await watcher?.stop()
            watcher = nil
            await mail?.disconnect()
        }
        Keychain.delete(for: id)
        cache.clear(account: id)
        SnoozeStore.cancelReminders(keys: SnoozeStore.entries(account: id).map(\.key))
        SnoozeStore.save([], account: id)
        UserDefaults.standard.removeObject(forKey: MailNotifier.key(id))
        accounts.removeAll { $0.id == id }
        otherUnread[id] = nil
        forgetCalendarAndContacts(of: id)
        guard wasActive else { persistAccounts(); return }
        account = nil
        mail = nil
        calendarService = nil
        contactsService = nil
        Task { await ReminderScheduler.clear() }
        resetSession()
        let shown = next.flatMap { launchAccount(preferred: $0) }
        persistAccounts(active: .some(shown?.account.id))
        if let shown { await activate(shown.account, password: shown.password) }
    }

    /// Forgets everything that belongs to the signed-in account (folders, lists, open message, search, selection,
    /// calendar, contacts, undo, caches), so a removed or newly activated account starts clean. App-wide settings stay.
    private func resetSession() {
        readTimer?.cancel()
        sidebarSelection = .folder("INBOX")
        folders = []
        messages = []
        totalMessages = 0
        page = 0
        hiddenLoaded = 0
        countAdjust = [:]
        ownFlags = OwnFlagChanges()
        companions = []
        companionsSentTotal = nil
        junkChecked = nil
        recentBodies.removeAll()
        clearOpenAndSearch()
        expandedThreads = []
        quoteSelection = [:]
        mentionCache = [:]
        correspondenceCache = [:]
        trashUndo = []
        snoozes = []
        snoozeRequest = nil
        snoozeWake?.cancel()
        phonePath = []
        calendars = []
        events = []
        calendarErrors = [:]
        calendarGeneration &+= 1
        loadedRange = nil
        editingEvent = nil
        selectedEvent = nil
        savedMeetings = [:]
        tasks = []
        selectedTask = nil
        followUpRequest = nil
        setAddressBook([])
        contactsLoad = nil // a load for the account left must not hold up the next one
        isLoadingContacts = false
        contactsLoaded = false
        contactsErrors = [:]
        contactSearch = ""
    }

    private func activate(_ a: AccountSettings, password: String) async {
        let launching = mail == nil && account?.id == a.id // `init` already shows its cached Inbox; nothing else is loaded
        activation &+= 1
        let generation = activation
        await watcher?.stop()
        await mail?.disconnect()
        // The account left keeps its Inbox number in the switcher until the next check.
        if let old = account, old.id != a.id { otherUnread[old.id] = inboxUnread }
        account = a
        otherUnread[a.id] = nil
        passwordRejected = false
        mail = MailService(account: a, password: password, cache: cache)
        startCalendarService(password: password)
        contactsService = ContactsService(account: a, password: password)
        otherDAV[a.id] = nil // the shown account uses the two above
        if !launching { resetSession(); showCached(a) }
        await refresh()
        // A newer activation (fast switching, retry, removal) started meanwhile: it does the rest.
        guard generation == activation else { return }
        // Address-book contacts in the background: the writer suggests them before Contacts is opened.
        Task { await loadContacts(force: false) }
        scheduleSnoozeWake()
        startOtherUnreadLoop()
        await watcher?.stop() // one watcher at a time, whatever started meanwhile
        guard generation == activation else { return }
        let w = MailWatcher(account: a, password: password)
        watcher = w
        await w.start(folder: "INBOX", onChange: { change in
            await AppModel.shared.mailChanged(change)
        }, onLoginRejected: { await AppModel.shared.loginRejected() })
        await ReminderScheduler.requestAuthorization()
        recoverUnsentDrafts()
        cache.prune()
        await connectHaven()
    }

    /// The account's snoozes and its cached Inbox, shown at once while the sync runs.
    private func showCached(_ a: AccountSettings) {
        snoozes = SnoozeStore.entries(account: a.id)
        messages = listable(cache.summaries(folder: "INBOX", account: a.id))
    }

    // MARK: Mail

    func refresh() async {
        guard mail != nil else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        _ = await releaseDueSnoozes(refetchFolders: false)
        do {
            try await reloadFolders()
            await rescueFromJunk()
            await learnOtherFolderCounts()
            await loadSection(sidebarSelection, force: true, releaseSnoozes: false) // snoozes released above
        } catch { report(error) }
        if accounts.count > 1 { Task { await checkOtherAccounts() } }
    }

    /// The watcher saw the Inbox change. An echo of our own flag change is skipped; the rest coalesces into one sync at a time.
    func mailChanged(_ change: MailChange = .messages) async {
        if change == .flags, Date().timeIntervalSince(ownFlags.latest) < 5 { return }
        await mailSync.submit(change)
    }

    /// New or removed mail: folders, then the Inbox list (if shown) or a "new mail" check. Only flags changed
    /// elsewhere: folders (counts), then the flags of the listed Inbox mails, without a full reload.
    private func syncMail(_ change: MailChange) async {
        guard let mail else { return }
        let inboxBefore = inboxFolder
        let reloaded: Bool
        do { try await reloadFolders(); reloaded = true } catch {
            reloaded = false
            if SignInError.isAuthFailure(error) { report(error) } // a refused password must not fail silently
        }
        if change == .flags { await syncInboxFlags(mail); return }
        await rescueFromJunk()
        if currentFolder == "INBOX" && !isSearchActive {
            await loadMessages(reset: true)
        } else if !reloaded || inboxFolder != inboxBefore, // only when the Inbox's counts changed (new mail)
                  let a = account, let r = try? await mail.messages(in: "INBOX", page: 0) {
            await MailNotifier.process(inbox: r.messages, account: a.id)
        }
    }

    /// A flag change elsewhere: the newest Inbox page gives the listed mails their flags; the unread number is
    /// relearnt only when the server's count changed. Mail flagged deleted (hidden by the list) takes a full reload.
    private func syncInboxFlags(_ mail: MailService) async {
        guard currentFolder == "INBOX", !isSearchActive else { return }
        if unreadOnly { await loadMessages(reset: true); return } // mail read elsewhere leaves the unread list
        let asked = Date()
        guard let r = try? await mail.messages(in: "INBOX", page: 0),
              mail === self.mail, currentFolder == "INBOX", !isSearchActive, !unreadOnly else { return }
        let flags = Dictionary(r.messages.map { ($0.id, $0.flags) }, uniquingKeysWith: { a, _ in a })
        if messages.contains(where: { flags[$0.id]?.contains("\\Deleted") == true }) { await loadMessages(reset: true); return }
        var list = messages
        for i in list.indices { if let f = flags[list[i].id] { list[i].flags = f } }
        list = ownFlags.applied(to: list, since: asked)
        if list != messages { messages = list }
        await learnUnread("INBOX")
    }

    /// Connects to Slyy Haven on this Mac (its socket in the shared Slyy app group). iOS has no Haven.
    func connectHaven() async {
        #if os(macOS)
        await haven?.close()
        haven = nil
        await Self.installHaven()
        guard let path = HavenClient.defaultSocketPath(teamID: Self.teamID) else { havenState = .notInstalled; return }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        do {
            let client = try await HavenClient.connect(path: path, app: "Slyy Mailr", version: version)
            haven = client
            havenState = .connected
            await client.onStatus { s in Task { @MainActor [weak self] in self?.havenLink = s } }
        } catch HavenClient.Failure.notInstalled { havenState = .notInstalled } catch { havenState = .failed(error.localizedDescription) }
        #else
        havenState = .notInstalled
        #endif
    }

    /// A fresh assistant run on the current Haven connection (the client reconnects by itself if Haven restarted).
    func assistant() async -> MailAssistant? {
        if haven == nil, havenState != .notInstalled { await connectHaven() }
        // The agent may search and read this mailbox (read-only) through Mailr's own connection.
        return haven.map { MailAssistant(client: $0, mailbox: mail) }
    }

    #if os(macOS)
    /// Installs or updates Slyy Haven, which comes inside this app (slyy-haven: docs/desktop_apps.md). Returns at once if it is up to date.
    private static func installHaven() async {
        let installer = xpc_connection_create("ai.slyy.haven.installer", nil)
        xpc_connection_set_event_handler(installer) { @Sendable _ in }
        xpc_connection_resume(installer)
        await withCheckedContinuation { done in
            xpc_connection_send_message_with_reply(installer, xpc_dictionary_create(nil, nil, 0), nil) { @Sendable _ in done.resume() }
        }
        xpc_connection_cancel(installer)
    }

    /// Our Apple Team ID from the app's own code signature (names the shared app group).
    static let teamID: String? = {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any] else { return nil }
        return dict[kSecCodeInfoTeamIdentifier as String] as? String
    }()
    #endif

    /// A whole conversation (`single`: just this message) for its own window (double-click in the list); the main reader is not touched.
    /// Returns as soon as the list is known, without bodies: the window loads them itself (`windowBody`), so its first
    /// message never waits for the others. Opening the window reads it: its unread mail is marked read in one command per folder.
    /// `unfolded`: the messages the window shows open (the rest folded): the newest, and `s` when older (`unfolded(_:opened:)`).
    func conversationForWindow(_ s: MessageSummary, single: Bool = false) async -> (messages: [MessageSummary], unfolded: Set<String>) {
        guard let mail else { return ([s], [s.id]) }
        var list = single ? [s] : await lookUpConversation(of: s)
        let unfolded = Self.unfolded(list, opened: s)
        let unread = list.filter { !$0.isSeen }
        if !unread.isEmpty {
            setLocalFlag("\\Seen", on: true, ids: Set(unread.map(\.id))) // the list shows them read too
            // Not awaited: the window's bodies need not wait for the STORE.
            Task { do { try await mail.setFlag("\\Seen", on: true, for: unread) } catch { report(error) } }
            for i in list.indices { list[i].flags.insert("\\Seen") } // and so does the window
        }
        return (list, unfolded)
    }

    /// One message's body for a window (not kept for the reader): nil when it fails or takes longer than `bodyTimeout`.
    /// Cancelling the caller (the window closes) cancels the fetch too; so does giving up after `bodyTimeout`.
    func windowBody(_ s: MessageSummary) async -> ParsedMessage? {
        guard let mail else { return nil }
        return try? await Deadline.run(seconds: Self.bodyTimeout, cancelsLateWork: true) { try await self.fetchBody(s, mail) }
    }

    /// The one place the reader and conversation windows fetch a mail's body: its text first (attachments and large
    /// inline images come as `pendingAttachments`), on the reader's own connection, never behind list loads or syncs.
    private func fetchBody(_ s: MessageSummary, _ mail: MailService) async throws -> ParsedMessage {
        try await mail.messageText(s, priority: .interactive)
    }

    /// The whole message for a text-first body whose HTML shows inline images too large to come with the text
    /// (`pendingInlineImages`): fetched right after the text in the background (main connection; cached), so the
    /// images show a moment later. nil when none are needed or the fetch failed (the text stays, as does the chip-less gap).
    func bodyWithInlineImages(_ s: MessageSummary, _ p: ParsedMessage) async -> ParsedMessage? {
        guard !p.pendingInlineImages.isEmpty, let mail else { return nil }
        return try? await mail.message(s, markSeen: false, priority: .background)
    }

    /// Messages whose whole source is fetched for forward, reopen or edit (`completeMessage`): their Forward button shows a spinner.
    private(set) var completing: Set<String> = []

    /// The whole message, every attachment loaded, for whatever sends it on or edits it (forward, reopen a draft, edit as new): the
    /// reader's body when complete, else fetched now on the reader connection (cached; it then replaces the reader's text-first body). No
    /// overall deadline (big files take a while); a stalled read ends after the read timeout. Without an account: `CancellationError`.
    func completeMessage(_ s: MessageSummary) async throws -> ParsedMessage {
        if let p = conversationBodies[s.id], p.isComplete { return p }
        guard let mail else { throw CancellationError() }
        completing.insert(s.id)
        defer { completing.remove(s.id) }
        let full = try await mail.message(s, markSeen: false, priority: .interactive)
        useComplete(full, for: s)
        return full
    }

    /// A complete body in place of the text-first one the reader keeps for `s` (its chips then hold the files).
    private func useComplete(_ full: ParsedMessage, for s: MessageSummary) {
        if conversationBodies[s.id] != nil { conversationBodies[s.id] = full }
        if openSummary?.id == s.id, openMessage != nil { openMessage = full }
    }

    /// Reply / Reply all / Forward of message `s` (body `p`; only the selected text if any), written via `present` (a conversation window's
    /// sheet; nil: main writer). A forward takes the attachments: a text-first body is completed first (`completeMessage`).
    func answer(_ kind: ReplyKind, _ p: ParsedMessage, of s: MessageSummary, present: ((ComposeKind) -> Void)? = nil) {
        let write: (ComposeKind) -> Void = present ?? { [weak self] k in self?.compose(k) }
        let m = quoted(p, id: s.id)
        guard Self.needsCompleteMessage(kind, m) else { return write(.answer(kind, m)) }
        Task {
            do {
                try await write(.forward(completeMessage(s)))
            } catch { report(error) }
        }
    }

    /// Whether answering `m` this way needs the whole message first: only a forward (it takes the files along) of a
    /// text-first body; a reply quotes just the text, and a selection (`quoting`) carries no attachments.
    static func needsCompleteMessage(_ kind: ReplyKind, _ m: ParsedMessage) -> Bool { kind == .forward && !m.isComplete }

    /// A part a text-first fetch left out (its attachment chip was clicked), loaded now on the reader connection.
    func pendingAttachment(_ p: AttachmentInfo, of s: MessageSummary) async throws -> Attachment {
        guard let mail else { throw CancellationError() }
        let data = try await mail.attachmentData(s, part: p.part, priority: .interactive)
        return p.attachment(data, id: p.part.hashValue) // chips key it by its part, not by this id
    }

    /// An attached mail to show in its own window (Mac): kept here, the window gets just a reference.
    func keepAttachedMail(_ a: Attachment) -> AttachedMailRef {
        let ref = AttachedMailRef(id: UUID(), filename: a.filename)
        attachedMails.insert(a, for: ref.id.uuidString)
        return ref
    }

    /// The attached mail of a window; nil after a restart (or once five newer ones were opened).
    func attachedMail(_ ref: AttachedMailRef) -> Attachment? { attachedMails.value(for: ref.id.uuidString) }

    /// A conversation (reader or window) opens with its newest message unfolded, and `s` (the one clicked, when older); the rest folded.
    static func unfolded(_ conversation: [MessageSummary], opened s: MessageSummary) -> Set<String> {
        Set([s.id] + conversation.suffix(1).map(\.id))
    }

    /// Background refresh (iOS): checks the Inbox, announces new mail and updates the badge.
    func backgroundCheck() async {
        // Without a shown account: the one to launch with, on a temporary connection.
        let temporary = mail == nil || account == nil
        if temporary, accounts.isEmpty { accounts = storedAccounts() }
        let launch = temporary ? launchAccount() : nil
        let fresh = launch.map { MailService(account: $0.account, password: $0.password, cache: cache) }
        guard let a = launch?.account ?? account, let service = fresh ?? mail else { return }
        if let r = try? await service.messages(in: "INBOX", page: 0) {
            await MailNotifier.process(inbox: r.messages, account: a.id, force: true)
        }
        if let f = try? await service.folders() {
            // The temporary service has no list, so no adjusted counts: its raw number is the best there is.
            if temporary { updateBadge(f.first { $0.specialUse == .inbox }.map { shownCounts($0).unseen } ?? 0) } else if service === mail { applyFolders(f) }
        }
        if temporary { await service.disconnect() }
    }

    /// Opens the message a "new mail" notification points to.
    func openFromNotification(folder: String, uid: UInt32?) async {
        select(.folder(folder))
        await loadMessages(reset: true)
        guard let uid, let m = messages.first(where: { $0.uid == uid }) else { return }
        selectedMessageIDs = [m.id]
        #if os(iOS)
        phonePath = [m]
        #endif
        await open(m)
    }

    func select(_ item: SidebarItem?) {
        sidebarSelection = item
        clearOpenAndSearch()
        Task {
            if item != .calendar, item != .contacts, let f = currentFolder, let a = account { messages = listable(cache.summaries(folder: f, account: a.id)) }
            await loadSection(item, force: false)
        }
    }

    /// Loads what a sidebar item shows: the calendar, the contacts, else the open folder's list.
    private func loadSection(_ item: SidebarItem?, force: Bool, releaseSnoozes: Bool = true) async {
        switch item {
        case .calendar?: await loadEvents(force: force)
        case .contacts?: await loadContacts(force: force)
        default: await loadMessages(reset: true, releaseSnoozes: releaseSnoozes)
        }
    }

    private func clearOpenAndSearch() {
        dropReaderWork()
        openSummary = nil
        openMessage = nil
        resetReader() // nothing is shown any more: let go of the conversation's bodies and renderings (inline images, attachments)
        selectedMessageIDs = []
        lookedUp = []
        searchText = ""
        endSearch()
        unreadOnly = false
    }

    /// `releaseSnoozes: false` when the caller released due snoozes just before.
    func loadMessages(reset: Bool, releaseSnoozes: Bool = true) async {
        guard let mail, let folder = currentFolder else { return }
        let asked = Date()
        // While search results are shown, a refresh (push, Fetch mail, a due snooze) searches again.
        if activeSearch != nil {
            if reset { await search() }
            return
        }
        if unreadOnly {
            guard reset else { return }
            do {
                let raw = try await mail.unread(in: folder)
                let list = unreadShown(raw)
                guard folder == currentFolder, unreadOnly, mail === self.mail else { return }
                messages = ownFlags.applied(to: list, since: asked)
                totalMessages = list.count
                noteUnread(folder, hidden: raw.count - list.count)
            } catch { report(error) }
            return
        }
        if reset {
            page = 0
            if releaseSnoozes { _ = await releaseDueSnoozes() }
        }
        do {
            let r = try await mail.messages(in: folder, page: page)
            guard folder == currentFolder, mail === self.mail else { return } // not if the account was switched meanwhile
            if reset, let f = currentFolderInfo, f.total != r.total {
                // The folder list's numbers are older than this page (changed by a send or discard here, or in another
                // app): fetched again, so the number beside the folder is learnt against the same state as the list.
                try? await reloadFolders()
                guard folder == currentFolder, mail === self.mail else { return }
            }
            // Snoozed messages stay hidden; the total leaves them out too.
            let shown = listable(r.messages)
            hiddenLoaded = (reset ? 0 : hiddenLoaded) + (r.messages.count - shown.count)
            if reset {
                learnTotal(folder: folder, loaded: r.messages, shown: shown, total: r.total, complete: r.messages.count >= r.total)
                // Always relearnt for the shown folder: the server's number can stay the same while what it counts
                // changed (a hidden unread mail left, a moved-in unread mail arrived), and then the number showed 0.
                await learnUnread(folder, force: true)
                messages = ownFlags.applied(to: shown, since: asked)
                dropVanished(loaded: r.messages, folder: folder)
            } else {
                let known = Set(messages.map(\.id))
                let knownIDs = Set(messages.compactMap(\.threadKey))
                messages += ownFlags.applied(to: shown, since: asked).filter { !known.contains($0.id) && !($0.threadKey.map { knownIDs.contains($0) } ?? false) }
            }
            totalMessages = max(0, r.total - hiddenLoaded) // after dropVanished, which counts down what it removes
            contacts.add(r.messages.flatMap(\.from))
            if reset { await loadCompanions(for: folder) }
            if reset, folder == "INBOX", let a = account { await MailNotifier.process(inbox: r.messages, account: a.id) }
        } catch { report(error) }
    }

    private func loadCompanions(for folder: String) async {
        let use = folders.first { $0.serverPath == folder }?.specialUse
        guard let mail, threaded, use != .sent, use != .drafts, let sent = folders.first(where: { $0.specialUse == .sent }) else {
            companions = []
            companionsSentTotal = nil
            return
        }
        guard sent.total != companionsSentTotal else { return } // Sent unchanged: the companions are current
        if let r = try? await mail.messages(in: sent.serverPath, page: 0), folder == currentFolder {
            companions = listable(r.messages)
            companionsSentTotal = sent.total
        }
    }

    /// Sent's message count when `companions` was loaded; nil = load them again (also after sending).
    @ObservationIgnored private var companionsSentTotal: Int?

    var canLoadMore: Bool { !isSearchActive && !unreadOnly && messages.count < totalMessages }

    // MARK: Snooze

    /// The list as shown: without snoozed messages, messages flagged \Deleted (left by clients that don't expunge) and second copies of one
    /// message (same Message-ID in the folder, e.g. old autosaved drafts); of the copies, the newest (highest UID) stays.
    /// `keepSnoozed`: search finds snoozed messages too (the reader says until when and offers Unsnooze).
    private func listable(_ list: [MessageSummary], keepSnoozed: Bool = false) -> [MessageSummary] {
        let keys = keepSnoozed ? Set() : Set(snoozes.map(\.key))
        let kept = list.filter { !$0.flags.contains("\\Deleted") }
        let newest = Dictionary(kept.compactMap { m in m.threadKey.map { ("\(m.folder)|\($0)", m.uid) } }) { max($0, $1) }
        return kept.filter { m in
            if !keys.isEmpty, keys.contains(SnoozeStore.key(for: m)) { return false }
            return m.threadKey.map { newest["\(m.folder)|\($0)"] == m.uid } ?? true
        }
    }

    /// What the server counts but the list does not show, per folder: hidden copies, snoozed or \Deleted messages, in Drafts drafts grouped
    /// into one row. Numbers shown are the server's less this, so a folder's number matches its list and its "Unread only" view.
    private(set) var countAdjust: [String: CountAdjust] = [:]
    /// `unseenAt` / `totalAt`: the server's unread / total count each part was learnt against (relearnt when it changes).
    struct CountAdjust: Equatable { var total = 0; var unseen = 0; var unseenAt: Int?; var totalAt: Int? }

    /// Sidebar / list numbers: the server's counts less what the list leaves out. The total part holds only for the count it was learnt at:
    /// against another (both drafts of a conversation sent, a page learnt after the folder list) the server's number shows until relearnt.
    func shownCounts(_ f: IMAPFolder) -> (total: Int, unseen: Int) {
        let a = countAdjust[f.serverPath] ?? CountAdjust()
        return (max(0, a.totalAt == f.total ? f.total - a.total : f.total), max(0, f.unseen - a.unseen))
    }

    /// The open folder's unread number (list header, "n unread").
    var currentUnread: Int { currentFolderInfo.map { shownCounts($0).unseen } ?? 0 }

    static let numberless: Set<SpecialUse?> = [.sent, .trash, .archive] // folders without a number in the sidebar
    /// A folder's number in the sidebar: Drafts counts its drafts; `numberless` ones show none; the rest their unread.
    func sidebarCount(_ f: IMAPFolder) -> Int {
        if f.specialUse == .drafts { return shownCounts(f).total }
        return Self.numberless.contains(f.specialUse) ? 0 : shownCounts(f).unseen
    }

    /// The unread mail of a folder as "Unread only" lists it: newest first, without what the list hides.
    func unreadShown(_ unread: [MessageSummary]) -> [MessageSummary] { SearchResults(query: "", hits: listable(unread)).all }

    /// Learns a folder's unread number from the "Unread only" query, so both agree; only if the server's count changed, or `force`.
    private func learnUnread(_ folder: String, force: Bool = false) async {
        guard let mail, let f = folders.first(where: { $0.serverPath == folder }),
              force || countAdjust[folder]?.unseenAt != f.unseen else { return }
        guard f.unseen > 0 else { noteUnread(folder, hidden: 0); return }
        guard let raw = try? await mail.unread(in: folder), mail === self.mail else { return } // not into another account's folder of the same name
        noteUnread(folder, hidden: raw.count - unreadShown(raw).count)
    }

    /// Records that `hidden` of the folder's unread mails are not listed (learnt at the server's current count).
    /// What is hidden, not what is shown: the unread query stops at 300, the server's count does not.
    func noteUnread(_ folder: String, hidden: Int) {
        guard let f = folders.first(where: { $0.serverPath == folder }) else { return }
        countAdjust[folder, default: CountAdjust()].unseen = max(0, hidden)
        countAdjust[folder, default: CountAdjust()].unseenAt = f.unseen
        if f.specialUse == .inbox { updateBadge() }
    }

    /// Folders with an unread number in the sidebar other than the open one: relearnt whenever the server's count
    /// changed. (Drafts' number is relearnt with every new folder list, see `learnDraftsTotal`.)
    private func learnOtherFolderCounts() async {
        guard let mail else { return }
        for f in folders where f.isSelectable && f.serverPath != currentFolder && f.specialUse != .drafts && !Self.numberless.contains(f.specialUse) {
            guard mail === self.mail else { return } // switched accounts meanwhile: these folders are not shown any more
            await learnUnread(f.serverPath)
        }
        updateBadge()
    }

    /// Drafts' number counts the rows its list would show (no \Deleted or hidden copies, a conversation as one row): learnt from its newest
    /// page whenever the server's count changed since (a draft saved, sent or discarded anywhere), so it matches the list.
    private func learnDraftsTotal() async {
        guard let mail, let f = folders.first(where: { $0.specialUse == .drafts }), countAdjust[f.serverPath]?.totalAt != f.total else { return }
        guard f.total > 0 else { learnTotal(folder: f.serverPath, page: ([], 0)); return } // empty: nothing to fetch
        guard let r = try? await mail.messages(in: f.serverPath, page: 0), mail === self.mail else { return } // not into another account's Drafts
        learnTotal(folder: f.serverPath, page: r)
    }

    /// The total part from a folder's newest page as the server returned it.
    func learnTotal(folder: String, page r: (messages: [MessageSummary], total: Int)) {
        learnTotal(folder: folder, loaded: r.messages, shown: listable(r.messages), total: r.total, complete: r.messages.count >= r.total)
    }

    /// The total part: hidden messages of the loaded page; in Drafts (whole folder loaded) one per row. `total` is the server's count with
    /// this page, newer than the folder list's: the folder takes it, so the number and the list are counted from one state.
    func learnTotal(folder: String, loaded: [MessageSummary], shown: [MessageSummary], total: Int, complete: Bool) {
        guard let i = folders.firstIndex(where: { $0.serverPath == folder }) else { return }
        if folders[i].total != total { folders[i].total = total }
        let rows = folders[i].specialUse == .drafts && threaded ? MessageThreads.group(shown).count : shown.count
        countAdjust[folder, default: CountAdjust()].total = max(0, complete ? total - rows : loaded.count - shown.count)
        countAdjust[folder, default: CountAdjust()].totalAt = total
    }

    func snoozeEntry(for s: MessageSummary) -> SnoozeEntry? {
        guard !snoozes.isEmpty else { return nil }
        let key = SnoozeStore.key(for: s)
        return snoozes.first { $0.key == key }
    }

    func isSnoozed(_ s: MessageSummary) -> Bool { snoozeEntry(for: s) != nil }

    /// What snoozing this message hides: its conversation as the reader shows it, the copies in this folder, and `s`; else just `s`.
    func snoozeTargets(for s: MessageSummary) -> [MessageSummary] {
        guard threaded else { return [s] }
        let shown = openConversation.contains { $0.id == s.id } ? openConversation : conversation(of: s)
        let list = actionable(shown).filter { $0.folder == currentFolder || $0.folder == s.folder }
        return list.contains { $0.id == s.id } ? list : list + [s]
    }

    /// Hides the messages until `until`, then a notification reminds and they return unread; marked read meanwhile so counts match.
    func snooze(_ list: [MessageSummary], until: Date) async {
        guard let a = account, !list.isEmpty else { return }
        let batch = UUID().uuidString
        snoozes = SnoozeStore.add(list.map { SnoozeEntry($0, until: until, batch: batch) }, account: a.id)
        let unread = list.filter { !$0.isSeen }
        if !unread.isEmpty { setLocalFlag("\\Seen", on: true, ids: Set(unread.map(\.id))) }
        removeLocally(list) // the reader moves on as after Archive
        #if os(iOS)
        let ids = Set(list.map(\.id))
        phonePath.removeAll { ids.contains($0.id) }
        #endif
        // One reminder for the newest message (a whole conversation is snoozed together).
        if let newest = list.max(by: { $0.date < $1.date }) {
            await SnoozeStore.scheduleReminder(for: SnoozeEntry(newest, until: until, batch: batch))
        }
        scheduleSnoozeWake()
        if !unread.isEmpty, let mail {
            // Quietly: the next refresh shows the server's state anyway.
            try? await mail.setFlag("\\Seen", on: true, for: unread)
        }
        for f in Set(list.map(\.folder)) { await learnUnread(f, force: true) }
    }

    /// Shows a snoozed message again now (and cancels its reminder).
    func unsnooze(_ s: MessageSummary) async {
        if let e = snoozeEntry(for: s) { await unsnooze(entry: e) }
    }

    private func unsnooze(entry e: SnoozeEntry) async {
        guard let a = account else { return }
        // A conversation snoozed together comes back together.
        var keys: Set<String> = [e.key]
        if let batch = e.batch { keys.formUnion(snoozes.filter { $0.batch == batch }.map(\.key)) }
        SnoozeStore.cancelReminders(keys: Array(keys))
        snoozes = SnoozeStore.remove(keys: keys, account: a.id)
        scheduleSnoozeWake()
        await learnUnread(e.folder, force: true)
        await loadMessages(reset: true)
    }

    /// Due snoozes: removed from the store, marked unread on the server so they stand out, shown again. Returns whether any were due.
    @discardableResult
    func releaseDueSnoozes(refetchFolders: Bool = true) async -> Bool {
        guard let a = account, snoozes.contains(where: { $0.until <= Date() }) else { return false }
        let (due, rest) = SnoozeStore.takeDue(account: a.id)
        snoozes = rest
        guard !due.isEmpty else { return false }
        if let mail {
            try? await mail.setFlag("\\Seen", on: false, for: due.map(\.summary))
            if refetchFolders { try? await reloadFolders() }
        }
        for f in Set(due.map(\.folder)) { await learnUnread(f, force: true) }
        return true
    }

    /// Releases what is due when the next snooze ends, while the app runs.
    private func scheduleSnoozeWake() {
        snoozeWake.take()?.cancel()
        guard let next = snoozes.map(\.until).min() else { return }
        snoozeWake = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64((max(0, next.timeIntervalSinceNow) + 1) * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.snoozeDue()
        }
    }

    /// A snooze ended (timer or its notification): show the messages again.
    func snoozeDue() async {
        if await releaseDueSnoozes(), currentFolder != nil, !isSearchActive { await loadMessages(reset: true) }
        scheduleSnoozeWake()
    }

    /// Dates mentioned in a message's own text (quotes skipped), best first; memoized per message.
    func dateMentions(for s: MessageSummary, parsed p: ParsedMessage) -> [DateMention] {
        if let known = mentionCache[s.id] { return known }
        let found = DateMentions.find(in: p.plainText, sentAt: p.date ?? s.date)
        mentionCache[s.id] = found
        return found
    }

    /// What the reader shows of a message (inlined images, invite, …), computed once per message, not on every redraw.
    /// A text-first body and the whole message are rendered apart (chips, inline images), keyed by completeness.
    /// Mails the reader shows with their Markdown rendered (⇧⌘P, or "Render Markdown" in a message's ⋯ menu).
    var markdownShown: Set<String> = []
    /// Events (by UID) an opened REPLY or CANCEL was applied to: only their cards say "applied to your calendar".
    private(set) var appliedReplies: Set<String> = []

    /// What a mail's web view shows: its text with the Markdown rendered as the writer does, when asked;
    /// else the clean copy (quoted text folded or not) or the mail as is.
    func bodyHTML(_ id: String, _ p: ParsedMessage, quoted: Bool) -> String {
        guard markdownShown.contains(id) else { return rendered(id, p).shown(quoted: quoted) }
        return HTMLText.fromPlain(p.plainText, markdown: true)
    }

    func rendered(_ id: String, _ p: ParsedMessage) -> RenderedMessage {
        let key = p.isComplete ? id : id + "#text"
        if let known = renderedCache.value(for: key) { return known }
        let r = RenderedMessage(p, labels: .localized)
        renderedCache.insert(r, for: key)
        return r
    }

    /// Tests: how many renderings are kept.
    var renderedCountForTesting: Int { renderedCache.count }

    /// The best date suggestion for a message, loading its text (without marking it read) when not shown yet.
    func dateSuggestion(for s: MessageSummary) async -> DateMention? {
        if let known = mentionCache[s.id] { return known.first }
        return (try? await loadBody(s)).flatMap { dateMentions(for: s, parsed: $0).first }
    }

    /// "Snooze…" from a menu: RootView asks for the time.
    func requestSnooze(_ list: [MessageSummary], suggestion: DateMention? = nil) {
        guard !list.isEmpty else { return }
        snoozeRequest = SnoozeRequest(messages: list, suggestion: suggestion)
    }

    /// The "Load more" button and the row that appears at the end both ask; one page at a time.
    @ObservationIgnored private var loadingMore = false

    func loadMore() async {
        guard canLoadMore, !loadingMore else { return }
        loadingMore = true
        defer { loadingMore = false }
        page += 1
        await loadMessages(reset: false)
    }

    /// The search field changed: search after a short pause in typing; empty goes back to the folder.
    func searchTextChanged() {
        searchTask?.cancel()
        guard !searchText.trimmingCharacters(in: .whitespaces).isEmpty else {
            endSearch()
            Task { await loadMessages(reset: true) }
            return
        }
        searchTask = Task {
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            await search()
        }
    }

    /// Searches the open folder: sender, recipient and subject hits first, then messages that only mention the
    /// words in the text; each message once. A result for text that has been typed over is dropped.
    func search() async {
        guard let mail, let folder = currentFolder else { return }
        let q = searchText.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { endSearch(); await loadMessages(reset: true); return }
        activeSearch = q
        isSearching = true
        defer { isSearching = false }
        do {
            let asked = Date()
            let hits = try await mail.search(in: folder, text: q)
            guard q == searchText.trimmingCharacters(in: .whitespaces), folder == currentFolder, activeSearch == q else { return }
            let r = SearchResults(query: q, hits: listable(unreadOnly ? hits.filter { !$0.isSeen } : hits, keepSnoozed: true))
            searchMentionIDs = Set(r.mentions.map(\.id))
            messages = ownFlags.applied(to: r.all, since: asked)
        } catch { report(error) }
    }

    private func endSearch() {
        searchTask?.cancel()
        activeSearch = nil
        searchMentionIDs = []
    }

    /// Shows a message. An unread one becomes read only after it stayed in focus for `readAfter` (U toggles at once).
    /// Asked for while reconnecting, it waits for the connection (`loadBody`) instead of showing nothing. `tries`: see `bodyFailed`.
    func open(_ s: MessageSummary?, tries: Int = 3) async {
        guard let s else {
            openSummary = nil
            openMessage = nil
            return
        }
        if isEditableDraft(s) { return compose(.draft(s)) }
        let clicked = ContinuousClock.now
        // The same conversation: listed in it, or (while being looked up) linked to the open mail. A related mail outside it (a copy from
        // another folder) loads its own, but the fetches of the mails shown go on (cancelled, they showed "Couldn't load this mail").
        let related = isInOpenConversation(s)
        let sameConversation = openConversation.contains { $0.id == s.id } || (related && openConversation.isEmpty)
        if !sameConversation { dropReaderWork(keeping: s.id, keepLoads: related) } // clicked again while loading: wait for that fetch
        openSummary = s
        openMessage = nil
        if !sameConversation { // at once the conversation as the list shows it (the lookup adds what the list lacks)
            let convo = threaded ? conversation(of: s) : []
            resetReader(convo, unfolded: Self.unfolded(convo, opened: s))
        }
        bodyErrors[s.id] = nil
        loadNewestFirst(opening: s)
        openToken += 1
        let token = openToken
        isLoadingMessage = true
        defer { if openToken == token { isLoadingMessage = false } }
        do {
            let m = try await loadBody(s)
            guard openSummary?.id == s.id else { return }
            openMessage = m
            markReadLater(s)
            expandedMessages.insert(s.id)
            reloadCards()
            if threaded && !sameConversation {
                // After the clicked mail: the server lookup, for what the list lacks. Cancelled (and checked) when another
                // conversation opens, so it never writes into that one.
                let token = conversationToken
                conversationWork?.cancel()
                conversationWork = Task {
                    try? await Task.sleep(until: clicked + Self.conversationDelay, clock: .continuous)
                    guard !Task.isCancelled, conversationToken == token else { return }
                    let convo = await lookUpConversation(of: s)
                    // Another mail of this conversation opened meanwhile (same token) gets the conversation too.
                    guard !Task.isCancelled, conversationToken == token,
                          let shown = openSummary, shown.id == s.id || convo.contains(where: { $0.id == shown.id }) else { return }
                    openConversation = convo
                    expandedMessages.formUnion(Self.unfolded(convo, opened: s)) // a newer mail the list lacked
                    reloadCards()
                }
            }
            contacts.add(m.from + m.to + m.cc)
            // Apply incoming replies/cancellations to my calendar automatically; not my own answer come back to me (I organize it).
            let sender = m.from.first?.address ?? ""
            for part in rendered(s.id, m).calendarParts where part.method == "CANCEL" || part.method == "REPLY" && !isMine(sender) {
                // Only the organizer may cancel, only the attendee may answer for themself; say so plainly otherwise.
                do {
                    if let uid = try await calendarService?.apply(itip: part.ics, from: sender) { appliedReplies.insert(uid) }
                } catch let refused as ITIPError { report(refused) } catch {}
            }
        } catch {
            let focused = openSummary?.id == s.id
            if !focused, !(error is Deadline.Exceeded || error is CancellationError || error is ReaderError) { report(error) }
            // Only while no newer open() is in charge; its other cards load now too (before, only after the clicked mail loaded).
            bodyFailed(s, error, shown: focused && openToken == token && openMessage == nil, tries: tries) { await self.open(s, tries: $0) }
            reloadCards()
        }
    }

    /// Bodies fetched before show at once; the newest one's fetch starts first (before the opened one's and the lookup), waited for as an unfold.
    private func loadNewestFirst(opening s: MessageSummary) {
        for m in openConversation where expandedMessages.contains(m.id) { _ = knownBody(m) }
        guard let newest = openConversation.last, newest.id != s.id, needsBody(newest.id), let mail else { return }
        _ = startBodyLoad(newest, mail)
        Task { await unfold(newest, focusing: false) }
    }

    /// The reader shows `conversation` afresh: no bodies, errors or renderings of the one before; `unfolded` open.
    private func resetReader(_ conversation: [MessageSummary] = [], unfolded: Set<String> = []) {
        openConversation = conversation
        conversationBodies = [:]
        bodyErrors = [:]
        renderedCache.removeAll()
        expandedMessages = unfolded
    }

    /// Stops the reader's work for the conversation shown so far: open()'s follow-up, the inline-image fetches and
    /// the body fetches nobody will show any more (all but `keeping`'s, the mail being opened again).
    /// `keepLoads`: the next mail belongs to the same conversation, so its body fetches go on (and fill its cards).
    private func dropReaderWork(keeping: String? = nil, keepLoads: Bool = false) {
        conversationToken += 1
        conversationWork.take()?.cancel()
        for t in inlineImageLoads { t.cancel() }
        inlineImageLoads = []
        guard !keepLoads else { return }
        let shown = Set(openConversation.map(\.id) + (openSummary.map { [$0.id] } ?? []))
        for id in Self.staleBodyLoads(Set(bodyLoads.keys), shown: shown, keeping: keeping) { bodyLoads[id]?.cancel() }
        bodyLoads = bodyLoads.filter { $0.key == keeping }
    }

    /// The body fetches to cancel when the reader leaves a conversation: those for the messages it showed, except
    /// `keeping` (the one being opened). Others (e.g. a reply's original fetched via `body(of:)`) just run out.
    static func staleBodyLoads(_ loading: Set<String>, shown: Set<String>, keeping: String?) -> Set<String> {
        loading.intersection(shown).subtracting(keeping.map { [$0] } ?? [])
    }

    /// A fetch (open() or unfold) that ended without `s`'s body. Only a card still `shown` without a body or another fetch (which
    /// fills it) changes: a cancelled fetch is "not loaded yet" and loads `again` in a task of its own, at most `tries` more times (no
    /// loop), then offers Try again; any other error offers Try again with its reason, never an alert. A rejected password or a vanished
    /// folder still goes to `report`, which handles those. Before, the clicked mail and a second cancellation showed "interrupted".
    private func bodyFailed(_ s: MessageSummary, _ error: Error, shown: Bool, tries: Int, again: @escaping @MainActor (Int) async -> Void) {
        guard shown, conversationBodies[s.id] == nil, bodyLoads[s.id] == nil else { return }
        if error is CancellationError, tries > 0 { Task { await again(tries - 1) } } else {
            bodyErrors[s.id] = error is CancellationError ? ReaderError.interrupted.userText
                : error is Deadline.Exceeded ? String(localized: "The server did not answer in time.") : error.userText
        }
        if (error as? IMAPError)?.isMissingMailbox == true || SignInError.isAuthFailure(error) { report(error) }
    }

    /// Folds/unfolds one message of the open conversation, loading its body the first time.
    func toggleFold(_ m: MessageSummary) async {
        if expandedMessages.contains(m.id) { expandedMessages.remove(m.id) } else { await unfold(m) }
    }

    func unfold(_ m: MessageSummary, focusing: Bool = true, tries: Int = 3) async {
        // Only the open conversation's messages (e.g. not those of "Unfold all" still going after another mail opened).
        guard isShown(m.id) else { return }
        let token = conversationToken
        expandedMessages.insert(m.id)
        if focusing { focus(m) }
        bodyErrors[m.id] = nil
        do {
            let parsed = try await loadBody(m)
            guard wanted(m, since: token) else { return } // another conversation opened meanwhile
            if openSummary?.id == m.id { openMessage = parsed }
        } catch {
            bodyFailed(m, error, shown: isShown(m.id) && expandedMessages.contains(m.id), tries: tries) { await self.unfold(m, focusing: false, tries: $0) }
        }
    }

    /// An expanded card with neither a body nor a fetch running for it.
    private func needsBody(_ id: String) -> Bool { expandedMessages.contains(id) && conversationBodies[id] == nil && bodyLoads[id] == nil }

    /// The conversation is shown (again): its expanded cards without a body, fetch or real error (a stale "interrupted"
    /// from a cancelled fetch) load again; before, they kept "Couldn't load this mail" until Try again.
    func reloadCards() {
        for m in openConversation where needsBody(m.id) && [nil, ReaderError.interrupted.userText].contains(bodyErrors[m.id]) { Task { await unfold(m, focusing: false) } }
    }

    /// A body fetched for `s` since `token` is kept: no other conversation opened meanwhile, or `s` belongs to the one
    /// shown or still being looked up (else a body finished during the lookup was dropped and its card "interrupted").
    func wanted(_ s: MessageSummary, since token: Int) -> Bool { conversationToken == token || isShown(s.id) || isInOpenConversation(s) }

    /// `s` belongs to the conversation the reader shows (or looks up): listed in it, grouped with the open mail in the list, or linked by
    /// Message-ID / References. Opening it then keeps the conversation's fetches; judged by the loaded conversation alone, a click in its
    /// first moments (still empty) or on a copy from another folder counted as new and cancelled them all ("Couldn't load this mail").
    func isInOpenConversation(_ s: MessageSummary) -> Bool {
        guard let open = openSummary else { return false }
        if open.id == s.id || openConversation.contains(where: { $0.id == s.id }) { return true }
        if let i = threadIndex[s.id], i == threadIndex[open.id] { return true }
        let shown = [open] + openConversation
        let keys = Set(shown.flatMap { [$0.threadKey].compactMap { $0 } + $0.parentKeys })
        return ([s.threadKey].compactMap { $0 } + s.parentKeys).contains(where: keys.contains)
    }

    /// The message is shown in the reader: the open one or one of the open conversation.
    func isShown(_ id: String) -> Bool { openSummary?.id == id || openConversation.contains { $0.id == id } }

    /// Makes a message of the open conversation the target of Reply/Archive/Delete.
    func focus(_ m: MessageSummary) {
        openSummary = m
        if let body = conversationBodies[m.id] { openMessage = body }
        // The Delete key and list actions then act on this message, not the conversation (unless several rows are selected on purpose).
        if selectedMessageIDs.count <= 1, messages.contains(where: { $0.id == m.id }) { selectedMessageIDs = [m.id] }
        markReadLater(m)
    }

    /// How long an unread message must stay in focus before it is marked read.
    static let readAfter: Duration = .seconds(10)
    @ObservationIgnored private var readTimer: Task<Void, Never>?

    /// Marks `m` read once it has been the focused message for `readAfter`; focusing another one starts over.
    private func markReadLater(_ m: MessageSummary) {
        readTimer?.cancel()
        guard !m.isSeen else { return }
        readTimer = Task { [weak self] in
            try? await Task.sleep(for: Self.readAfter)
            guard !Task.isCancelled, let self, let s = self.openSummary, s.id == m.id, !s.isSeen else { return }
            await self.toggleFlag("\\Seen", for: [s])
        }
    }

    // MARK: Reply to a selection / one message

    /// Text selected in a shown message, by MessageSummary.id: Reply / Forward of that message quote only this.
    var quoteSelection: [String: String] = [:]

    /// Remembers (or, when empty, forgets) the selection in one message.
    func setQuoteSelection(_ text: String, for id: String) {
        let kept: String? = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
        if quoteSelection[id] != kept { quoteSelection[id] = kept }
    }

    /// The message to answer or forward: just the selected text when some is selected in it.
    func quoted(_ p: ParsedMessage, id: String?) -> ParsedMessage {
        id.flatMap { quoteSelection[$0] }.map(p.quoting) ?? p
    }

    /// The body of one message, loaded (and kept) if it is not shown yet, e.g. a folded section. Not marked read:
    /// the reader marks what stays in focus (`markReadLater`), a window what it shows (`conversationForWindow`).
    func body(of s: MessageSummary) async -> ParsedMessage? {
        do { return try await loadBody(s) } catch {
            if !(error is ReaderError) { report(error) } // not connected: no alert, the caller shows Try again
            return nil
        }
    }

    /// A message's body: the one already shown or kept for the conversation, else loaded from the server (not marking it read) and kept for
    /// the conversation. Waits at most `bodyTimeout` (then `Deadline.Exceeded`); one fetch per message at a time. A fetch that timed out or
    /// failed is dropped: a timed-out one is cancelled (`startBodyLoad`), closing its stalled reader connection (MailService), so Try again
    /// starts afresh on a new connection, not behind it. The fetch keeps its body itself when it finishes (`keepBody`), even when every caller stopped
    /// waiting (a restarted follow-up, a click): a card still shown then fills instead of offering Try again for nothing.
    private func loadBody(_ s: MessageSummary) async throws -> ParsedMessage {
        if let p = knownBody(s) { return p }
        let mail = try await connectedMail()
        let load = bodyLoads[s.id] ?? startBodyLoad(s, mail)
        do {
            let token = conversationToken
            let p = try await Deadline.run(seconds: Self.bodyTimeout) { try await load.value }
            if wanted(s, since: token) { keepBody(p, for: s, from: load) } else if bodyLoads[s.id] == load { bodyLoads[s.id] = nil }
            return p
        } catch {
            // Unless only this caller gave up (cancelled, e.g. its conversation was left): then the fetch goes on.
            if bodyLoads[s.id] == load, load.isCancelled || !(error is CancellationError) { bodyLoads[s.id] = nil }
            throw error
        }
    }

    /// Starts the one fetch of `s`'s body; when it succeeds its body is kept even if nobody waits for it any more. After `bodyTimeout`
    /// it is cancelled and every caller waiting for it gets the timeout (before, the others got a cancellation: "interrupted").
    private func startBodyLoad(_ s: MessageSummary, _ mail: MailService) -> Task<ParsedMessage, Error> {
        let load = Task<ParsedMessage, Error> { try await Deadline.run(seconds: Self.bodyTimeout, cancelsLateWork: true) { try await self.fetchBody(s, mail) } }
        bodyLoads[s.id] = load
        let token = conversationToken
        Task { [weak self] in
            guard let p = try? await load.value, let self, self.wanted(s, since: token) else { return }
            self.keepBody(p, for: s, from: load)
        }
        return load
    }

    /// `s`'s body kept for the conversation, else one fetched lately (then kept). Never the open mail's body for another card's.
    private func knownBody(_ s: MessageSummary) -> ParsedMessage? {
        if let p = conversationBodies[s.id] { return p }
        guard let p = recentBodies.value(for: s.id) else { return nil }
        keepBody(p, for: s)
        return p
    }

    /// A finished fetch (or a body fetched lately): kept for the conversation (once; then its large inline images are fetched).
    private func keepBody(_ p: ParsedMessage, for s: MessageSummary, from load: Task<ParsedMessage, Error>? = nil) {
        if bodyLoads[s.id] == load { bodyLoads[s.id] = nil }
        guard conversationBodies[s.id] == nil else { return }
        conversationBodies[s.id] = p
        recentBodies.insert(p, for: s.id)
        bodyErrors[s.id] = nil
        if openSummary?.id == s.id, openMessage == nil { openMessage = p }
        guard !p.pendingInlineImages.isEmpty else { return }
        let token = conversationToken
        inlineImageLoads.append(Task {
            guard let full = await bodyWithInlineImages(s, p), !Task.isCancelled, conversationToken == token else { return }
            useComplete(full, for: s)
        })
    }

    /// The account's mail service, waiting up to 3 s while it reconnects (after sleep, switching accounts):
    /// a body asked for in that moment loads instead of failing. Then "not connected" says why it didn't.
    private func connectedMail() async throws -> MailService {
        for _ in 0..<12 {
            if let mail { return mail }
            try await Task.sleep(for: .milliseconds(250))
        }
        if let mail { return mail }
        throw ReaderError.notConnected
    }

    /// Why a body didn't load when no server error says it.
    enum ReaderError: LocalizedError {
        case notConnected, interrupted
        var errorDescription: String? {
            switch self {
            case .notConnected: String(localized: "Not connected to the mail server.")
            case .interrupted: String(localized: "Loading was interrupted.")
            }
        }
    }

    func toggleThread(_ id: String) { if expandedThreads.contains(id) { expandedThreads.remove(id) } else { expandedThreads.insert(id) } }

    /// → / ← in the list: the selected (or open) conversation unfolds or folds its messages.
    func setSelectedThread(open: Bool) {
        guard showsThreads, let t = threads.first(where: { t in
            t.count > 1 && t.messages.contains { selectedMessageIDs.contains($0.id) || openSummary?.id == $0.id }
        }) else { return }
        if open { expandedThreads.insert(t.id) } else { expandedThreads.remove(t.id) }
    }

    var selectedMessages: [MessageSummary] { messages.filter { selectedMessageIDs.contains($0.id) } }

    /// What an action on this message (the open one, the reader's buttons, Y, ⌫/#) acts on: a selected conversation row's mail, as its
    /// menu (not for ⌫/#: they delete one mail), else the selection when it is several or includes this one, else this one; or the selection.
    func actionTargets(for m: MessageSummary?, row: Bool = true) -> [MessageSummary] {
        if row, showsThreads, let id = selectedThreadRow, selectedMessageIDs == [id], let i = threadIndex[id] { return actionable(threads[i].messages) }
        let selection = selectedMessages
        guard let m else { return selection }
        return selection.count > 1 || selection.contains(where: { $0.id == m.id }) ? selection : [m]
    }

    /// Move to Trash for ⌫, # and the reader: the selection, or `fallback` (the open message) as actionTargets says.
    func deleteSelection(fallback: MessageSummary? = nil, undo: UndoManager? = nil) async {
        await delete(actionTargets(for: fallback, row: false), undo: undo)
    }

    /// Shows a flag change at once: in the list, the open message and its conversation (Sent companions too). The folder's unread count
    /// changes only by its own listed messages whose Seen state changed. Each list is set once, if changed: conversations regroup once.
    func setLocalFlag(_ flag: String, on: Bool, ids: Set<String>) {
        ownFlags.add(flag, on: on, ids: ids)
        let folder = currentFolder
        let before = messages.filter { $0.folder == folder && !$0.isSeen }.count
        for shown in [\.messages, \.companions, \.lookedUp, \.openConversation] as [ReferenceWritableKeyPath<AppModel, [MessageSummary]>] {
            let changed = self[keyPath: shown].setting(flag, on: on) { ids.contains($0.id) }
            if changed != self[keyPath: shown] { self[keyPath: shown] = changed }
        }
        if let s = openSummary, ids.contains(s.id) { if on { openSummary?.flags.insert(flag) } else { openSummary?.flags.remove(flag) } }
        if flag == "\\Seen", let f = folders.firstIndex(where: { $0.serverPath == folder }) {
            let after = messages.filter { $0.folder == folder && !$0.isSeen }.count
            folders[f].unseen = max(0, folders[f].unseen + after - before)
            if countAdjust[folder ?? ""]?.unseenAt != nil { countAdjust[folder ?? ""]?.unseenAt = folders[f].unseen }
            updateBadge()
        }
    }

    func toggleFlag(_ flag: String, for list: [MessageSummary]) async {
        guard let mail, !list.isEmpty else { return }
        if flag == "\\Seen" { readTimer?.cancel() } // U decides; no automatic marking afterwards
        let on = !list.allSatisfy { $0.flags.contains(flag) }
        setLocalFlag(flag, on: on, ids: Set(list.map(\.id)))
        do { try await mail.setFlag(flag, on: on, for: list) } catch { report(error) }
    }

    /// A contact's correspondence: conversations with any of these addresses, from all folders but Trash, Junk and Drafts, newest first.
    /// Searched once per contact (each address once), kept until the account changes; the service drops a message's second folder copy.
    func correspondence(with addresses: [String]) async -> [MessageThread] {
        let key = Set(addresses.map { $0.lowercased() }.filter { !$0.isEmpty }).sorted()
        if let known = correspondenceCache[key] { return known }
        guard let mail, !key.isEmpty else { return [] }
        let skip: [SpecialUse?] = [.trash, .junk, .drafts, .all, .flagged]
        let paths = folders.filter { $0.isSelectable && !skip.contains($0.specialUse) }.map(\.serverPath)
        let threads = MessageThreads.group(await mail.correspondence(with: key, in: paths))
        if mail === self.mail, !paths.isEmpty { correspondenceCache[key] = threads } // not for another account's mail
        return threads
    }

    /// After a reload: messages of this folder open in the reader but gone from the server (deleted by a rule or another client) leave the
    /// reader as if deleted here. Judged only for UIDs the loaded page covers, so an older message from a later page isn't taken as gone.
    func dropVanished(loaded: [MessageSummary], folder: String) {
        let low = loaded.map(\.uid).min() ?? 0
        let present = Set(loaded.map(\.id))
        let open = openConversation + [openSummary].compactMap { $0 }
        let gone = open.filter { $0.folder == folder && $0.uid >= low && !present.contains($0.id) }
        if !gone.isEmpty { removeLocally(Array(Set(gone))) }
    }

    /// The row after the open (or first removed) one, else before it: what the reader shows next. A conversation counts as one row.
    func nextAfterRemoving(_ list: [MessageSummary]) -> MessageSummary? {
        let gone = Set(list.map(\.id))
        let anchor = openSummary.flatMap { s in gone.contains(s.id) ? s.id : nil } ?? list.first?.id
        guard let anchor else { return nil }
        let rows: [[MessageSummary]] = showsThreads ? threads.map(\.messages) : messages.map { [$0] }
        guard let i = rows.firstIndex(where: { row in row.contains { $0.id == anchor } }) else { return nil }
        func pick(_ row: [MessageSummary]) -> MessageSummary? {
            row.filter { !gone.contains($0.id) && $0.folder == currentFolder }.max { $0.date < $1.date }
        }
        return rows[(i + 1)...].lazy.compactMap(pick).first ?? rows[..<i].reversed().lazy.compactMap(pick).first
    }

    /// Removes messages from the list (archived, moved, deleted, snoozed, gone). When the open message goes, the
    /// reader moves on to the next row of the list, shown but left unread (not on the iPhone: see `compactLayout`).
    private func removeLocally(_ list: [MessageSummary]) {
        let ids = Set(list.map(\.id))
        let next = compactLayout ? nil : nextAfterRemoving(list)
        messages.removeAll { ids.contains($0.id) }
        selectedMessageIDs.subtract(ids)
        companions.removeAll { ids.contains($0.id) }
        lookedUp.removeAll { ids.contains($0.id) }
        let remaining = openConversation.filter { !ids.contains($0.id) }
        // Only part of the open conversation went (e.g. one message moved to the Trash): it stays open.
        let keepConversation = remaining.count < openConversation.count && remaining.contains { $0.folder == currentFolder }
        if keepConversation {
            let position = openSummary.flatMap { s in openConversation.firstIndex { $0.id == s.id } } ?? 0
            openConversation = remaining
            for id in ids { conversationBodies[id] = nil; expandedMessages.remove(id) }
            if let s = openSummary, ids.contains(s.id) {
                // Focus the message that followed it (else the last one) and show its body.
                let next = remaining[min(position, remaining.count - 1)]
                openSummary = next
                openMessage = conversationBodies[next.id]
                if next.folder == currentFolder, selectedMessageIDs.isEmpty { selectedMessageIDs = [next.id] }
                if openMessage == nil { Task { await unfold(next) } } else { expandedMessages.insert(next.id) }
            }
        } else if let s = openSummary, ids.contains(s.id) || remaining.count < openConversation.count { // or just my Sent copies stay
            openSummary = nil
            openMessage = nil
            if let next, !isEditableDraft(next) {
                selectedMessageIDs = [next.id]
                Task { await open(next) }
            }
        }
        totalMessages = max(0, totalMessages - list.filter { $0.folder == currentFolder }.count)
    }

    /// Moves to the Trash (erases for good when already in the Trash). With an undo manager, ⌘Z moves them back.
    func delete(_ list: [MessageSummary], undo: UndoManager? = nil) async {
        guard let mail, !list.isEmpty else { return }
        let trash = folders.first { $0.specialUse == .trash }?.serverPath
        let undoable = list.filter { $0.folder != trash && $0.messageID != nil }
        removeLocally(list)
        // Undoable at once, also while the server is still moving them (⌘Z right after # waits for the move).
        let move = Task { try await mail.delete(list) }
        let batch = TrashBatch(messages: undoable, move: move)
        if !undoable.isEmpty {
            trashUndo.append(batch)
            if trashUndo.count > 20 { trashUndo.removeFirst() }
        }
        do {
            try await move.value
        } catch {
            trashUndo.removeAll { $0.id == batch.id } // nothing went to the Trash
            report(error)
            await loadMessages(reset: true)
            return
        }
        if let drafts = folders.first(where: { $0.specialUse == .drafts })?.serverPath, list.contains(where: { $0.folder == drafts }) {
            // A deleted draft's older copies (same Message-ID, hidden by the list) go too, or one would show in its
            // place; then Drafts' number follows. The copy in the Trash stays for undo.
            for id in Set(list.filter { $0.folder == drafts }.compactMap(\.messageID)) { try? await mail.deleteDraft(messageID: id, uid: nil) }
            try? await reloadFolders()
        }
        guard !undoable.isEmpty else { return }
        #if os(iOS)
        // iPhone/iPad: shake to undo (and ⌘Z on a keyboard) through the system's undo.
        undo?.registerUndo(withTarget: self) { model in Task { @MainActor in await model.undoLastTrash() } }
        undo?.setActionName(String(localized: "Move to Trash"))
        #else
        _ = undo
        #endif
    }

    /// One Move to Trash: its messages and the server move (undo waits for it).
    struct TrashBatch: Identifiable {
        let id = UUID()
        let messages: [MessageSummary]
        let move: Task<Void, Error>
    }

    /// Batches moved to the Trash, newest last; ⌘Z restores the newest.
    private(set) var trashUndo: [TrashBatch] = []
    var canUndoTrash: Bool { !trashUndo.isEmpty }

    func undoLastTrash() async {
        guard let last = trashUndo.popLast() else { return }
        guard (try? await last.move.value) != nil else { return } // the move failed: nothing is in the Trash
        await restoreFromTrash(last.messages)
    }

    /// Undo of a delete: the messages come back from the Trash to the folder they were in; the list and the
    /// folder numbers follow. Says so when some could not come back (emptied from the Trash meanwhile).
    func restoreFromTrash(_ list: [MessageSummary]) async {
        guard let service = mail else { return }
        do {
            let back = try await service.restoreFromTrash(list)
            if back < list.count { errorMessage = String(localized: "\(list.count - back) of the messages are no longer in the Trash and could not be restored.") }
        } catch { report(error) }
        guard service === mail else { return }
        if list.contains(where: { $0.folder == currentFolder }) || activeSearch != nil { await loadMessages(reset: true) }
        try? await reloadFolders()
    }

    #if os(macOS)
    /// A text (field or editor) has the keyboard in the front window: ⌘Z is its undo, not Mailr's.
    static var textHasKeyboard: Bool { (NSApp.keyWindow?.firstResponder as? NSTextView).map { $0.isEditable } ?? false }
    #endif

    func archive(_ list: [MessageSummary]) async { await removing(list) { try await $0.archive(list) } }

    func move(_ list: [MessageSummary], to folder: IMAPFolder) async {
        await removing(list) { try await $0.move(list, to: folder.serverPath) }
    }

    /// Moves mail to a folder of another account (`MailService.move(_:to:in:)`) on a short-lived connection to it, as `move` does.
    func move(_ list: [MessageSummary], to folder: IMAPFolder, in other: AccountSettings) async {
        guard let target = connection(account: other.id) else { return }
        await removing(list) { try await $0.move(list, to: folder.serverPath, in: target.mail) }
        if target.temporary { await target.mail.disconnect() }
    }

    /// Archive and Move: the mail leaves the list at once, then `op` runs on the server; afterwards the target folder's numbers
    /// follow (an unread mail moved into the Inbox counts there). A failure is reported and the list reloaded.
    private func removing(_ list: [MessageSummary], _ op: (MailService) async throws -> Void) async {
        guard let mail, !list.isEmpty else { return }
        removeLocally(list)
        do { try await op(mail) } catch { report(error); await loadMessages(reset: true); return }
        try? await reloadFolders()
    }

    func createFolder(_ name: String) async {
        guard !name.isEmpty else { return }
        await folderChange { try await $0.createFolder(name) }
    }

    func deleteFolder(_ f: IMAPFolder) async {
        if await folderChange({ try await $0.deleteFolder(f) }), currentFolder == f.serverPath { select(.folder("INBOX")) }
    }

    func renameFolder(_ f: IMAPFolder, to name: String) async {
        guard !name.isEmpty else { return }
        await folderChange { try await $0.renameFolder(f, to: name) }
    }

    /// A folder change on the server, then the new folder list; false (and reported) when either failed.
    @discardableResult
    private func folderChange(_ op: (MailService) async throws -> Void) async -> Bool {
        guard let mail else { return false }
        do { try await op(mail); try await reloadFolders() } catch { report(error); return false }
        return true
    }

    /// Reloads the folder list from the server (see applyFolders). A list that arrives after the shown account changed (a slow server, a
    /// calendar load in between) is dropped: it belongs to the account left and would replace the new account's folders.
    func reloadFolders() async throws {
        guard let service = mail else { return }
        let list = try await service.folders()
        guard service === mail else { return }
        applyFolders(list)
        await learnDraftsTotal()
    }

    /// New folder list: forgets the count adjustments of folders that are gone and updates the badge.
    func applyFolders(_ list: [IMAPFolder]) {
        folders = list
        let paths = Set(list.map(\.serverPath))
        countAdjust = countAdjust.filter { paths.contains($0.key) }
        updateBadge()
    }

    /// The Inbox's unread number as its list and the sidebar show it: the Dock, app and tab badge.
    var inboxUnread: Int { inboxFolder.map { shownCounts($0).unseen } ?? 0 }

    private func updateBadge(_ unread: Int? = nil) {
        let unread = unread ?? inboxUnread
        #if os(macOS)
        NSApp?.dockTile.badgeLabel = unread > 0 ? String(unread) : nil
        #else
        UNUserNotificationCenter.current().setBadgeCount(unread) { _ in }
        #endif
    }

    // MARK: Compose

    /// Opens the writer. `among`: messages a conversation window has loaded itself, searched first for a reply's original.
    func compose(_ kind: ComposeKind, among: [MessageSummary] = []) {
        guard let a = account else { return }
        switch kind {
        case .new:
            present(newDraft(a))
        case .to(let addr):
            var d = newDraft(a)
            d.to = addr.headerValue
            present(d)
        case .reply(let m), .replyAll(let m), .forward(let m):
            // Answer from the address the mail was sent to (alias), and keep all my addresses out of Reply All.
            let id = a.identity(forReplyTo: m)
            let kindOf: ReplyKind = if case .reply = kind { .reply } else if case .replyAll = kind { .replyAll } else { .forward }
            var d = ComposeDraft(m.draft(kindOf, me: id.address, myAddresses: a.myAddresses), signature: signature(for: id))
            d.from = id
            d.quotedHTML = m.htmlQuote(kindOf) // an HTML mail is quoted as HTML, not as its source
            d.quotedSource = d.quoted
            if kindOf != .forward { d.repliedTo = original(of: m, among: among).map { RepliedMessage(summary: $0, accountID: a.id) } }
            present(d)
        case .mailto(let url):
            var d = newDraft(a)
            let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            d.to = comps?.path.removingPercentEncoding ?? ""
            for item in comps?.queryItems ?? [] {
                switch item.name.lowercased() {
                case "subject": d.subject = item.value ?? ""
                case "body": d.body = (item.value ?? "") + d.body
                case "cc": d.cc = item.value ?? ""; d.showCcBcc = true
                case "bcc": d.bcc = item.value ?? ""; d.showCcBcc = true
                default: break
                }
            }
            present(d)
        case .draft(let s), .again(let s):
            let asDraft = if case .draft = kind { true } else { false }
            Task {
                do {
                    let m = try await completeMessage(s) // its attachments go into the writer too
                    present(Self.reopened(m, uid: s.uid, asDraft: asDraft, account: a, library: signatures))
                } catch { report(error) }
            }
        }
    }

    /// A saved draft (`asDraft`: it replaces that draft when saved or sent) or a sent mail to edit as a new one,
    /// back in the writer: recipients, my text apart from the quote, meeting, attachments, its sender and signature choice
    /// (a pick by hand with its text as put in, so a later swap finds the block).
    static func reopened(_ m: ParsedMessage, uid: UInt32, asDraft: Bool, account a: AccountSettings,
                         library: [Signature] = []) -> ComposeDraft {
        var d = ComposeDraft()
        d.to = ComposeDraft.headerList(m.to)
        d.cc = ComposeDraft.headerList(m.cc)
        d.bcc = ComposeDraft.headerList(m.bcc)
        d.subject = m.subject
        // My text and the quoted original apart again (the quote stays in the normal colour).
        let parts = QuoteSplit.split(m.plainText)
        d.body = parts.mine
        d.quoted = parts.quote
        d.meeting = DraftExtras.meeting(in: m.headers)
        d.signatureChoice = DraftExtras.signature(in: m.headers, library: library)
        if let c = d.signatureChoice { d.signatureText = library.first { c == .id($0.id) }?.text ?? "" }
        if let video = DraftExtras.video(in: m.headers) {
            d.videoURL = video
            d.body = JitsiRoom.stripDescriptionBlock(d.body) // the card shows the link again
        }
        d.attachments = m.attachments.map(\.outgoing)
        d.showCcBcc = !(m.cc.isEmpty && m.bcc.isEmpty)
        d.inReplyTo = m.inReplyTo
        d.references = m.references
        // From my address it was written or sent from (an alias too); an address that is none of the account's
        // identities (written in webmail as an alias) stays as it was, never silently replaced by the default.
        d.from = m.from.first.map { f in
            a.identities.first { $0.email.caseInsensitiveCompare(f.address) == .orderedSame } ?? SenderIdentity(name: f.name, email: f.address)
        } ?? a.defaultIdentity
        if asDraft {
            d.draftUID = uid
            d.messageID = m.messageID
        } // else a new message: new Message-ID, no draft to replace
        return d
    }

    /// A draft to edit in the writer: flagged \\Draft (Mailr, Apple Mail) or simply lying in the Drafts folder, as
    /// drafts from Outlook, webmail and other apps often carry no flag. Both open, save and send the same way.
    func isEditableDraft(_ s: MessageSummary) -> Bool {
        s.isDraft || folders.contains { $0.specialUse == .drafts && $0.serverPath == s.folder }
    }

    /// The loaded message `m` is (by Message-ID): in `among`, the open message or conversation, or the list. else nil.
    func original(of m: ParsedMessage, among: [MessageSummary] = []) -> MessageSummary? {
        guard let key = MessageID.key(m.messageID) else { return nil }
        return (among + [openSummary].compactMap { $0 } + openConversation + messages + companions).first { MessageID.key($0.messageID) == key }
    }

    /// A new mail from the default sender, with that address's signature.
    private func newDraft(_ a: AccountSettings) -> ComposeDraft {
        var d = ComposeDraft()
        d.from = a.defaultIdentity
        d.body = ComposeDraft.signatureBlock(signature(for: a.defaultIdentity, in: a))
        return d
    }

    /// The signature for an identity: its library default (its own, else that of its account `a`; default the shown one),
    /// or a text not moved into the library yet (its own, else the account's).
    func signature(for id: SenderIdentity, in a: AccountSettings? = nil) -> String {
        if let sid = SignatureLibrary.defaultID(for: id, in: a ?? account) { return signature(sid)?.text ?? "" }
        return id.signature.isEmpty ? ((a ?? account)?.signature ?? "") : id.signature
    }

    func signature(_ id: String?) -> Signature? { signatures.first { $0.id == id } }

    /// The old per-account and per-address texts become library entries and defaults (once; see `SignatureLibrary.migrate`).
    func migrateSignatures() {
        guard let m = SignatureLibrary.migrate(accounts, library: signatures, label: { label(of: $0) }) else { return }
        signatures = m.library
        accounts = m.accounts
        if let a = account { account = accounts.first { $0.id == a.id } ?? a }
        Self.store(accounts, Self.accountsKey) // the shown account stays as stored
    }

    var identities: [SenderIdentity] { account?.identities ?? [] }

    /// Every stored account, the shown one in its latest state (the From menu's groups, in the switcher's order).
    var senderAccounts: [AccountSettings] {
        guard let account else { return accounts }
        guard accounts.contains(where: { $0.id == account.id }) else { return [account] + accounts }
        return accounts.map { $0.id == account.id ? account : $0 }
    }

    /// The account a mail is sent and saved through: its From's (`accountID`), else the shown one; nil if removed here.
    func sendingAccount(_ d: ComposeDraft) -> AccountSettings? {
        guard let id = d.accountID else { return account }
        return senderAccounts.first { $0.id == id }
    }

    func isMine(_ address: String) -> Bool { account?.isMine(address) ?? false }
    /// Organised by me: by an address of the event's account (whose calendar keeps it).
    func isMine(_ event: CalendarEvent) -> Bool { owner(event.accountID).map { event.isOrganized(byAnyOf: $0.myAddresses) } ?? true }

    /// My answer to an event, whichever of my addresses was invited (the addresses of the event's account).
    func myStatus(in event: CalendarEvent) -> ParticipationStatus? {
        let me = owner(event.accountID)
        return event.attendees.first { me?.isMine($0.email) ?? false }?.status
    }

    /// Why the draft can't be sent (no or bad recipients), checked before it goes into the send delay.
    func sendProblem(_ draft: ComposeDraft) -> String? {
        if let problem = otherAccountProblem(draft) { return problem }
        guard let a = sendingAccount(draft) else { return nil }
        let msg = draft.message(from: a.address)
        if draft.meeting != nil, (msg.to + msg.cc).isEmpty { return String(localized: "Add the people you are inviting under To or Cc.") }
        if msg.envelopeRecipients.isEmpty { return String(localized: "Add at least one recipient.") }
        if let bad = (msg.to + msg.cc + msg.bcc).first(where: { !$0.isValid }) { return String(localized: "Invalid address: \(bad.address)") }
        return nil
    }

    // MARK: Send delay

    /// Seconds a sent mail waits before it goes out (Settings → Reading and Writing; 0 = at once).
    var sendDelay: Int = UserDefaults.standard.object(forKey: "sendDelay") as? Int ?? 10 {
        didSet { UserDefaults.standard.set(sendDelay, forKey: "sendDelay") }
    }
    struct PendingSend: Identifiable {
        let id = UUID(); let draft: ComposeDraft; let due: Date
        /// Whole seconds until it goes out, as the countdown shows them.
        func secondsLeft(at now: Date) -> Int { max(0, Int(due.timeIntervalSince(now).rounded(.up))) }
    }
    /// Mails waiting to go out (send delay, Send Later) that answer a message of this conversation: shown in it with a clock.
    func queuedSends(for t: MessageThread) -> [PendingSend] {
        guard !pendingSends.isEmpty else { return [] }
        let ids = Set(t.messages.compactMap(\.threadKey))
        return pendingSends.filter { p in ([p.draft.inReplyTo].compactMap { $0 } + p.draft.references).contains { MessageID.key($0).map(ids.contains) ?? false } }
    }

    /// Mails waiting for their send delay, oldest first (`PendingSendBar`: one row each with Stop send).
    private(set) var pendingSends: [PendingSend] = []
    @ObservationIgnored private var sendTasks: [UUID: Task<Void, Never>] = [:]

    /// The crash copies of sent mails until they are out (the editor's journal; tests use their own).
    @ObservationIgnored var journal = DraftJournal.standard

    /// Send: goes out after `sendDelay` seconds unless stopped. Its crash copy stays until then, so a mail still waiting when Mailr quits
    /// reopens at the next launch. `at`: Send Later (always journalled); the wait's clock runs on while the Mac sleeps.
    func queueSend(_ draft: ComposeDraft, at: Date? = nil) {
        var draft = draft
        draft.sendAt = at
        if autoSave || at != nil { journal.save(draft) }
        let p = PendingSend(draft: draft, due: at ?? Date().addingTimeInterval(Double(sendDelay)))
        let wait = p.due.timeIntervalSinceNow
        if wait > 0 { pendingSends.append(p) } // no delay: goes out at once, no Stop send row
        sendTasks[p.id] = Task { [weak self] in
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            guard !Task.isCancelled, let self else { return }
            self.pendingSends.removeAll { $0.id == p.id }
            self.sendTasks[p.id] = nil
            await self.deliver(draft)
        }
    }

    /// Sends a mail whose delay is over; once it is out its crash copy goes. A failed send is reported and the mail kept.
    func deliver(_ draft: ComposeDraft) async { if await send(draft) { journal.remove(draft.id) } else { await keepUnsent(draft) } }

    /// Stop send: the mail does not go out and is kept in Drafts to edit later.
    func stopSend(_ id: UUID) async {
        sendTasks.removeValue(forKey: id)?.cancel()
        guard let i = pendingSends.firstIndex(where: { $0.id == id }) else { return }
        await keepUnsent(pendingSends.remove(at: i).draft)
        if currentFolderInfo?.specialUse == .drafts { await loadMessages(reset: true) }
        try? await reloadFolders()
    }

    /// A mail that did not go out goes into Drafts (then its crash copy goes); failing that, back into the writer (after the open one).
    private func keepUnsent(_ draft: ComposeDraft) async {
        if await storeDraft(draft) != nil {
            journal.remove(draft.id)
        } else if composeDraft == nil { present(draft) } else { recovered.append(draft) }
    }

    /// Sends a mail now; a problem goes to `errorMessage`.
    func send(_ draft: ComposeDraft) async -> Bool {
        func fail(_ text: String) -> Bool { errorTitle = String(localized: "Mail not sent"); errorMessage = text; return false }
        let notConnected = String(localized: "The mail could not be sent because its account is not connected.")
        if let problem = sendProblem(draft) { return fail(problem) }
        guard let a = sendingAccount(draft) else { return fail(notConnected) }
        var msg = draft.message(from: a.address)
        if let meeting = draft.meeting {
            // The event goes into my calendar first (no separate invitation mails); this mail is the invitation.
            guard let cal = calendarService, hasCalendar else {
                return fail(String(localized: "This account has no calendar, so the meeting can't be saved."))
            }
            var event = meeting.event(organizer: msg.from, attendees: msg.to + msg.cc, fallbackTitle: draft.subject.isEmpty ? String(localized: "Meeting") : draft.subject)
            if let earlier = savedMeetings[meeting.uid] {
                // Saved by an earlier Send that then failed: update that event instead of creating it twice.
                event.objectURL = earlier.objectURL
                event.etag = earlier.etag
                event.calendarURL = earlier.calendarURL
                event.sequence = earlier.sequence
            }
            do {
                let saved = try await cal.save(event, notify: false)
                savedMeetings[meeting.uid] = saved
                msg = msg.invitation(for: saved)
                loadedRange = nil
            } catch {
                return fail(String(localized: "The meeting could not be saved in your calendar, so the mail was not sent.") + "\n\n" + error.userText)
            }
        }
        // Through the account of the From address: its SMTP server, its Sent, the draft removed from its Drafts.
        guard let c = connection(account: draft.accountID) else { return fail(notConnected) }
        do {
            let copyProblem = try await c.mail.send(msg, replacingDraft: draft.draftUID)
            if let copyProblem {
                // The mail is out (no failed send, no second try); only its copy in Sent is missing.
                errorMessage = String(localized: "Sent, but the copy could not be saved in Sent: \(copyProblem.userText)")
            }
            if let original = draft.repliedTo { await markAnswered(original, sentThrough: c) }
            if c.temporary { await c.mail.disconnect() }
            companionsSentTotal = nil // the copy in Sent joins its conversation at the next list load
            if let meeting = draft.meeting { savedMeetings[meeting.uid] = nil }
            contacts.add(msg.to + msg.cc + msg.bcc)
            if !c.temporary { draftsChanged(sent: true) } // its draft left Drafts, its copy joined Sent
            return true
        } catch {
            if c.temporary { await c.mail.disconnect() }
            guard SignInError.isAuthFailure(error) else { return fail(error.userText) }
            guard c.temporary else { loginRejected(); return fail(error.userText) }
            // Not the shown account: no password prompt here; switching to it asks for the new one.
            return fail(String(localized: "\(label(of: a)) rejected the password, so the mail was not sent. Switch to that account to enter the current password."))
        }
    }

    /// The mail is sent and saved through the shown account (its From address is one of the shown account's, or none).
    func belongsToShownAccount(_ d: ComposeDraft) -> Bool { d.accountID == nil || d.accountID == account?.id }

    /// Why a mail from another account's address can't go out: that account is gone, its password is missing on
    /// this device, or the mail carries a meeting (only the shown account's calendar can keep it).
    func otherAccountProblem(_ d: ComposeDraft) -> String? {
        guard !belongsToShownAccount(d) else { return nil }
        guard let a = sendingAccount(d) else {
            return String(localized: "The account this mail was written in is no longer on this device. Choose another address under From.")
        }
        if Keychain.password(for: a.id) == nil {
            return String(localized: "The password for \(a.email) is missing on this device. Remove the account and add it again.")
        }
        if d.meeting != nil {
            return String(localized: "Invitations go out from the shown account, whose calendar keeps the meeting. Choose one of its addresses under From.")
        }
        return nil
    }

    /// The account has a calendar server (CalDAV), so meetings can be added to mails.
    var hasCalendar: Bool { !(account?.caldavURL.isEmpty ?? true) }

    /// Discard in the writer: the draft's copies in Drafts go too (autosave may have stored some).
    func discardDraft(_ d: ComposeDraft) async {
        guard let c = connection(account: d.accountID) else { return }
        do {
            try await c.mail.deleteDraft(messageID: d.message(from: c.account.address).messageID, uid: d.draftUID)
        } catch { if !c.temporary { report(error) } }
        if c.temporary { await c.mail.disconnect() } else { draftsChanged() }
    }

    /// Drafts changed through this app (a draft sent, discarded or saved for the first time): its number follows, and its list when open
    /// (which relearns the number from the same page); after a send (`sent`) also Sent's list when open, as no push watches Sent (a mail
    /// sent after its delay showed there only when Sent was reopened). In the background: sending or closing the writer doesn't wait.
    private func draftsChanged(sent: Bool = false) {
        Task {
            let use = currentFolderInfo?.specialUse
            if use == .drafts || (sent && use == .sent), !isSearchActive, !unreadOnly {
                await loadMessages(reset: true)
            } else { try? await reloadFolders() }
        }
    }

    /// The one connection a mail is sent, saved or discarded through (`id`: its account; nil = the shown one): the shown account's own; for
    /// a mail from another account's address a short-lived one to that account (`temporary`: disconnected after use), so it goes out
    /// through that account's server and lands in its own Sent and Drafts. nil without the account or its password.
    private func connection(account id: UUID?) -> (mail: MailService, account: AccountSettings, temporary: Bool)? {
        if id == nil || id == account?.id {
            guard let mail, let account else { return nil }
            return (mail, account, false)
        }
        guard let a = senderAccounts.first(where: { $0.id == id }), let pw = Keychain.password(for: a.id) else { return nil }
        return (MailService(account: a, password: pw), a, true)
    }

    /// After a reply went out its original is marked answered in its own account (on the reply's connection if same account).
    private func markAnswered(_ original: RepliedMessage, sentThrough c: (mail: MailService, account: AccountSettings, temporary: Bool)) async {
        if original.accountID == account?.id { setLocalFlag("\\Answered", on: true, ids: [original.summary.id]) }
        let same = c.account.id == original.accountID
        guard let o = same ? Optional(c) : connection(account: original.accountID) else { return }
        try? await o.mail.setFlag("\\Answered", on: true, for: [original.summary])
        if o.temporary, !same { await o.mail.disconnect() }
    }

    /// Saves to Drafts; returns the draft with its new UID.
    func saveDraft(_ draft: ComposeDraft) async -> ComposeDraft { await storeDraft(draft) ?? draft }

    /// Saves to Drafts: the draft with its new UID, nil when it could not be saved (empty, no connection, server error).
    private func storeDraft(_ draft: ComposeDraft) async -> ComposeDraft? {
        guard !draft.isEmpty, let c = connection(account: draft.accountID) else { return nil }
        var d = draft
        var saved = true
        do {
            var m = d.message(from: c.account.address)
            // So the draft reopens from Drafts with its meeting, video link and signature choice (not on sent mail).
            m.extraHeaders = DraftExtras.headers(meeting: d.meeting, video: d.videoURL, signature: d.signatureChoice)
            d.draftUID = try await c.mail.saveDraft(m, replacing: d.draftUID)
        } catch {
            saved = false // autosave failures are not worth an alert; the user can still send
        }
        if c.temporary { await c.mail.disconnect() } else if saved, draft.draftUID == nil { draftsChanged() } // a new draft; a later save replaces its copy
        return saved ? d : nil
    }

    // MARK: Calendars and contacts of all accounts

    /// Calendar and contacts services of an account that is not shown: made when first needed (from its Keychain
    /// password), kept until the account is removed, its settings change or it is shown (then it uses the shown ones).
    private struct DAVServices {
        let settings: AccountSettings
        let calendar: CalendarService
        let contacts: ContactsService
    }
    @ObservationIgnored private var otherDAV: [UUID: DAVServices] = [:]
    /// Changes whenever the shown account's state is reset: a calendar or contacts load started before is dropped.
    @ObservationIgnored private var calendarGeneration = 0

    /// Accounts with a calendar server (CalDAV address), in stored order: their calendars and contacts are merged.
    var calendarAccounts: [AccountSettings] { accounts.filter { !$0.caldavURL.isEmpty } }

    /// Several accounts have a calendar: records show their account; Calendar and Contacts filter by it. With one, all looks as always.
    var showsAccountTags: Bool { calendarAccounts.count > 1 }

    /// Some account has a calendar server, so there are contacts to show.
    var hasContacts: Bool { hasCalendar || !calendarAccounts.isEmpty }

    /// The accounts switched off in the calendar (none with a single calendar account: nothing can stay hidden).
    var hiddenAccountsInCalendar: Set<UUID> { showsAccountTags ? hiddenCalendarAccounts : [] }

    /// Shows or hides all calendars of an account (its switch in the sidebar).
    func setCalendarAccount(_ id: UUID, shown: Bool) {
        if shown { hiddenCalendarAccounts.remove(id) } else { hiddenCalendarAccounts.insert(id) }
    }

    nonisolated static func storedIDs(_ key: String) -> Set<UUID> {
        Set((UserDefaults.standard.stringArray(forKey: key) ?? []).compactMap(UUID.init(uuidString:)))
    }

    /// The account of a calendar record or contact; for untagged ones (mail invitations, samples) or gone accounts, the shown one.
    func owner(_ id: UUID?) -> AccountSettings? { id.flatMap { id in accounts.first { $0.id == id } } ?? account }

    /// The account a record shows (its label and colour); nil with a single calendar account or for untagged records.
    func accountTag(_ id: UUID?) -> (label: String, color: Color)? {
        guard showsAccountTags, let id, let a = accounts.first(where: { $0.id == id }) else { return nil }
        return (label(of: a), color(of: a))
    }

    /// The calendar service a record of account `id` is written through: the shown account's own (also for untagged
    /// records, e.g. an invitation in a mail of the shown account), another account's made when first needed.
    func accountCalendar(_ id: UUID?) -> CalendarService? {
        guard let id, id != account?.id else { return calendarService }
        return otherServices(id)?.calendar
    }

    private func otherServices(_ id: UUID) -> DAVServices? {
        guard let a = accounts.first(where: { $0.id == id }), !a.caldavURL.isEmpty else { otherDAV[id] = nil; return nil }
        if let s = otherDAV[id], s.settings == a { return s }
        guard let pw = Keychain.password(for: id) else { return nil }
        // Its own mail service only sends invitations, updates and replies (SMTP, connected per mail); no IMAP.
        let s = DAVServices(settings: a, calendar: CalendarService(account: a, password: pw, mail: MailService(account: a, password: pw)),
                            contacts: ContactsService(account: a, password: pw))
        otherDAV[id] = s
        return s
    }

    /// Every calendar account with the services its calendar and contacts load through (the shown account's own).
    private func davSources() -> [(id: UUID, calendar: CalendarService, contacts: ContactsService)] {
        calendarAccounts.compactMap { a in
            if a.id == account?.id {
                guard let c = calendarService, let k = contactsService else { return nil }
                return (id: a.id, calendar: c, contacts: k)
            }
            return otherServices(a.id).map { (id: a.id, calendar: $0.calendar, contacts: $0.contacts) }
        }
    }

    /// Drops what belongs to a removed account: its services, calendars, events, tasks, contacts and filter entries.
    private func forgetCalendarAndContacts(of id: UUID) {
        otherDAV[id] = nil
        hiddenCalendarAccounts.remove(id)
        if contactsAccountFilter == id { contactsAccountFilter = nil }
        calendarErrors[id] = nil
        contactsErrors[id] = nil
        let hadEvents = events.contains { $0.accountID == id }
        calendars.removeAll { $0.accountID == id }
        events.removeAll { $0.accountID == id }
        tasks.removeAll { $0.accountID == id }
        if selectedEvent?.accountID == id { selectedEvent = nil }
        if selectedTask?.accountID == id { selectedTask = nil }
        if addressBookContacts.contains(where: { $0.accountID == id }) { setAddressBook(addressBookContacts.filter { $0.accountID != id }) }
        if hadEvents { Task { await ReminderScheduler.schedule(visibleEvents) } }
    }

    // MARK: Invites

    /// Answers an invitation: through the calendar of the event's account (an invitation in a mail: the shown one).
    func respond(to invite: CalendarEvent, status: ParticipationStatus) async {
        if await withCalendar(invite.accountID, { try await $0.respond(to: invite, status: status) }) { loadedRange = nil }
    }

    /// A change through the calendar of account `id` (`accountCalendar`); false when it has none or the change failed (reported).
    private func withCalendar(_ id: UUID?, _ op: (CalendarService) async throws -> Void) async -> Bool {
        guard let cal = accountCalendar(id) else { return false }
        do { try await op(cal); return true } catch { report(error); return false }
    }

    // MARK: Calendar

    func range(for date: Date, mode: CalendarMode) -> (Date, Date) {
        var cal = Calendar.current
        cal.firstWeekday = 2
        switch mode {
        case .day, .agenda:
            let s = cal.startOfDay(for: date)
            return (s, cal.date(byAdding: .day, value: mode == .agenda ? CalendarMode.agendaDays : 1, to: s)!)
        case .week:
            let s = cal.dateInterval(of: .weekOfYear, for: date)!.start
            return (s, cal.date(byAdding: .day, value: 7, to: s)!)
        case .month:
            let s = cal.dateInterval(of: .weekOfYear, for: cal.dateInterval(of: .month, for: date)!.start)!.start
            return (s, cal.date(byAdding: .day, value: 42, to: s)!)
        case .year:
            let y = cal.dateInterval(of: .year, for: date)!
            return (y.start, y.end)
        }
    }

    /// Loads the calendars, events and tasks of every calendar account at once and merges them (each tagged with its
    /// account). An account that fails keeps what it had and its error is noted (`calendarErrors`); the others load.
    func loadEvents(force: Bool) async {
        var available: [(id: UUID, calendar: CalendarService)] = []
        for s in davSources() where await s.calendar.isAvailable { available.append((id: s.id, calendar: s.calendar)) }
        guard !available.isEmpty else { return }
        // Load a wider window than visible so paging feels instant.
        let panel = !compactLayout && calendarMode.hasAgendaPanel ? range(for: agendaPanelStart, mode: .agenda) : nil
        let (vs, ve) = CalendarMode.loadSpan(range(for: calendarDate, mode: calendarMode), panel: panel)
        if !force, let r = loadedRange, r.0 <= vs, r.1 >= ve { return }
        let from = Calendar.current.date(byAdding: .day, value: -21, to: vs)!
        let to = Calendar.current.date(byAdding: .day, value: 42, to: ve)!
        let generation = calendarGeneration
        // An account's calendar list is fetched again when forced or not known yet.
        let jobs = available.map { s in (s.id, s.calendar, force || !calendars.contains { $0.accountID == s.id }) }
        let loaded = (try? await jobs.concurrentFlatMap { job in // never throws: an account's error is in its load
            [await AccountCalendarLoad.fetch(job.0, job.1, calendars: job.2, from: from, to: to)]
        }) ?? []
        guard generation == calendarGeneration else { return } // the shown account changed meanwhile
        var freshCalendars: [UUID: [CalDAVCalendar]] = [:]
        var freshEvents: [UUID: [CalendarEvent]] = [:]
        var freshTasks: [UUID: [CalendarTask]] = [:]
        var failure: Error?
        for r in loaded {
            calendarErrors[r.account] = r.error?.userText
            failure = r.error ?? failure
            guard r.error == nil else { continue }
            if let c = r.calendars { freshCalendars[r.account] = c }
            freshEvents[r.account] = r.events
            if let t = r.tasks { freshTasks[r.account] = t } // tasks are extra: a server that can't list them keeps the events
        }
        let order = calendarAccounts.map(\.id)
        calendarErrors = calendarErrors.filter { order.contains($0.key) }
        calendars = AccountScope.merge(calendars, fresh: freshCalendars, accounts: order)
        events = AccountScope.mergeEvents(events, fresh: freshEvents, accounts: order)
        tasks = AccountScope.mergeTasks(tasks, fresh: freshTasks, accounts: order)
        if let t = selectedTask { selectedTask = tasks.first { $0.id == t.id } }
        if failure == nil { loadedRange = (from, to) } // else paging tries again
        // One calendar account: its error shows as it always did; with several, quietly at the account (sidebar).
        if available.count == 1, let failure { report(failure) }
        await ReminderScheduler.schedule(visibleEvents)
    }

    /// d / w / c / a / y in the calendar (not while typing): day, week, month, agenda or year view.
    func showCalendar(_ mode: CalendarMode) {
        guard calendarMode != mode else { return }
        calendarMode = mode
        Task { await loadEvents(force: false) }
    }

    /// A section key: C the calendar in Month view (also in the calendar), M mail (the folder shown last, else the
    /// Inbox; any folder stands for it), N contacts. Already there: only the calendar changes, to Month.
    func showSection(_ item: SidebarItem) {
        switch item {
        case .calendar where sidebarSelection == .calendar: showCalendar(.month)
        case .calendar:
            calendarMode = .month
            select(.calendar)
        case .folder:
            guard currentFolder == nil else { return }
            select(.folder(folders.contains { $0.serverPath == lastMailFolder } ? lastMailFolder : "INBOX"))
        case .contacts: if hasContacts && sidebarSelection != .contacts { select(.contacts) }
        }
    }

    /// ‹ › by one day, week, month, year or agenda window (`mode`: that mode's step, e.g. the iPhone's own agenda).
    func moveCalendar(by step: Int, in mode: CalendarMode? = nil) {
        let mode = mode ?? calendarMode
        let comp: Calendar.Component = switch mode {
        case .day, .agenda: .day
        case .week: .weekOfYear
        case .month: .month
        case .year: .year
        }
        let amount = mode == .agenda ? step * CalendarMode.agendaDays : step
        calendarDate = Calendar.current.date(byAdding: comp, value: amount, to: calendarDate) ?? calendarDate
        Task { await loadEvents(force: false) }
    }

    /// The header's toggle (and Esc or a click beside the overlay): hides the column, closing what is open, else shows
    /// the agenda, docked in a wide window (kept so) or over the calendar in a narrow one.
    func toggleSidePanel() {
        let show = sidePanel == .hidden
        if !show {
            selectedEvent = nil
            selectedTask = nil
        }
        if calendarWide { agendaDocked = show } else { agendaOverlay = show }
    }

    /// Pages the agenda panel: an agenda window earlier (-1) or later (1), or back to today (0); loads what it shows.
    func pageAgendaPanel(by step: Int) {
        let page = Calendar.current.date(byAdding: .day, value: step * CalendarMode.agendaDays, to: agendaPanelStart)
        agendaPanelStart = step == 0 ? Date() : page ?? agendaPanelStart
        Task { await loadEvents(force: false) }
    }

    /// From `date` (else the next half hour) until `end` (else an hour later); `allDay`: whole days, `end` the day after.
    func newEvent(at date: Date?, until end: Date? = nil, allDay: Bool = false) {
        guard let a = account else { return }
        sidebarSelection = .calendar
        let start = date ?? Self.nextHalfHour()
        var e = CalendarEvent(summary: "", start: start, end: end ?? start.addingTimeInterval(3600), isAllDay: allDay, timeZoneID: allDay ? nil : TimeZone.current.identifier)
        placeInDefaultCalendar(&e)
        e.organizer = owner(e.accountID)?.address ?? a.address
        editingEvent = e
    }

    /// Where a new event goes: the shown account's first writable calendar; when the shown account has no calendar
    /// server, the first writable calendar of another account. Sets the calendar and the account.
    func placeInDefaultCalendar(_ e: inout CalendarEvent) {
        let writable = calendars.filter { !$0.isReadOnly }
        let shown = account?.id
        let c = writable.first(where: { $0.accountID == nil || $0.accountID == shown }) ?? (hasCalendar ? nil : writable.first)
        e.calendarURL = c?.url // none: the account's default calendar, once saved
        e.accountID = c.map(\.accountID) ?? shown // nil for untagged (sample) calendars: the shown account
    }

    /// The next :00 or :30 (a new event's or meeting's start).
    static func nextHalfHour() -> Date { SnoozeFormat.nextHalfHour(after: Date(), lead: 0) }

    /// Saves an event in its account's calendar (invitations go out from that account). When the event is saved but
    /// mails to attendees fail, it shows as saved and `unsentNotices` offers to send just those again.
    func save(event: CalendarEvent, notify: Bool) async -> Bool {
        guard await withCalendar(event.accountID, { cal in
            try await keepingUnsent(event.accountID) { _ = try await cal.save(event, notify: notify) }
            contacts.add(event.attendees.map { EmailAddress(name: $0.name, address: $0.email) })
        }) else { return false }
        selectedEvent = nil
        await loadEvents(force: true)
        return true
    }

    /// Mails to attendees that failed after their calendar change was saved (account, what is still to send).
    var unsentNotices: (account: UUID?, failure: CalendarService.NoticesNotSent)?

    /// Runs a calendar change; mails that fail after it was saved go to `unsentNotices` instead of failing the change.
    private func keepingUnsent(_ account: UUID?, _ op: () async throws -> Void) async throws {
        do { try await op() } catch let e as CalendarService.NoticesNotSent { unsentNotices = (account, e) }
    }

    /// "Send again" on the unsent mails: only those go out.
    func sendUnsentNotices() async {
        guard let u = unsentNotices.take() else { return }
        _ = await withCalendar(u.account) { cal in
            try await keepingUnsent(u.account) { try await cal.send(u.failure.unsent, about: u.failure.summary) }
        }
    }

    /// Add to Calendar: an event sent with no answer expected (webinar, published .ics) goes into my calendar as is; no one is told.
    func addToCalendar(_ event: CalendarEvent) async -> Bool {
        var e = event
        e.objectURL = nil
        e.etag = nil
        return await save(event: e, notify: false)
    }

    /// The event is in a loaded calendar already (same UID).
    func isInCalendar(_ event: CalendarEvent) -> Bool { events.contains { $0.uid == event.uid } }

    func delete(event: CalendarEvent) async {
        guard await withCalendar(event.accountID, { cal in try await keepingUnsent(event.accountID) { try await cal.delete(event) } }) else { return }
        selectedEvent = nil
        events.removeAll { $0.uid == event.uid && $0.accountID == event.accountID }
        await loadEvents(force: true)
    }

    // MARK: Follow-up tasks

    /// Tasks (VTODO) loaded with the events: all open ones plus done ones due in range. Mail follow-ups: "Follow up…" in its menu.
    private(set) var tasks: [CalendarTask] = []
    /// The task whose details show (aside on desktop, sheet on iPhone); never with an event (each clears the other).
    var selectedTask: CalendarTask? { didSet { if selectedTask != nil { selectedEvent = nil } } }
    /// "Follow up…" chosen from a message menu; RootView asks for the date.
    var followUpRequest: FollowUpRequest?

    /// Tasks of the calendars shown (hiding a calendar or an account hides its tasks too).
    var visibleTasks: [CalendarTask] {
        AccountScope.shown(tasks.filter { !hiddenCalendars.contains($0.calendarKey) }, hiding: hiddenAccountsInCalendar)
    }

    /// "Follow up…" from a menu: asks for the date (suggesting the one the mail mentions when its text is known).
    func requestFollowUp(_ s: MessageSummary, parsed: ParsedMessage?) {
        followUpRequest = FollowUpRequest(summary: s, parsed: parsed, suggestion: parsed.flatMap { dateMentions(for: s, parsed: $0).first })
    }

    /// The prefilled title of a follow-up task.
    nonisolated static func followUpTitle(_ s: MessageSummary) -> String {
        String(localized: "Follow up: \(MessageBody.displaySubject(s.subject))")
    }

    /// Adds a task to follow up on a mail, due on a day (`allDay`) or at a time, to the calendar that holds tasks (of the shown account:
    /// the mail is in it). Returns false (with the error shown) when it could not be saved.
    @discardableResult
    func addFollowUp(for summary: MessageSummary, parsed: ParsedMessage?, title: String = "", due: Date, allDay: Bool, note: String) async -> Bool {
        guard let cal = calendarService, hasCalendar else { return false }
        var message = summary
        if message.messageID == nil { message.messageID = parsed?.messageID }
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let task = CalendarTask.followUp(on: message, title: name.isEmpty ? Self.followUpTitle(summary) : name,
                                         due: allDay ? Calendar.current.startOfDay(for: due) : due, allDay: allDay,
                                         note: note.trimmingCharacters(in: .whitespacesAndNewlines))
        do {
            guard try await cal.taskCalendar() != nil else {
                errorMessage = String(localized: "This account's calendar can't hold tasks, so the follow-up was not saved.")
                return false
            }
            let saved = try await cal.addTask(task)
            guard cal === calendarService else { return false }
            tasks.append(saved)
            tasks.sort { $0.due < $1.due }
            return true
        } catch {
            report(error)
            return false
        }
    }

    /// Marks a task done, or not done again.
    func toggleDone(_ task: CalendarTask) async {
        guard let cal = accountCalendar(task.accountID) else { return }
        do {
            let updated = try await cal.setDone(task, !task.isDone)
            // Not found when the shown account changed meanwhile (the lists were reset).
            if let i = tasks.firstIndex(where: { $0.id == updated.id }) { tasks[i] = updated }
            if selectedTask?.id == updated.id { selectedTask = updated }
        } catch {
            report(error)
            await loadEvents(force: true) // changed elsewhere (ETag): show what the server has now
        }
    }

    func deleteTask(_ task: CalendarTask) async {
        guard await withCalendar(task.accountID, { try await $0.deleteTask(task) }) else { return }
        tasks.removeAll { $0.id == task.id }
        if selectedTask?.id == task.id { selectedTask = nil }
    }

    /// Finds the mail a task follows up on, by its Message-ID in any folder. iOS shows it in the mail view
    /// (iPhone: the Mail tab); on the Mac the caller opens it in a conversation window. nil (with a message) when gone.
    func openTaskMail(_ task: CalendarTask) async -> MessageSummary? {
        guard let mail, let id = task.messageID else { return nil }
        // The mail is in the task's account; only the shown account's mail can be searched.
        if let other = task.accountID, other != account?.id, let a = accounts.first(where: { $0.id == other }) {
            errorMessage = String(localized: "This task belongs to \(label(of: a)). Switch to that account to open its mail.")
            return nil
        }
        do {
            guard let m = try await mail.message(withID: id) else {
                errorMessage = String(localized: "The mail of this task was not found. It may have been deleted.")
                return nil
            }
            #if os(iOS)
            selectedTask = nil
            select(.folder(m.folder))
            selectedMessageIDs = [m.id]
            phonePath = [m]
            await open(m)
            #endif
            return m
        } catch {
            report(error)
            return nil
        }
    }

    // MARK: Contacts (CardDAV: read all, add from a mail)

    /// Loads all contacts of all address books of every account with a DAV server, at once (once; `force` reloads), merged newest first,
    /// tagged with their account. A failing account keeps what it had and shows its error. Their addresses also feed suggestions.
    func loadContacts(force: Bool) async {
        if let running = contactsLoad { // one load at a time; this caller waits for it to finish
            await running.value
            return
        }
        let load = Task { await fetchContacts(force: force) }
        contactsLoad = load
        await load.value
        if contactsLoad == load { contactsLoad = nil }
    }

    private func fetchContacts(force: Bool) async {
        var sources: [(id: UUID, service: ContactsService)] = []
        for s in davSources() where await s.contacts.isAvailable { sources.append((id: s.id, service: s.contacts)) }
        guard !sources.isEmpty else { return }
        if contactsLoaded && !force { return }
        isLoadingContacts = true
        defer { isLoadingContacts = false }
        let generation = calendarGeneration
        let loaded: [(UUID, Result<[Contact], Error>)] = (try? await sources.concurrentFlatMap { s in
            do { return [(s.id, .success(try await s.service.contacts()))] } catch { return [(s.id, .failure(error))] }
        }) ?? []
        guard generation == calendarGeneration else { return } // the shown account changed meanwhile
        var fresh: [UUID: [Contact]] = [:]
        for (id, result) in loaded {
            do {
                fresh[id] = try result.get()
                contactsErrors[id] = nil
            } catch { contactsErrors[id] = error.userText }
        }
        let order = calendarAccounts.map(\.id)
        contactsErrors = contactsErrors.filter { order.contains($0.key) }
        guard !fresh.isEmpty else { return } // nothing loaded: the list stays, the error shows
        setAddressBook(AccountScope.mergeContacts(addressBookContacts, fresh: fresh, accounts: order))
        contactsLoaded = true
    }

    /// The one way the address book changes: its email set, the writer's suggestions and the selection follow.
    private func setAddressBook(_ list: [Contact]) {
        addressBookContacts = list
        addressBookEmails = Set(list.flatMap { $0.emails.map { $0.value.lowercased() } })
        contacts.setDirectory(list.flatMap(\.emailAddresses))
        if let key = selectedContactID, !list.contains(where: { $0.key == key }) { selectedContactID = nil }
    }

    /// Why contacts could not be loaded (shown in the contacts pane); with several accounts, one line per account.
    var contactsError: String? {
        guard !contactsErrors.isEmpty else { return nil }
        guard showsAccountTags else { return contactsErrors.values.first }
        let lines = calendarAccounts.compactMap { a in contactsErrors[a.id].map { "\(label(of: a)): \($0)" } }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    /// Whether the address is already in an address book on the server, of any account (case ignored).
    func isInAddressBook(_ address: String) -> Bool { addressBookEmails.contains(address.lowercased()) }

    /// Adds a mail address as a new contact on the server (CardDAV), in the shown account's address book; it shows in Contacts at once.
    func addToAddressBook(_ address: EmailAddress) async {
        guard let service = contactsService else { return }
        await loadContacts(force: false) // also waits for a running load, so the check below sees its result
        guard !isInAddressBook(address.address) else { return }
        do {
            let c = try await service.add(address)
            await contactsLoad?.value // a load started meanwhile may not have the new card: merged after it
            guard service === contactsService, !addressBookContacts.contains(where: { $0.key == c.key }) else { return }
            setAddressBook(Contact.sortedByNewest(addressBookContacts + [c]))
        } catch { report(error) }
    }

    /// The account Contacts is filtered to; nil for all of them (also when that account is gone or the only one).
    var shownContactsAccount: UUID? {
        guard showsAccountTags, let id = contactsAccountFilter, calendarAccounts.contains(where: { $0.id == id }) else { return nil }
        return id
    }

    /// Contacts of the account filter matching the search (name, organisation, emails, phones, account label; case/accents ignored).
    var filteredContacts: [Contact] {
        let list = AccountScope.only(addressBookContacts, account: shownContactsAccount)
        let q = contactSearch.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return list }
        return list.filter { $0.matches(q, alsoIn: accountTag($0.accountID).map { [$0.label] } ?? []) }
    }

    /// The selected contact (`selectedContactID` holds its `key`, unique across accounts).
    var selectedContact: Contact? {
        selectedContactID.flatMap { key in addressBookContacts.first { $0.key == key } }
    }

    /// Contacts overview (#199): ≤ 5 contacts of the account filter in loaded mail (senders, recipients of mine), newest first, once.
    var recentlyInTouch: [RecentContact] {
        var byEmail: [String: Contact] = [:]
        for c in AccountScope.only(addressBookContacts, account: shownContactsAccount) {
            for e in c.emails where byEmail[e.value.lowercased()] == nil { byEmail[e.value.lowercased()] = c }
        }
        guard !byEmail.isEmpty else { return [] }
        let mine = account?.myAddresses ?? []
        var seen = Set<String>()
        var out: [RecentContact] = []
        for m in messages.sorted(by: { $0.date > $1.date }) where !m.isDraft {
            for a in m.from.contains(where: { mine.contains($0.address.lowercased()) }) ? m.to : m.from {
                guard let c = byEmail[a.address.lowercased()], seen.insert(c.key).inserted else { continue }
                let address = c.emailAddresses.first { $0.address.lowercased() == a.address.lowercased() } ?? a
                out.append(RecentContact(contact: c, address: address, message: m))
                if out.count == 5 { return out }
            }
        }
        return out
    }

    // MARK: Agenda (#195)

    /// The Agenda over the main window (⇧⌘A or the sidebar's Agenda; Esc or a click outside the list closes it).
    var agendaShown = false { didSet { if agendaShown && !oldValue { refreshAgenda() } } }
    /// Its lines: built when it opens, when a source changes (`agendaSignature`) and once a minute while it shows; never per redraw.
    private(set) var agenda: [AgendaItem] = []

    /// ⇧⌘A and the sidebar button; not on iPhone (no Agenda yet). Calendars not loaded since launch load once (meetings, tasks).
    func toggleAgenda() {
        guard !compactLayout else { return }
        agendaShown.toggle()
        if agendaShown, loadedRange == nil, !calendarAccounts.isEmpty || hasCalendar { Task { await loadEvents(force: false) } }
    }

    func refreshAgenda(now: Date = Date()) { agenda = AgendaBuilder.items(now: now, input: agendaInput()) }

    /// Changes when what the Agenda reads changes (lists, flags, events, tasks, sends, snoozes); read by the open Agenda only.
    var agendaSignature: [Int] {
        [messages.count, messages.reduce(0) { sum, m in sum &+ m.flags.count }, companions.count, events.count, tasks.count,
         tasks.reduce(0) { sum, t in sum + (t.isDone ? 1 : 0) }, pendingSends.count, snoozes.count, hiddenCalendars.count, account?.id.hashValue ?? 0]
    }

    /// "Tuesday 1 December · 09:50 · Slyy": the shown account's mail; with several accounts every calendar.
    func agendaSubtitle(now: Date) -> String {
        let day = now.formatted(.dateTime.weekday(.wide).day().month(.wide))
        let time = now.formatted(date: .omitted, time: .shortened)
        let name = account.map { label(of: $0) } ?? ""
        let scope = calendarAccounts.count > 1 ? String(localized: "all calendars · mail of \(name)") : name
        return [day, time, scope].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// What Mailr has loaded: the Inbox (shown, else its cached first page) and Sent (the companions, else cached),
    /// snoozes, the calendars switched on, their tasks, Send Later mails. No server is asked.
    private func agendaInput() -> AgendaInput {
        guard let a = account else { return AgendaInput() }
        let inboxShown = currentFolder == "INBOX" && !isSearchActive && !unreadOnly
        let cachedInbox = cache.summaries(folder: "INBOX", account: a.id) // snoozed mails too: their senders
        let inbox = inboxShown ? messages : listable(cachedInbox)
        var sent = companions
        if !inboxShown || sent.isEmpty, let path = folders.first(where: { $0.specialUse == .sent })?.serverPath {
            sent = listable(cache.summaries(folder: path, account: a.id))
        }
        var senders: [String: EmailAddress] = [:]
        for m in cachedInbox { if let f = m.from.first { senders[SnoozeStore.key(for: m)] = f } }
        let mine = senderAccounts.reduce(into: Set<String>()) { all, acc in all.formUnion(acc.myAddresses) }
        return AgendaInput(
            inbox: inbox, sent: sent,
            snoozes: snoozes.map { e in
                AgendaInput.Snooze(key: e.key, until: e.until, subject: e.subject, sender: e.sender, address: senders[e.key], folder: e.folder, uid: e.uid)
            },
            events: visibleEvents,
            tasks: visibleTasks,
            pending: pendingSends.compactMap { p in
                p.draft.sendAt == nil ? nil : AgendaInput.PendingSend(id: p.id, due: p.due, to: EmailAddress.parseList(p.draft.to), subject: p.draft.subject)
            },
            myAddresses: mine,
            contactEmails: contactsLoaded && !addressBookEmails.isEmpty ? addressBookEmails : nil,
            followUpPrefixes: Array(Set(["Follow up:", String(localized: "Follow up: \("")").trimmingCharacters(in: .whitespaces)]))
        )
    }

    /// A click on an Agenda line opens what it is about: a mail in the reader, an event or task in Calendar, a Send
    /// Later mail in the writer, an invitation with its Accept / Maybe / Decline card. The Agenda closes.
    func openAgendaItem(_ item: AgendaItem) async {
        agendaShown = false
        switch item.target {
        case .message(let s), .thread(let s):
            await showMessage(s)
        case .snoozed(let key, _, _):
            guard let e = snoozes.first(where: { $0.key == key }) else { return }
            await unsnooze(entry: e) // opened now: no longer snoozed
            await openFromNotification(folder: e.folder, uid: e.uid)
        case .event(let e):
            if item.action == .answerInvitation, let s = invitationMail(for: e) { await showMessage(s) } else { showInCalendar(event: e) }
        case .task(let t):
            showInCalendar(task: t)
        case .pendingSend(let id):
            await reviewPendingSend(id)
        }
    }

    /// The line's button: Reply (writer with the reply), Meet (joins the call, else opens the event), Answer (invitation card), Call (video
    /// call with them), Followup (reply to the task's mail), Send (mail to them; none: Mark done), Check (queued mail in the writer).
    func agendaAction(_ item: AgendaItem) async {
        switch item.action {
        case .reply, .getBack:
            agendaShown = false
            let s: MessageSummary? = switch item.target {
            case .message(let m): m
            case .snoozed(let key, _, _): snoozes.first { $0.key == key }?.summary
            default: nil
            }
            if let s, let m = await body(of: s) { compose(.reply(m)) }
        case .meet:
            if let url = item.videoURL {
                agendaShown = false
                join(url)
            } else { await openAgendaItem(item) }
        case .answerInvitation, .checkSend:
            await openAgendaItem(item)
        case .call:
            agendaShown = false
            if let a = item.address { call([a]) }
        case .followUp:
            agendaShown = false
            if case .task(let t) = item.target, t.messageID != nil {
                if let s = await openTaskMail(t), let m = await body(of: s) { compose(.reply(m)) }
            } else if let a = item.address { compose(.to(a)) }
        case .finish:
            agendaShown = false
            if let a = item.address { compose(.to(a)) } else if case .task(let t) = item.target { await toggleDone(t) }
        }
    }

    /// A mail in the reader: at once when its folder's list shows it, else its folder is opened first.
    private func showMessage(_ s: MessageSummary) async {
        guard currentFolder == s.folder, !isSearchActive, messages.contains(where: { $0.id == s.id }) else {
            return await openFromNotification(folder: s.folder, uid: s.uid)
        }
        selectedMessageIDs = [s.id]
        #if os(iOS)
        phonePath = [s]
        #endif
        await open(s)
    }

    /// Calendar on the event's or task's day, with its details aside.
    private func showInCalendar(event: CalendarEvent? = nil, task: CalendarTask? = nil) {
        calendarDate = event?.start ?? task?.due ?? Date()
        select(.calendar)
        selectedEvent = event
        if let task { selectedTask = task }
    }

    /// The newest invitation mail in the Inbox for an event of the shown account (same title).
    private func invitationMail(for e: CalendarEvent) -> MessageSummary? {
        guard let a = account, e.accountID == nil || e.accountID == a.id else { return nil }
        let inbox = currentFolder == "INBOX" && !isSearchActive ? messages : listable(cache.summaries(folder: "INBOX", account: a.id))
        let title = AgendaBuilder.shortSubject(e.summary)
        return inbox.filter { m in m.isInvite && AgendaBuilder.shortSubject(m.subject) == title }.max { x, y in x.date < y.date }
    }

    /// A Send Later mail back in the writer: out of the queue, kept in Drafts first, so closing can't lose it (Send later requeues).
    private func reviewPendingSend(_ id: UUID) async {
        guard let p = pendingSends.first(where: { $0.id == id }) else { return }
        sendTasks.removeValue(forKey: id)?.cancel()
        pendingSends.removeAll { $0.id == id }
        var d = p.draft
        d.sendAt = nil
        if let saved = await storeDraft(d) {
            d = saved
            journal.remove(d.id)
        } else {
            journal.save(d) // not in Drafts: the crash copy keeps it (no longer as Send Later)
        }
        present(d)
    }

    // MARK: Video

    func join(_ url: URL) {
        guard let a = account else {
            videoCall = url
            return
        }
        videoCall = JitsiRoom.joinURL(url, displayName: a.displayName, email: a.email)
    }

    /// The link for a new meeting: the user's own room if Settings → Video Calls names one, else a new private room.
    func newMeetingURL() -> URL { JitsiRoom.meetingURL(setting: account?.jitsiURL ?? JitsiRoom.defaultServer) }

    /// Ad-hoc meeting: the meeting link copied to the clipboard, call opened.
    func meetNow() {
        let url = newMeetingURL()
        copyToClipboard(url.absoluteString)
        join(url)
    }

    /// New room + mail with the link to the given people (e.g. "Call" on a message).
    func call(_ people: [EmailAddress]) {
        let url = newMeetingURL()
        // From the default sender with its signature, like any new mail.
        var d = account.map { newDraft($0) } ?? ComposeDraft()
        d.to = ComposeDraft.headerList(people)
        d.subject = String(localized: "Video call now")
        d.videoURL = url
        present(d)
        join(url)
    }

    func copyToClipboard(_ s: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
        #else
        UIPasteboard.general.string = s
        #endif
    }
}

/// One account's part of the merged calendar, loaded off the main actor (`AppModel.loadEvents`).
struct AccountCalendarLoad: Sendable {
    let account: UUID
    /// nil: not fetched again (the account's calendars stay as they were).
    var calendars: [CalDAVCalendar]?
    var events: [CalendarEvent] = []
    /// nil: the server could not list tasks (they are extra: the events still count).
    var tasks: [CalendarTask]?
    var error: Error?

    static func fetch(_ account: UUID, _ service: CalendarService, calendars reload: Bool, from: Date, to: Date) async -> AccountCalendarLoad {
        var r = AccountCalendarLoad(account: account)
        do {
            if reload { r.calendars = try await service.calendars() }
            r.events = try await service.events(from: from, to: to)
            r.tasks = try? await service.tasks(from: from, to: to)
        } catch { r.error = error }
        return r
    }
}

/// A contact in the Contacts overview's "Recently in touch": the address it was met with and the newest such mail.
struct RecentContact: Identifiable {
    let contact: Contact
    let address: EmailAddress
    let message: MessageSummary
    var id: String { contact.key }
}

// MARK: - Test seam (sample data lives in App/Tests)

extension AppModel {
    /// A model that never touches the Keychain or servers, filled with the given content (tests, screenshots).
    static func offline(account: AccountSettings?, folders: [IMAPFolder] = [], messages: [MessageSummary] = [],
                        calendars: [CalDAVCalendar] = [], events: [CalendarEvent] = [], tasks: [CalendarTask] = []) -> AppModel {
        let m = AppModel(sample: true)
        m.journal = DraftJournal(directory: FileManager.default.temporaryDirectory.appendingPathComponent("journal-\(UUID().uuidString)"))
        m.account = account
        m.accounts = account.map { [$0] } ?? []
        m.folders = folders
        m.messages = messages
        m.calendars = calendars
        m.events = events
        m.tasks = tasks
        return m
    }

    /// Tests: change the sample account (the live account changes only through updateAccount).
    func setSampleAccount(_ a: AccountSettings) { account = a }

    /// Tests: several stored accounts (the first shown unless it is not in the list), the others' unread numbers and folders.
    func setSampleAccounts(_ list: [AccountSettings], shown: UUID? = nil, otherUnread: [UUID: Int] = [:],
                           otherFolders: [UUID: [IMAPFolder]] = [:]) {
        accounts = list
        account = list.first { $0.id == shown } ?? list.first
        self.otherUnread = otherUnread
        self.otherFolders = otherFolders
    }

    /// Tests: address-book contacts as if loaded.
    func setSampleContacts(_ list: [Contact]) {
        setAddressBook(list)
        contactsLoaded = true
    }

    /// Tests: shows a message and its conversation as if it had been opened.
    func showForTesting(_ summary: MessageSummary, message: ParsedMessage?, conversation: [MessageSummary], bodies: [String: ParsedMessage] = [:]) {
        openSummary = summary
        openMessage = message
        openConversation = conversation
        conversationBodies = bodies.merging(message.map { [summary.id: $0] } ?? [:]) { kept, _ in kept }
    }

    /// Tests: a body as if fetched lately (`recentBodies`).
    func rememberBodyForTesting(_ p: ParsedMessage, for s: MessageSummary) { recentBodies.insert(p, for: s.id) }

    /// Tests: the list shows search results for `query` (nil: the folder again).
    func setSearchForTesting(_ query: String?) { activeSearch = query }
}

/// A small cache that keeps the `limit` most recently used values and forgets the least recently used one beyond that.
struct RecentCache<Value> {
    let limit: Int
    private var values: [String: Value] = [:]
    /// Keys, least recently used first.
    private var order: [String] = []

    init(limit: Int) { self.limit = limit }

    var count: Int { values.count }

    mutating func value(for key: String) -> Value? {
        guard let v = values[key] else { return nil }
        touch(key)
        return v
    }

    mutating func insert(_ value: Value, for key: String) {
        values[key] = value
        touch(key)
        while order.count > limit { values[order.removeFirst()] = nil }
    }

    mutating func removeAll() {
        values = [:]
        order = []
    }

    private mutating func touch(_ key: String) {
        if let i = order.firstIndex(of: key) { order.remove(at: i) }
        order.append(key)
    }
}
