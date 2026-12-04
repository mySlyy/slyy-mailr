import SwiftUI
import SlyyMailKit
import UniformTypeIdentifiers
import QuickLook

struct MessageDetailView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.undoManager) private var undoManager
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var allowImages = false
    @State private var showQuoted = false
    /// iPhone: Ask Haven as a bottom sheet.
    @State private var askSheet = false

    var phone: Bool { sizeClass == .compact }

    var body: some View {
        Group {
            if model.openConversation.count > 1, let m = model.openMessage, let s = model.openSummary {
                VStack(spacing: 0) {
                    if !phone { actionBar(m, s) }
                    ConversationAccordion(phone: phone)
                    askBar(m)
                    if phone { phoneReplyBar(m) }
                }
            } else if let m = model.openMessage, let s = model.openSummary {
                let r = model.rendered(s.id, m)
                VStack(alignment: .leading, spacing: 0) {
                    if !phone { actionBar(m, s) }
                    VStack(alignment: .leading, spacing: 0) {
                        VStack(alignment: .leading, spacing: 16) {
                            header(m, s)
                            DateMentionLine(summary: s, parsed: m)
                            if let invite = r.invite {
                                InviteCard(invite: invite.event, method: invite.method, phone: phone)
                            }
                            if !r.files.isEmpty || !r.pendingFiles.isEmpty {
                                AttachmentChips(attachments: r.files, pending: r.pendingFiles, summary: s)
                            }
                            if r.hasRemoteContent && !(allowImages || model.loadsImages(from: m)) {
                                HStack(spacing: 8) {
                                    Image(systemName: "photo")
                                    Text("Remote images are blocked to protect your privacy.")
                                    Spacer()
                                    Button("Load images") { allowImages = true }
                                        .buttonStyle(SlyyOutlineButtonStyle(height: 28))
                                    Button("Always from this sender") { model.alwaysLoadImages(from: m) }
                                        .buttonStyle(SlyyOutlineButtonStyle(height: 28))
                                }
                                .font(Slyy.font(13))
                                .padding(10)
                                .background(Slyy.panel)
                            }
                        }
                        .padding(.horizontal, phone ? 18 : Slyy.mailColumnPadding)
                        .padding(.top, 20)
                        .padding(.bottom, 8)
                        .mailColumn(zoom: model.bodyZoom)
                        // As wide as the pane (it scrolls wherever the pointer is); its text keeps the column, centred.
                        MailHTMLView(html: r.shown(quoted: showQuoted), allowRemoteContent: allowImages || model.loadsImages(from: m), zoom: model.bodyZoom,
                                     measure: Slyy.mailMeasure, onMailto: { url in
                            model.compose(.mailto(url))
                        }, onSelection: { text in model.setQuoteSelection(text, for: s.id) }, onToggleQuote: { showQuoted.toggle() })
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(.horizontal, phone ? 2 : Slyy.mailViewInset)
                    }
                    askBar(m)
                    if phone { phoneReplyBar(m) }
                }
                .id(s.id)
                .onChange(of: s.id) { _, _ in allowImages = false; showQuoted = false }
                #if os(iOS)
                .toolbar {
                    ToolbarItemGroup(placement: .primaryAction) {
                        Button { Task { await model.archive([s]) } } label: { Image(systemName: "archivebox") }
                            .accessibilityLabel("Archive")
                        Button { Task { await model.deleteSelection(fallback: s, undo: undoManager) } } label: { Image(systemName: "trash") }
                            .accessibilityLabel("Move to Trash")
                    }
                }
                #endif
            } else if let s = model.openSummary, let detail = model.bodyErrors[s.id] {
                BodyLoadFailed(detail: detail, large: true) { Task { await model.open(s) } }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.isLoadingMessage {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                emptyPane("envelope", .system(size: 28), Text("No message selected"))
            }
        }
        .background(Color.white)
    }

    /// "Ask Haven about this mail…" with quick actions (only with Slyy Haven connected).
    @ViewBuilder
    func askBar(_ m: ParsedMessage) -> some View {
        if model.havenState == .connected {
            AskHavenBar(
                context: { .forMessage(m, me: model.account?.email ?? "", thread: model.openConversation.compactMap { model.conversationBodies[$0.id] }) },
                quickActions: QuickAction.reader,
                draftButtons: [("Reply with this", { p in
                    model.compose(.reply(m))
                    model.amendComposed { $0.apply(p) }
                })],
                placeholder: "Ask Haven about this mail…"
            )
            .id(m.messageID ?? m.subject) // a new conversation starts a fresh bar
        }
    }

    func actionBar(_ m: ParsedMessage, _ s: MessageSummary) -> some View {
        // Several messages selected in the list (⌘A, ⌘/⇧-click): these act on all of them, as the list's menu does.
        let list = model.actionTargets(for: s)
        return HStack(spacing: 4) {
            // Selected text in the mail: only that is quoted / forwarded. ⌘R, ⇧⌘R, ⌘F.
            ReplyButtons(shortcuts: true, forwarding: model.completing.contains(s.id)) { model.answer($0, m, of: s) }
            Spacer()
            MessageListActions(list: list, trashShortcut: trashShortcut) { await model.deleteSelection(fallback: s, undo: undoManager) }
        }
        .buttonStyle(.slyyOutline)
        // Its buttons line up with the mail column's edges; the hairline spans the pane.
        .padding(.horizontal, Slyy.mailColumnPadding)
        .mailColumn(zoom: model.bodyZoom)
        .headerBar(iOSTop: 10, bottom: 10, horizontal: 0)
    }

    /// # on the iPad with a keyboard (not while typing); ⌘Z undoes. On the Mac the list's hidden Move to Trash
    /// owns #, with or without an open message, so no second button claims it.
    var trashShortcut: KeyboardShortcut? {
        #if os(macOS)
        return nil
        #else
        return model.typingInField ? nil : KeyboardShortcut("#", modifiers: [])
        #endif
    }

    func phoneReplyBar(_ m: ParsedMessage) -> some View {
        HStack(spacing: 8) {
            ReplyButtons(forwarding: model.openSummary.map { model.completing.contains($0.id) } ?? false) { kind in
                if let s = model.openSummary { model.answer(kind, m, of: s) }
            }
                .buttonStyle(SlyyOutlineButtonStyle(strong: true, fullWidth: true, height: 44))
            if model.havenState == .connected {
                Button { askSheet = true } label: {
                    HStack(spacing: 6) { Circle().fill(Slyy.accent).frame(width: 8, height: 8); Text("Ask") }
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(Slyy.tint)
                        .overlay(Rectangle().stroke(Slyy.accent, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .sheet(isPresented: $askSheet) {
                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        askBar(m)
                    }
                    .environment(model)
                    .presentationDetents([.medium, .large])
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .overlay(alignment: .top) { Rectangle().fill(Slyy.line).frame(height: 1) }
        .background(Color.white)
    }

    func header(_ m: ParsedMessage, _ s: MessageSummary) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(MessageBody.subjectLine(m.subject))
                    .font(Slyy.font(phone ? 21 : 22, .semibold))
                    .tracking(-0.2)
                    .textSelection(.enabled)
                Spacer()
                FollowUpLink(summary: s, parsed: m)
            }
            HStack(alignment: .firstTextBaseline) {
                if let from = m.from.first {
                    Menu { AddressActions(address: from) } label: {
                        (Text(from.name.isEmpty ? from.address : from.name).font(Slyy.font(14, .semibold)).foregroundStyle(Slyy.ink)
                         + Text(from.name.isEmpty ? "" : "  <\(from.address)>").font(Slyy.font(14)).foregroundStyle(Slyy.muted))
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .fixedSize()
                }
                Spacer()
                Text((m.date ?? s.date).formatted(date: .abbreviated, time: .shortened))
                    .font(Slyy.font(13))
                    .foregroundStyle(Slyy.muted)
                OpenInWindowButton(summary: s)
                MessageMoreMenu(summary: s, parsed: m)
            }
            if !m.to.isEmpty || !m.cc.isEmpty {
                Text(MessageHeaderRow.recipientLine(to: m.to, cc: m.cc))
                    .font(Slyy.font(13))
                    .foregroundStyle(Slyy.muted)
                    .lineLimit(2)
                    .textSelection(.enabled)
            }
        }
    }

}

/// Invitation card from the wireframe: date badge, title, when, organizer, Join; RSVP strip below.
struct InviteCard: View {
    @Environment(AppModel.self) private var model
    let invite: CalendarEvent
    let method: String
    var phone = false
    @State private var answered: ParticipationStatus?
    @State private var added = false

    /// An event to keep, not to answer (no request, reply or cancellation): one click adds it to my calendar.
    var addable: Bool { !["REQUEST", "CANCEL", "REPLY"].contains(method) && model.calendarService != nil }

    @ViewBuilder
    var addButton: some View {
        if added || model.isInCalendar(invite) {
            Label("In your calendar", systemImage: "checkmark").font(Slyy.font(13)).foregroundStyle(Slyy.ink2)
        } else {
            Button { Task { added = await model.addToCalendar(invite) } } label: { Label("Add to Calendar", systemImage: "calendar.badge.plus") }
                .buttonStyle(.slyyAccent(fullWidth: phone, height: phone ? 44 : 40))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if phone {
                VStack(alignment: .leading, spacing: 4) {
                    Text(EventFormat.line(invite, weekday: .abbreviated).uppercased())
                        .font(Slyy.font(11, .semibold))
                        .tracking(0.66)
                        .foregroundStyle(Slyy.accent)
                    Text(invite.summary).font(Slyy.font(17, .semibold))
                    Text(subtitle).font(Slyy.font(13)).foregroundStyle(Slyy.ink2)
                }
                .padding(14)
                if let v = invite.videoURL {
                    Button { model.join(v) } label: { Label("Join video call", systemImage: SlyyIcon.video) }
                        .buttonStyle(.slyyAccent(fullWidth: true, height: 44))
                        .padding(.horizontal, 14)
                        .padding(.bottom, 14)
                }
                if addable { addButton.padding(.horizontal, 14).padding(.bottom, 14) }
            } else {
                HStack(spacing: 16) {
                    dateBadge
                    VStack(alignment: .leading, spacing: 2) {
                        Text(invite.summary).font(Slyy.font(16, .semibold))
                        Text(EventFormat.line(invite) + (invite.recurrence.map { " · " + RepeatOption($0.frequency).label.lowercased() } ?? ""))
                            .foregroundStyle(Slyy.ink2)
                        Text(subtitle).font(Slyy.font(13)).foregroundStyle(Slyy.muted)
                    }
                    Spacer(minLength: 8)
                    if let v = invite.videoURL, method != "CANCEL" {
                        Button { model.join(v) } label: { Label("Join", systemImage: SlyyIcon.video) }
                            .buttonStyle(.slyyAccent())
                    }
                    if addable { addButton }
                }
                .padding(16)
            }
            footer
        }
        .overlay(Rectangle().stroke(method == "CANCEL" ? Slyy.danger : Slyy.ink, lineWidth: 1))
    }

    var subtitle: String {
        var parts: [String] = []
        if let org = invite.organizer { parts.append(String(localized: "Organizer \(org.display)")) }
        if !invite.attendees.isEmpty { parts.append(String(localized: "\(invite.attendees.count) people")) }
        return parts.joined(separator: " · ")
    }

    var dateBadge: some View {
        VStack(spacing: 0) {
            Text(invite.start.formatted(.dateTime.weekday(.abbreviated)).uppercased())
                .font(Slyy.font(11, .medium))
                .tracking(0.66)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 2)
                .background(Slyy.accent)
            Text(invite.start.formatted(.dateTime.day()))
                .font(Slyy.font(22, .bold))
                .padding(.vertical, 4)
        }
        .frame(width: 56)
        .hairlineBorder()
    }

    @ViewBuilder
    var footer: some View {
        switch method {
        case "REQUEST":
            if phone {
                HStack(spacing: 0) { rsvpButtons }
                    .overlay(alignment: .top) { Rectangle().fill(Slyy.line).frame(height: 1) }
            } else {
                HStack(spacing: 8) {
                    rsvpButtons
                    Spacer()
                    Text(statusText).font(Slyy.font(13)).foregroundStyle(Slyy.ink2)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(Slyy.sidebar)
                .overlay(alignment: .top) { Rectangle().fill(Slyy.line).frame(height: 1) }
            }
        case "CANCEL":
            footerNote(Text("This event was cancelled and removed from your calendar."))
        case "REPLY":
            if let a = invite.attendees.first {
                footerNote(Text("\(a.name.isEmpty ? a.email : a.name): \(EventFormat.status(a.status)) · applied to your calendar"))
            }
        default:
            EmptyView()
        }
    }

    var current: ParticipationStatus? {
        answered ?? model.myStatus(in: invite)
    }

    var statusText: String {
        switch current {
        case .accepted?: return String(localized: "Accepted · reply sent, added to your calendar")
        case .tentative?: return String(localized: "Maybe · reply sent")
        case .declined?: return String(localized: "Declined · reply sent")
        default: return String(localized: "No answer yet")
        }
    }

    var rsvpButtons: some View {
        ForEach(EventFormat.answers, id: \.1) { rsvp($0.0, $0.1) }
    }

    func footerNote(_ text: Text) -> some View {
        text.font(Slyy.font(13))
            .padding(.horizontal, 16).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Slyy.sidebar)
    }

    func rsvp(_ title: LocalizedStringKey, _ status: ParticipationStatus) -> some View {
        Button(title) {
            answered = status
            Task { await model.respond(to: invite, status: status) }
        }
        .buttonStyle(SlyyOutlineButtonStyle(strong: true, fullWidth: phone, height: phone ? 48 : 36, selected: current == status))
    }
}

struct AttachmentDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.data] }
    var data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

