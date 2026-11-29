import SwiftUI
import SlyyMailKit
import UniformTypeIdentifiers
import QuickLook

struct MessageDetailView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.undoManager) private var undoManager
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var allowImages = false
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
                            if !r.files.isEmpty { AttachmentChips(attachments: r.files) }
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
                        .padding(.horizontal, phone ? 18 : 28)
                        .padding(.top, 20)
                        .padding(.bottom, 8)
                        .frame(maxWidth: 760, alignment: .leading)
                        MailHTMLView(html: r.html, allowRemoteContent: allowImages || model.loadsImages(from: m), zoom: model.bodyZoom, onMailto: { url in
                            model.compose(.mailto(url))
                        }, onSelection: { text in model.setQuoteSelection(text, for: s.id) })
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(.horizontal, phone ? 2 : 12)
                    }
                    askBar(m)
                    if phone { phoneReplyBar(m) }
                }
                .id(s.id)
                .onChange(of: s.id) { _, _ in allowImages = false }
                #if os(iOS)
                .toolbar {
                    ToolbarItemGroup(placement: .primaryAction) {
                        Button { Task { await model.archive([s]) } } label: { Image(systemName: "archivebox") }
                            .accessibilityLabel("Archive")
                        Button { Task { await model.delete([s], undo: undoManager) } } label: { Image(systemName: "trash") }
                            .accessibilityLabel("Delete")
                    }
                }
                #endif
            } else if model.isLoadingMessage {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "envelope").font(.system(size: 28)).foregroundStyle(Slyy.lineStrong)
                    Text("No message selected").foregroundStyle(Slyy.muted)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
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
        HStack(spacing: 4) {
            // Selected text in the mail: only that is quoted / forwarded.
            Button("Reply") { model.compose(.reply(model.quoted(m, id: s.id))) }
                .keyboardShortcut("r", modifiers: [.command])
            // ⇧⌘R as in Apple Mail (⌘A selects all mail in the list).
            Button("Reply all") { model.compose(.replyAll(model.quoted(m, id: s.id))) }
                .keyboardShortcut("r", modifiers: [.command, .shift])
            Button("Forward") { model.compose(.forward(model.quoted(m, id: s.id))) }
                .keyboardShortcut("f", modifiers: .command)
            Spacer()
            // U (no modifier, not while typing): read ↔ unread for the current message, or the selected ones.
            Button(s.isSeen ? "Mark as Unread" : "Mark as Read") {
                let list = model.selectedMessages.count > 1 ? model.selectedMessages : [s]
                Task { await model.toggleFlag("\\Seen", for: list) }
            }
            .keyboardShortcut(model.typingInField ? nil : KeyboardShortcut("u", modifiers: []))
            .frame(width: 0, height: 0).opacity(0).accessibilityHidden(true)
            if model.isInJunk(s) {
                Button("Not Junk") { Task { await model.notJunk([s]) } }
            }
            Button(s.isFlagged ? "Unflag" : "Flag") { Task { await model.toggleFlag("\\Flagged", for: [s]) } }
            Button("Archive") { Task { await model.archive([s]) } }
            // Several messages selected in the list (⌘A, ⌘/⇧-click): all of them go.
            Button("Delete") { Task { await model.delete(model.selectedMessages.count > 1 ? model.selectedMessages : [s], undo: undoManager) } }
                // ⌘⌫ (not while typing: there it deletes to the start of the line); ⌘Z undoes.
                .keyboardShortcut(model.typingInField ? nil : KeyboardShortcut(.delete, modifiers: .command))
        }
        .buttonStyle(.slyyOutline)
        .headerBar(iOSTop: 10, bottom: 10)
    }

    func phoneReplyBar(_ m: ParsedMessage) -> some View {
        HStack(spacing: 8) {
            Button("Reply") { model.compose(.reply(model.quoted(m, id: model.openSummary?.id))) }
                .buttonStyle(SlyyOutlineButtonStyle(strong: true, fullWidth: true, height: 44))
            Button("Reply all") { model.compose(.replyAll(model.quoted(m, id: model.openSummary?.id))) }
                .buttonStyle(SlyyOutlineButtonStyle(strong: true, fullWidth: true, height: 44))
            Button("Forward") { model.compose(.forward(model.quoted(m, id: model.openSummary?.id))) }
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
            Text(MessageBody.subjectLine(m.subject))
                .font(Slyy.font(phone ? 21 : 22, .semibold))
                .tracking(-0.2)
                .textSelection(.enabled)
            HStack(alignment: .firstTextBaseline) {
                if let from = m.from.first {
                    Menu {
                        Button("Write to \(from.address)") { model.compose(.to(from)) }
                        Button("Video call") { model.call([from]) }
                        Button("Copy address") { model.copyToClipboard(from.address) }
                    } label: {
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

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if phone {
                VStack(alignment: .leading, spacing: 4) {
                    Text(EventFormat.short(invite).uppercased())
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
            } else {
                HStack(spacing: 16) {
                    dateBadge
                    VStack(alignment: .leading, spacing: 2) {
                        Text(invite.summary).font(Slyy.font(16, .semibold))
                        Text(EventFormat.medium(invite) + (invite.recurrence.map { " · " + RepeatOption($0.frequency).label.lowercased() } ?? ""))
                            .foregroundStyle(Slyy.ink2)
                        Text(subtitle).font(Slyy.font(13)).foregroundStyle(Slyy.muted)
                    }
                    Spacer(minLength: 8)
                    if let v = invite.videoURL, method != "CANCEL" {
                        Button { model.join(v) } label: { Label("Join", systemImage: SlyyIcon.video) }
                            .buttonStyle(.slyyAccent())
                    }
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
                HStack(spacing: 0) {
                    rsvp("Accept", .accepted)
                    rsvp("Maybe", .tentative)
                    rsvp("Decline", .declined)
                }
                .overlay(alignment: .top) { Rectangle().fill(Slyy.line).frame(height: 1) }
            } else {
                HStack(spacing: 8) {
                    rsvp("Accept", .accepted)
                    rsvp("Maybe", .tentative)
                    rsvp("Decline", .declined)
                    Spacer()
                    Text(statusText).font(Slyy.font(13)).foregroundStyle(Slyy.ink2)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(Slyy.sidebar)
                .overlay(alignment: .top) { Rectangle().fill(Slyy.line).frame(height: 1) }
            }
        case "CANCEL":
            Text("This event was cancelled and removed from your calendar.")
                .font(Slyy.font(13))
                .padding(.horizontal, 16).padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Slyy.sidebar)
        case "REPLY":
            if let a = invite.attendees.first {
                Text("\(a.name.isEmpty ? a.email : a.name): \(EventFormat.status(a.status)) · applied to your calendar")
                    .font(Slyy.font(13))
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Slyy.sidebar)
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
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent(item.attachment.filename.replacingOccurrences(of: "/", with: "_"))
            try item.attachment.data.write(to: url)
            return SentTransferredFile(url)
        }
    }
}

enum EventFormat {
    /// "Friday 27 Nov · 10:00 – 10:30"
    static func medium(_ e: CalendarEvent) -> String {
        let day = e.start.formatted(.dateTime.weekday(.wide).day().month(.abbreviated))
        if e.isAllDay { return day }
        return "\(day) · \(e.start.formatted(date: .omitted, time: .shortened)) – \(e.end.formatted(date: .omitted, time: .shortened))"
    }

    /// "Fri 27 Nov · 10:00 – 10:30"
    static func short(_ e: CalendarEvent) -> String {
        let day = e.start.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
        if e.isAllDay { return day }
        return "\(day) · \(e.start.formatted(date: .omitted, time: .shortened)) – \(e.end.formatted(date: .omitted, time: .shortened))"
    }

    static func when(_ e: CalendarEvent) -> String {
        if e.isAllDay {
            let last = e.end.addingTimeInterval(-1)
            if Calendar.current.isDate(e.start, inSameDayAs: last) { return e.start.formatted(date: .complete, time: .omitted) }
            return "\(e.start.formatted(date: .abbreviated, time: .omitted)) – \(last.formatted(date: .abbreviated, time: .omitted))"
        }
        if Calendar.current.isDate(e.start, inSameDayAs: e.end) {
            return "\(e.start.formatted(date: .complete, time: .shortened)) – \(e.end.formatted(date: .omitted, time: .shortened))"
        }
        return "\(e.start.formatted(date: .abbreviated, time: .shortened)) – \(e.end.formatted(date: .abbreviated, time: .shortened))"
    }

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
        let text = m.textBody ?? m.htmlBody.map(HTMLText.toPlain) ?? ""
        let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix(">") && !$0.hasPrefix("On ") && $0 != "--" }
        return String(lines.joined(separator: " ").prefix(160))
    }
}

/// A conversation as folded sections (oldest first): one line per message, unfolding in place.
struct ConversationAccordion: View {
    @Environment(AppModel.self) private var model
    var phone = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text(MessageBody.displaySubject(model.openConversation.last?.subject ?? ""))
                        .font(Slyy.font(phone ? 21 : 22, .semibold))
                        .tracking(-0.2)
                        .textSelection(.enabled)
                    Spacer()
                    Button(allOpen ? "Fold all" : "Unfold all") {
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
            .padding(.horizontal, phone ? 14 : 24)
            .padding(.vertical, 18)
            .frame(maxWidth: 820, alignment: .leading)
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
        if showHeaders && !open { Task { await model.unfold(summary) } }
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
                    .accessibilityLabel(showHeaders ? "Hide details" : "Show details")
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
                        Text(summary.date.formatted(date: .abbreviated, time: .shortened))
                            .font(Slyy.font(12)).foregroundStyle(Slyy.muted)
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
    @State private var height: CGFloat?

    var body: some View {
        let r = model.rendered(summary.id, parsed)
        let remote = allowImages || model.loadsImages(from: parsed)
        VStack(alignment: .leading, spacing: spacing) {
            if let inv = r.invite {
                InviteCard(invite: inv.event, method: inv.method, phone: phone)
            }
            if !r.files.isEmpty { AttachmentChips(attachments: r.files) }
            if r.hasRemoteContent && !remote {
                HStack(spacing: 6) {
                    Button("Load images") { allowImages = true }
                    Button("Always from this sender") { model.alwaysLoadImages(from: parsed) }
                }
                .buttonStyle(SlyyOutlineButtonStyle(height: 28))
            }
            MailHTMLView(html: r.html, allowRemoteContent: remote, zoom: model.bodyZoom, onHeight: { h in
                height = min(max(h, minHeight), 20000)
            }, onMailto: { url in onCompose(.mailto(url)) },
            onSelection: { text in model.setQuoteSelection(text, for: summary.id) })
            .frame(height: height ?? initialHeight)
            HStack(spacing: 6) {
                Button("Reply") { onCompose(.reply(model.quoted(parsed, id: summary.id))) }
                Button("Reply all") { onCompose(.replyAll(model.quoted(parsed, id: summary.id))) }
                Button("Forward") { onCompose(.forward(model.quoted(parsed, id: summary.id))) }
            }
            .buttonStyle(SlyyOutlineButtonStyle(height: 30))
        }
    }
}

/// "…" on one message: Reply / Reply all / Forward of just that message (only the selected text, if any), Move to Trash,
/// and on the Mac "Open in New Window". A folded message's body is loaded first.
struct MessageMoreMenu: View {
    @Environment(AppModel.self) private var model
    @Environment(\.undoManager) private var undoManager
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #endif
    let summary: MessageSummary
    var parsed: ParsedMessage? = nil
    /// Where the reply is written (the thread window's own sheet); default: focus the message and use the main compose.
    var onCompose: ((ComposeKind) -> Void)? = nil

    var body: some View {
        Menu {
            Button("Reply") { answer(.reply) }
            Button("Reply all") { answer(.replyAll) }
            Button("Forward") { answer(.forward) }
            Button("Edit as New Message") { model.compose(.again(summary)) }
            // Snooze in the main window only (its picker is shown there).
            if onCompose == nil {
                Divider()
                if model.isInJunk(summary) {
                    Button("Not Junk") { Task { await model.notJunk([summary]) } }
                }
                // Just this message; the rest of the conversation stays.
                Button("Move to Trash", role: .destructive) { Task { await model.delete([summary], undo: undoManager) } }
                if model.isSnoozed(summary) {
                    Button("Unsnooze") { Task { await model.unsnooze(summary) } }
                } else {
                    Button("Snooze…") {
                        model.requestSnooze(model.snoozeTargets(for: summary),
                                            suggestion: parsed.flatMap { model.dateMentions(for: summary, parsed: $0).first })
                    }
                }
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
            let q = model.quoted(p, id: summary.id)
            let k: ComposeKind
            switch kind {
            case .reply: k = .reply(q)
            case .replyAll: k = .replyAll(q)
            case .forward: k = .forward(q)
            }
            if let onCompose {
                onCompose(k)
            } else {
                model.focus(summary)
                model.compose(k)
            }
        }
    }
}

/// Attachment chips with save/share/open.
struct AttachmentChips: View {
    let attachments: [Attachment]
    @State private var exporting: Attachment?
    /// File shown in Quick Look (tap a chip).
    @State private var previewURL: URL?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(attachments) { a in
                    Menu {
                        Button("Quick Look") { preview(a) }
                        Button("Save…") { exporting = a }
                        ShareLink(item: AttachmentFile(attachment: a), preview: SharePreview(a.filename))
                        #if os(macOS)
                        Button("Open") { if let url = Self.temporaryFile(a) { NSWorkspace.shared.open(url) } }
                        #endif
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: SlyyIcon.doc).imageScale(.small)
                            Text("\(a.filename) · \(ByteCountFormatter.string(fromByteCount: Int64(a.data.count), countStyle: .file))").lineLimit(1)
                        }
                        .font(Slyy.font(13))
                        .foregroundStyle(Slyy.ink)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Slyy.panel)
                    } primaryAction: {
                        preview(a)
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .fixedSize()
                    .accessibilityHint("Opens a preview. Touch and hold for more.")
                }
            }
        }
        .quickLookPreview($previewURL)
        .fileExporter(isPresented: Binding(get: { exporting != nil }, set: { if !$0 { exporting = nil } }),
                      document: exporting.map { AttachmentDocument(data: $0.data) },
                      contentType: .data,
                      defaultFilename: exporting?.filename) { _ in exporting = nil }
    }

    func preview(_ a: Attachment) {
        previewURL = Self.temporaryFile(a)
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

    var rows: [(LocalizedStringKey, String)] {
        let list: ([EmailAddress]) -> String = { $0.map(\.headerValue).joined(separator: ", ") }
        var r: [(LocalizedStringKey, String)] = [("From", list(parsed?.from ?? summary.from))]
        if let rt = parsed?.replyTo, !rt.isEmpty { r.append(("Reply-To", list(rt))) }
        r.append(("To", list(parsed?.to ?? summary.to)))
        let cc = parsed?.cc ?? summary.cc
        if !cc.isEmpty { r.append(("Cc", list(cc))) }
        r.append(("Date", (parsed?.date ?? summary.date).formatted(date: .complete, time: .standard)))
        r.append(("Subject", parsed?.subject ?? summary.subject))
        return r
    }

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 4) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                GridRow {
                    Text(row.0).foregroundStyle(Slyy.muted)
                    Text(row.1).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .font(Slyy.font(12))
        .padding(.vertical, 8)
        .padding(.trailing, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