/// Shares an attachment as a file with its real name.
struct AttachmentFile: Transferable {
    let attachment: Attachment

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .data) { item in
            SentTransferredFile(try write(item.attachment.data, named: item.attachment.filename))
        }
    }

    /// The file in a temporary folder of its own, under its real name.
    static func write(_ data: Data, named filename: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(filename.replacingOccurrences(of: "/", with: "_"))
        try data.write(to: url)
        return url
    }
}

/// Shares an attachment a text-first fetch left out: it is loaded (reader connection) when the share target asks for it.
struct PendingAttachmentFile: Transferable {
    let info: AttachmentInfo
    let summary: MessageSummary
    let mail: MailService

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .data) { item in
            let data = try await item.mail.attachmentData(item.summary, part: item.info.part, priority: .interactive)
            return SentTransferredFile(try AttachmentFile.write(data, named: item.info.filename))
        }
    }
}

/// One attachment chip: a loaded file, or a part a text-first fetch left out, loaded when it is clicked.
struct AttachmentChip: Identifiable, Equatable {
    var id: String
    var filename: String
    /// Bytes (a pending part: about its decoded size).
    var size: Int
    var isMessage: Bool
    /// The content; nil while a pending part is not loaded yet.
    var file: Attachment?
    /// The part to load (`AppModel.pendingAttachment`) for a pending chip; nil for a file of the message.
    var part: AttachmentInfo?

    /// The message's files, then its pending parts (`RenderedMessage.pendingFiles`), those loaded meanwhile by part.
    static func list(files: [Attachment], pending: [AttachmentInfo], loaded: [String: Attachment] = [:]) -> [AttachmentChip] {
        files.map { AttachmentChip(id: "file-\($0.id)", filename: $0.filename, size: $0.data.count, isMessage: $0.isMessage, file: $0, part: nil) }
            + pending.map { p in
                AttachmentChip(id: "part-\(p.part)", filename: p.filename, size: loaded[p.part]?.data.count ?? p.size,
                               isMessage: p.isMessage, file: loaded[p.part], part: p)
            }
    }
}

enum EventFormat {
    /// "Friday 27 Nov · 10:00 – 10:30"; with `weekday: .abbreviated` "Fri 27 Nov · 10:00 – 10:30".
    static func line(_ e: CalendarEvent, weekday: Date.FormatStyle.Symbol.Weekday = .wide) -> String {
        let day = e.start.formatted(.dateTime.weekday(weekday).day().month(.abbreviated))
        if e.isAllDay { return day }
        return "\(day) · \(e.start.formatted(date: .omitted, time: .shortened)) – \(e.end.formatted(date: .omitted, time: .shortened))"
    }

    /// The answers to an invitation, in their order on the buttons.
    static var answers: [(LocalizedStringKey, ParticipationStatus)] { [("Accept", .accepted), ("Maybe", .tentative), ("Decline", .declined)] }

    static func status(_ s: ParticipationStatus) -> String {
        switch s {
        case .accepted: return String(localized: "Accepted")
        case .declined: return String(localized: "Declined")
        case .tentative: return String(localized: "Maybe")
        case .delegated: return String(localized: "Delegated")
        case .needsAction: return String(localized: "No answer yet")
        }
    }
}

enum MessageBody {
    /// Subject for titles and list rows: without "Re:" / "Fwd:", "(no subject)" when empty.
    static func displaySubject(_ subject: String) -> String {
        MessageThreads.displaySubject(subject, placeholder: String(localized: "(no subject)"))
    }

    /// One message's own subject, "Re:" / "Fwd:" kept (single reader, flat list rows).
    static func subjectLine(_ subject: String) -> String {
        let t = subject.trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? String(localized: "(no subject)") : t
    }

    /// First words of the text, for folded messages ("Hallo Frau Weber, morgen 10 Uhr passt …").
    static func preview(_ m: ParsedMessage) -> String {
        let text = m.plainText
        let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix(">") && !$0.hasPrefix("On ") && $0 != "--" }
        return String(lines.joined(separator: " ").prefix(160))
    }
}

/// "Follow up…" right of the subject, left of "Fold all" in a conversation, styled like "Fold all" (plain blue text):
/// a task in the calendar to chase the open (focused) mail later. Accounts with a calendar only.
struct FollowUpLink: View {
    @Environment(AppModel.self) private var model
    let summary: MessageSummary
    let parsed: ParsedMessage?

    var body: some View {
        if model.hasCalendar {
            Button("Follow up…") { model.requestFollowUp(summary, parsed: parsed) }
                .buttonStyle(.plain)
                .font(Slyy.font(13))
                .foregroundStyle(Slyy.accent)
                .help("A task in your calendar, linked to this mail.")
        }
    }
}

/// A conversation as folded sections (oldest first): one line per message, unfolding in place.
struct ConversationAccordion: View {
    @Environment(AppModel.self) private var model
    var phone = false

    var body: some View {
        ScrollView {
            // Lazy: only the sections on screen are built (an unfolded one holds a web view).
            LazyVStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text(MessageBody.displaySubject(model.openConversation.last?.subject ?? ""))
                        .font(Slyy.font(phone ? 21 : 22, .semibold))
                        .tracking(-0.2)
                        .textSelection(.enabled)
                    Spacer()
                    if let s = model.openSummary { FollowUpLink(summary: s, parsed: model.openMessage).padding(.trailing, 14) }
                    Button(allOpen ? LocalizedStringKey("Fold all") : "Unfold all") {
                        if allOpen {
                            model.expandedMessages = model.openSummary.map { [$0.id] } ?? []
                        } else {
                            Task { for m in model.openConversation { await model.unfold(m, focusing: false) } }
                        }
                    }
                    .buttonStyle(.plain)
                    .font(Slyy.font(13))
                    .foregroundStyle(Slyy.accent)
                }
                Text("\(model.openConversation.count) messages").font(Slyy.font(13)).foregroundStyle(Slyy.muted)
                ForEach(model.openConversation) { m in
                    AccordionSection(summary: m, phone: phone)
                }
            }
            .padding(.horizontal, phone ? 14 : Slyy.mailColumnPadding)
            .padding(.vertical, 18)
            .mailColumn(zoom: model.bodyZoom)
        }
        .background(Color.white)
    }

    var allOpen: Bool { model.openConversation.allSatisfy { model.expandedMessages.contains($0.id) } }
}

struct AccordionSection: View {
    @Environment(AppModel.self) private var model
    let summary: MessageSummary
    var phone = false

    var open: Bool { model.expandedMessages.contains(summary.id) }
    var focused: Bool { model.openSummary?.id == summary.id }
    var parsed: ParsedMessage? { model.conversationBodies[summary.id] }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // A click on the row folds; the chevron in front shows the mail's headers.
            MessageHeaderRow(summary: summary, parsed: parsed, open: open, onFold: { Task { await model.toggleFold(summary) } })
            if open {
                VStack(alignment: .leading, spacing: 12) {
                    if let p = parsed {
                        if focused { DateMentionLine(summary: summary, parsed: p) }
                        MessageBodyBlock(summary: summary, parsed: p, phone: phone, minHeight: 60, initialHeight: 120) { kind in
                            model.focus(summary)
                            model.compose(kind)
                        }
                    } else if let detail = model.bodyErrors[summary.id] {
                        BodyLoadFailed(detail: detail) { Task { await model.unfold(summary, focusing: false) } }
                    } else {
                        ProgressView().controlSize(.small).padding(8)
                    }
                }
                .padding(12)
                .overlay(alignment: .top) { Rectangle().fill(Slyy.line).frame(height: 1) }
                .onTapGesture { model.focus(summary) }
            }
        }
        .overlay(Rectangle().stroke(focused && open ? Slyy.ink : Slyy.line, lineWidth: 1))
    }
}

/// The header line of one message in a conversation (reader accordion and thread window): sender ("Me" for my own),
/// SENT for my messages filed outside the folder being viewed (pulled in from Sent), "To … · Cc …" (or, folded, the
/// first words), date, ↗ and ⋮. A click on the sender line shows the mail's headers; in the reader's conversation that
/// click folds the message instead (`onFold`) and the chevron in front of it shows the headers.
struct MessageHeaderRow: View {
    @Environment(AppModel.self) private var model
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #endif
    let summary: MessageSummary
    let parsed: ParsedMessage?
    /// Unfolded (the reader's conversation; always in the thread window): recipients instead of the preview.
    var open = true
    /// Reader conversation: a click on the row folds / unfolds; nil: it shows the headers.
    var onFold: (() -> Void)? = nil
    /// Shown in a window of its own already (no ↗, no double-click).
    var single = false
    /// Where Reply / Forward of the ⋮ menu are written (the thread window's sheet); nil: the main window.
    var onCompose: ((ComposeKind) -> Void)? = nil
    /// Full mail headers (From, Reply-To, To, Cc, Date, Subject).
    @State private var showHeaders = false

    var foldable: Bool { onFold != nil }
    var mine: Bool { model.isMine(summary.from.first?.address ?? "") }

    var sender: String {
        if mine { return String(localized: "Me") }
        let name = (parsed?.from ?? summary.from).first?.display ?? ""
        return name.isEmpty ? String(localized: "(unknown)") : name
    }

    /// "To Anna, Ben · Cc Carl", each part only when there are such recipients.
    static func recipientLine(to: [EmailAddress], cc: [EmailAddress]) -> String {
        var parts: [String] = []
        if !to.isEmpty { parts.append(String(localized: "To") + " " + to.map(\.display).joined(separator: ", ")) }
        if !cc.isEmpty { parts.append(String(localized: "Cc") + " " + cc.map(\.display).joined(separator: ", ")) }
        return parts.joined(separator: " · ")
    }

    func toggleHeaders() {
        withAnimation(.easeOut(duration: 0.15)) { showHeaders.toggle() }
        // Folded: showing the details unfolds the message too (onFold, so a thread window's row stays out of the reader).
        if showHeaders && !open, let onFold { onFold() }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 0) {
                if foldable {
                    Button { toggleHeaders() } label: {
                        Image(systemName: showHeaders ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Slyy.muted)
                            .frame(width: 22, height: 30)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.leading, 6)
                    .help(showHeaders ? LocalizedStringKey("Hide details") : LocalizedStringKey("Show details"))
                    .accessibilityLabel(showHeaders ? LocalizedStringKey("Hide details") : "Show details")
                }
                Button {
                    if let onFold { onFold() } else { toggleHeaders() }
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        if foldable {
                            Circle().fill(summary.isSeen ? Color.clear : Slyy.accent).frame(width: 7, height: 7)
                        }
                        Text(sender)
                            .font(Slyy.font(14, .semibold))
                            .lineLimit(1)
                        if mine && summary.folder != model.currentFolder { MonoTag(text: "SENT", background: Slyy.ink2) }
                        Text(open ? Self.recipientLine(to: parsed?.to ?? summary.to, cc: parsed?.cc ?? summary.cc)
                                  : (parsed.map(MessageBody.preview) ?? summary.subject))
                            .font(Slyy.font(13)).foregroundStyle(Slyy.muted).lineLimit(1)
                        Spacer(minLength: 8)
                        if summary.hasAttachments { Image(systemName: "paperclip").imageScale(.small).foregroundStyle(Slyy.muted) }
                        Text(summary.date.formatted(date: .abbreviated, time: .shortened)).hint()
                    }
                    .padding(.horizontal, foldable ? 4 : 0)
                    .padding(.vertical, foldable ? 10 : 0)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                #if os(macOS)
                // Double-click: just this message in its own window.
                .simultaneousGesture(TapGesture(count: 2).onEnded {
                    if !single { openWindow(value: SingleMessage(summary: summary)) }
                })
                #endif
                // Outside the row's button, so these don't fold the message or show its headers.
                if !single { OpenInWindowButton(summary: summary) }
                MessageMoreMenu(summary: summary, parsed: parsed, onCompose: onCompose)
                    .padding(.trailing, foldable ? 8 : 0)
            }
            .background(foldable ? (open ? Slyy.sidebar : Color.white) : Color.clear)
            if showHeaders { MailHeaderDetails(summary: summary, parsed: parsed).padding(.leading, foldable ? 34 : 0) }
        }
    }
}

/// An open message's body in a conversation (reader accordion and thread window): invite, attachment chips,
/// "Load images", the mail at its own height, Reply / Reply all / Forward. The rendering is computed once per
/// message (AppModel.rendered), not on every redraw.
struct MessageBodyBlock: View {
    @Environment(AppModel.self) private var model
    let summary: MessageSummary
    let parsed: ParsedMessage
    var phone = false
    var spacing: CGFloat = 12
    /// Smallest height of the mail, and its height until the web view reports its own.
    var minHeight: CGFloat = 40
    var initialHeight: CGFloat = 80
    /// Where Reply / Reply all / Forward and mailto: links are written.
    let onCompose: (ComposeKind) -> Void
    @State private var allowImages = false
    @State private var showQuoted = false
    @State private var height: CGFloat?

    var body: some View {
        let r = model.rendered(summary.id, parsed)
        let remote = allowImages || model.loadsImages(from: parsed)
        VStack(alignment: .leading, spacing: spacing) {
            if let inv = r.invite {
                InviteCard(invite: inv.event, method: inv.method, phone: phone)
            }
            if !r.files.isEmpty || !r.pendingFiles.isEmpty {
                AttachmentChips(attachments: r.files, pending: r.pendingFiles, summary: summary)
            }
            if r.hasRemoteContent && !remote {
                HStack(spacing: 6) {
                    Button("Load images") { allowImages = true }
                    Button("Always from this sender") { model.alwaysLoadImages(from: parsed) }
                }
                .buttonStyle(SlyyOutlineButtonStyle(height: 28))
            }
            MailHTMLView(html: r.shown(quoted: showQuoted), allowRemoteContent: remote, zoom: model.bodyZoom, onHeight: { h in
                height = min(max(h, minHeight), 20000)
            }, onMailto: { url in onCompose(.mailto(url)) },
            onSelection: { text in model.setQuoteSelection(text, for: summary.id) }, onToggleQuote: { showQuoted.toggle() })
            .frame(height: height ?? initialHeight)
            HStack(spacing: 6) {
                ReplyButtons(forwarding: model.completing.contains(summary.id)) { model.answer($0, parsed, of: summary, present: onCompose) }
            }
            .buttonStyle(SlyyOutlineButtonStyle(height: 30))
        }
    }
}

/// "…" on one message: Reply / Reply all / Forward of just that message (only the selected text, if any), then in the
/// main window the shared MessageActions on just this message (the rest of the conversation stays). A folded
/// message's body is loaded first.
struct MessageMoreMenu: View {
    @Environment(AppModel.self) private var model
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #endif
    let summary: MessageSummary
    var parsed: ParsedMessage? = nil
    /// Where the reply is written (the thread window's own sheet); default: focus the message and use the main compose.
    var onCompose: ((ComposeKind) -> Void)? = nil

    var body: some View {
        Menu {
            ReplyButtons(forwarding: model.completing.contains(summary.id), answer: answer)
            // The other actions in the main window only (the snooze picker is shown there).
            if onCompose == nil {
                Divider()
                MessageActions(list: [summary], parsed: parsed)
            } else {
                Button("Edit as New Message") { model.compose(.again(summary)) }
            }
        } label: {
            Image(systemName: "ellipsis")
                .rotationEffect(.degrees(90)) // vertical dots
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Slyy.muted)
                .frame(width: 28, height: 22)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More actions for this message")
        .accessibilityLabel("More actions for this message")
    }

    func answer(_ kind: ReplyKind) {
        Task { @MainActor in
            var loaded = parsed
            if loaded == nil { loaded = await model.body(of: summary) }
            guard let p = loaded else { return }
            if let onCompose {
                model.answer(kind, p, of: summary, present: onCompose)
            } else {
                model.focus(summary)
                model.answer(kind, p, of: summary)
            }
        }
    }
}

/// Reply · Reply all · Forward. `shortcuts` (⌘R, ⇧⌘R as in Apple Mail, ⌘F): only the main window's action bar and the thread window.
/// `forwarding`: the mail's attachments are being loaded for a forward (`AppModel.completeMessage`): Forward spins.
struct ReplyButtons: View {
    var shortcuts = false
    var forwarding = false
    let answer: (ReplyKind) -> Void

    var body: some View {
        Button("Reply") { answer(.reply) }.keyboardShortcut(key("r", .command))
        Button("Reply all") { answer(.replyAll) }.keyboardShortcut(key("r", [.command, .shift]))
        Button { answer(.forward) } label: {
            HStack(spacing: 6) {
                if forwarding { ProgressView().controlSize(.small) }
                Text("Forward")
            }
        }
        .keyboardShortcut(key("f", .command))
        .disabled(forwarding)
    }

    func key(_ k: KeyEquivalent, _ m: EventModifiers) -> KeyboardShortcut? { shortcuts ? KeyboardShortcut(k, modifiers: m) : nil }
}

extension ComposeKind {
    static func answer(_ kind: ReplyKind, _ m: ParsedMessage) -> ComposeKind {
        kind == .reply ? .reply(m) : kind == .replyAll ? .replyAll(m) : .forward(m)
    }
}

/// Attachment chips with save/share/open. An attached mail (message/rfc822, .eml) opens in Mailr itself, in a window
/// on the Mac and a sheet on iPhone and iPad: Quick Look can't show one and would load without end.
/// Parts a text-first fetch left out (`pending`) load when clicked (a small spinner on the chip, a failure below the
/// chips), then go on as any other; leaving the message cancels a load still running.
struct AttachmentChips: View {
    @Environment(AppModel.self) private var model
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #endif
    let attachments: [Attachment]
    /// Parts not loaded yet, of `summary` (the reader and conversation windows; attached mails have none).
    var pending: [AttachmentInfo] = []
    var summary: MessageSummary? = nil
    @State private var exporting: Attachment?
    /// File shown in Quick Look (tap a chip).
    @State private var previewURL: URL?
    /// iPhone and iPad: the attached mail shown in a sheet.
    @State private var openedMail: Attachment?
    /// Pending parts loaded meanwhile, being loaded, or not loaded (why), by part.
    @State private var loaded: [String: Attachment] = [:]
    @State private var loads: [String: Task<Void, Never>] = [:]
    @State private var failures: [String: String] = [:]

    var chips: [AttachmentChip] { AttachmentChip.list(files: attachments, pending: pending, loaded: loaded) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(chips) { c in chip(c) }
                }
            }
            ForEach(chips.filter { failure($0) != nil }) { c in
                Text("Couldn't load \(c.filename): \(failure(c) ?? "")")
                    .font(Slyy.font(12))
                    .foregroundStyle(Slyy.danger)
                    .lineLimit(2)
            }
        }
        .quickLookPreview($previewURL)
        #if os(iOS)
        .sheet(item: $openedMail) { a in
            NavigationStack { AttachedMailView(attachment: a, title: a.filename) }
                .environment(model)
        }
        #endif
        .fileExporter(isPresented: Binding(get: { exporting != nil }, set: { if !$0 { exporting = nil } }),
                      document: exporting.map { AttachmentDocument(data: $0.data) },
                      contentType: .data,
                      defaultFilename: exporting?.filename) { _ in exporting = nil }
        .onDisappear {
            for t in loads.values { t.cancel() } // frees the reader connection for the next mail
            loads = [:]
        }
    }

    func chip(_ c: AttachmentChip) -> some View {
        Menu {
            if c.isMessage {
                Button("Open") { use(c) { open($0) } }
            } else {
                Button("Quick Look") { use(c) { preview($0) } }
            }
            Button("Save…") { use(c) { exporting = $0 } }
            if let a = c.file {
                ShareLink(item: AttachmentFile(attachment: a), preview: SharePreview(a.filename))
            } else if let p = c.part, let summary, let mail = model.mail {
                ShareLink(item: PendingAttachmentFile(info: p, summary: summary, mail: mail), preview: SharePreview(p.filename))
            }
            #if os(macOS)
            if !c.isMessage {
                Button("Open") { use(c) { a in if let url = Self.temporaryFile(a) { NSWorkspace.shared.open(url) } } }
            }
            #endif
        } label: {
            HStack(spacing: 6) {
                if c.part.map({ loads[$0.part] != nil }) == true {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: c.isMessage ? SlyyIcon.mail : SlyyIcon.doc).imageScale(.small)
                }
                Text("\(c.filename) · \(ByteCountFormatter.string(fromByteCount: Int64(c.size), countStyle: .file))").lineLimit(1)
            }
            .font(Slyy.font(13))
            .foregroundStyle(Slyy.ink)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Slyy.panel)
        } primaryAction: {
            if c.isMessage { use(c) { open($0) } } else { use(c) { preview($0) } }
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityHint("Opens a preview. Touch and hold for more.")
    }

    /// Why the chip's part could not be loaded (shown below the chips until it is clicked again).
    func failure(_ c: AttachmentChip) -> String? {
        guard let p = c.part else { return nil }
        return failures[p.part]
    }

    /// Goes on with the chip's file: at once when it is loaded, else once its part is (one load per part at a time).
    func use(_ c: AttachmentChip, _ action: @escaping (Attachment) -> Void) {
        if let a = c.file { return action(a) }
        guard let p = c.part, let summary, loads[p.part] == nil else { return }
        failures[p.part] = nil
        loads[p.part] = Task {
            do {
                let a = try await model.pendingAttachment(p, of: summary)
                loads[p.part] = nil
                loaded[p.part] = a
                action(a)
            } catch {
                loads[p.part] = nil
                if !(error is CancellationError) { failures[p.part] = error.userText }
            }
        }
    }

    func preview(_ a: Attachment) {
        previewURL = Self.temporaryFile(a)
    }

    /// An attached mail, read in Mailr (its own attachments are chips again).
    func open(_ a: Attachment) {
        #if os(macOS)
        openWindow(value: model.keepAttachedMail(a))
        #else
        openedMail = a
        #endif
    }

    /// Writes the attachment to a private temporary folder under its own name (Quick Look and Open need a file).
    static func temporaryFile(_ a: Attachment) -> URL? {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("attachments", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var name = a.filename.replacingOccurrences(of: "/", with: "_").trimmingCharacters(in: .whitespaces)
        if name.isEmpty { name = "attachment" }
        let url = dir.appendingPathComponent(name)
        return (try? a.data.write(to: url, options: .atomic)) != nil ? url : nil
    }
}

/// ↗ right of the date: just this message in its own window (Mac). Replaces "Open in New Window" in the … menu.
struct OpenInWindowButton: View {
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #endif
    let summary: MessageSummary

    var body: some View {
        #if os(macOS)
        Button { openWindow(value: SingleMessage(summary: summary)) } label: {
            Image(systemName: "arrow.up.right.square")
                .font(.system(size: 13))
                .foregroundStyle(Slyy.muted)
                .frame(width: 26, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Open in new window")
        .accessibilityLabel("Open in new window")
        #else
        EmptyView()
        #endif
    }
}

/// The mail's headers (From, Reply-To, To, Cc, date, subject), flapped out from MessageHeaderRow.
struct MailHeaderDetails: View {
    let summary: MessageSummary
    let parsed: ParsedMessage?

    /// Address rows (each address right-clickable) and text rows.
    var addressRows: [(LocalizedStringKey, [EmailAddress])] {
        var r: [(LocalizedStringKey, [EmailAddress])] = [("From", parsed?.from ?? summary.from)]
        if let rt = parsed?.replyTo, !rt.isEmpty { r.append(("Reply-To", rt)) }
        r.append(("To", parsed?.to ?? summary.to))
        let cc = parsed?.cc ?? summary.cc
        if !cc.isEmpty { r.append(("Cc", cc)) }
        return r
    }

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 4) {
            ForEach(Array(addressRows.enumerated()), id: \.offset) { _, row in
                GridRow {
                    Text(row.0).foregroundStyle(Slyy.muted)
                    // Each address on its own: right-click → write, call, copy, add to the address book.
                    AddressFlow(spacing: 4) {
                        ForEach(Array(row.1.enumerated()), id: \.offset) { i, a in
                            Text(a.displayValue + (i < row.1.count - 1 ? "," : ""))
                                .contextMenu { AddressActions(address: a) }
                        }
                    }
                }
            }
            GridRow {
                Text("Date").foregroundStyle(Slyy.muted)
                Text((parsed?.date ?? summary.date).formatted(date: .complete, time: .standard)).textSelection(.enabled)
            }
            GridRow {
                Text("Subject").foregroundStyle(Slyy.muted)
                Text(parsed?.subject ?? summary.subject).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(Slyy.font(12))
        .padding(.vertical, 8)
        .padding(.trailing, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// What can be done with an address in the reader (sender menu, right-click on any address in the mail headers).
struct AddressActions: View {
    @Environment(AppModel.self) private var model
    let address: EmailAddress

    var body: some View {
        Button("Write to \(address.address)") { model.compose(.to(address)) }
        Button("Video call") { model.call([address]) }
        Button("Copy address") { model.copyToClipboard(address.address) }
        if model.isInAddressBook(address.address) {
            Button("In address book") {}.disabled(true)
        } else if model.hasCalendar {
            Button("Add to address book") { Task { await model.addToAddressBook(address) } }
        }
    }
}

/// Read/unread (U), Not Junk, Flag, Archive and Move to Trash for a set of messages: the reader's action bar and the
/// conversation window (Contacts → Correspondence, search, double-click) use these same buttons.
struct MessageListActions: View {
    @Environment(AppModel.self) private var model
    @Environment(\.undoManager) private var undoManager
    let list: [MessageSummary]
    var trashShortcut: KeyboardShortcut? = nil
    /// Move to Trash, when the caller deletes differently (the reader: the list's selection); else `list` is deleted.
    var trash: (() async -> Void)? = nil
    /// A flag changed (flag, on): for views that keep their own copy of the messages (the conversation window).
    var flagged: (String, Bool) -> Void = { _, _ in }
    /// Archived or moved to the Trash: the conversation window closes.
    var gone: () -> Void = {}

    var body: some View {
        // U (no modifier, not while typing): read ↔ unread.
        hiddenShortcut(list.allSatisfy(\.isSeen) ? "Mark as Unread" : "Mark as Read", model.typingInField ? nil : KeyboardShortcut("u", modifiers: [])) { toggle("\\Seen") }
        if list.contains(where: model.isInJunk) {
            Button("Not Junk") { Task { await model.notJunk(list); gone() } }
        }
        Button(list.allSatisfy(\.isFlagged) ? LocalizedStringKey("Unflag") : "Flag") { toggle("\\Flagged") }
        Button("Archive") { Task { await model.archive(list); gone() } }
            .help("Archive (Y)")
        Button {
            Task {
                if let trash { await trash() } else { await model.delete(list, undo: undoManager) }
                gone()
            }
        } label: { Image(systemName: "trash") }
        .keyboardShortcut(trashShortcut)
        .help("Move to Trash (#)")
        .accessibilityLabel("Move to Trash")
    }

    func toggle(_ flag: String) {
        let on = !list.allSatisfy { $0.flags.contains(flag) }
        flagged(flag, on)
        Task { await model.toggleFlag(flag, for: list) }
    }
}
