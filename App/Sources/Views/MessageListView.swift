import SwiftUI
import SlyyMailKit
#if os(macOS)
import AppKit
#endif

/// Desktop message list (middle column).
struct MessageListView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.undoManager) private var undoManager
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #endif
    @FocusState private var searchFocused: Bool
    /// The row ↓ / ↑ last moved to (a conversation's row and its newest message are the same mail), and where to scroll.
    @State private var cursor: String?
    @State private var scrollTarget: String?

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text(model.currentFolderInfo?.name ?? String(localized: "Mail"))
                        .font(Slyy.font(20, .semibold))
                    if model.accounts.count > 1, let a = model.account {
                        // Several accounts: which one this list belongs to ("Inbox · Privat").
                        Text("· \(model.label(of: a))")
                            .font(Slyy.font(14))
                            .foregroundStyle(Slyy.muted)
                            .lineLimit(1)
                    }
                    Spacer()
                    pillButton("Fetch mail", icon: "arrow.down.circle", busy: model.isRefreshing, help: "Fetch mail now (⇧⌘N)") { Task { await model.refresh() } }
                    if model.isSearching {
                        ProgressView().controlSize(.small)
                    } else {
                        if model.currentUnread > 0 || model.unreadOnly {
                            // Click: only the unread mail of this folder; again: all.
                            Button { model.toggleUnreadOnly() } label: {
                                Text(model.unreadOnly ? String(localized: "Unread only · show all") : statusLine)
                                    .font(Slyy.font(12))
                                    .foregroundStyle(model.unreadOnly ? Slyy.accent : Slyy.muted)
                                    .underline(model.unreadOnly)
                            }
                            .buttonStyle(.plain)
                            .help(model.unreadOnly ? String(localized: "Show all mail") : String(localized: "Show only unread mail"))
                        } else {
                            Text(statusLine).font(Slyy.font(12)).foregroundStyle(Slyy.muted)
                        }
                    }
                }
                TextField("Search subject, sender, text", text: $model.searchText)
                    .textFieldStyle(SlyyFieldStyle(padding: 8))
                    .focused($searchFocused)
                    .onChange(of: searchFocused) { _, f in model.typingInField = f }
                    .onSubmit { Task { await model.search() } }
                    .onChange(of: model.searchText) { _, _ in model.searchTextChanged() }
                if model.havenState == .connected && !model.searchText.trimmingCharacters(in: .whitespaces).isEmpty {
                    // Enter searches as before; ⌘↩ asks Haven across the mailbox.
                    Button { model.havenQuestion = model.searchText.trimmingCharacters(in: .whitespaces) } label: {
                        HStack(spacing: 8) {
                            Circle().fill(Slyy.accent).frame(width: 8, height: 8)
                            Text("Ask Haven this question across your mail").font(Slyy.font(13)).lineLimit(1)
                            Spacer(minLength: 4)
                            Text("⌘↩").font(Slyy.mono(10)).foregroundStyle(Slyy.ink2)
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 32)
                        .background(Slyy.tint)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.return, modifiers: .command)
                }
            }
            .headerBar(iOSTop: 14, bottom: 10)

            ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    if model.showsThreads {
                        ForEach(model.threads) { t in
                            let list = targets(t)
                            let queued = model.queuedSends(for: t)
                            listRow(ThreadRow(thread: t, mine: model.account?.myAddresses ?? [], showRecipients: isSentLike,
                                              selected: t.messages.contains { model.selectedMessageIDs.contains($0.id) },
                                              expanded: model.expandedThreads.contains(t.id), queued: queued.count, onToggle: { model.toggleThread(t.id) }),
                                    open: t.latest, list: list)
                            .id("t:" + t.id)
                            if t.count + queued.count > 1 && model.expandedThreads.contains(t.id) {
                                ForEach(queued) { p in QueuedChildRow(pending: p) }
                                ForEach(t.messages.reversed()) { m in
                                    listRow(ThreadChildRow(message: m, mine: model.isMine(m.from.first?.address ?? ""), selected: model.selectedMessageIDs.contains(m.id)),
                                            open: m, list: [m])
                                    .id("m:" + m.id)
                                }
                            }
                        }
                    } else {
                        let mentionID = model.firstMentionID
                        ForEach(model.messages) { m in
                            let list = targets(m)
                            if m.id == mentionID { MentionsDivider() }
                            if !model.foldedMention(m) {
                            listRow(MessageRow(message: m, showRecipients: isSentLike, selected: model.selectedMessageIDs.contains(m.id)), open: m, list: list)
                                .id("m:" + m.id)
                            }
                        }
                    }
                    if model.canLoadMore {
                        Button("Load more") { Task { await model.loadMore() } }
                            .buttonStyle(.slyyOutline)
                            .padding(12)
                            .onAppear { Task { await model.loadMore() } }
                    }
                }
            }
            .overlay { EmptyListNote() }
            .refreshable { await model.refresh() }
            .onChange(of: scrollTarget) { _, key in if let key { proxy.scrollTo(key) } }
            }
        }
        .background(Color.white)
        #if os(macOS)
        .onDeleteCommand { Task { await model.deleteSelection(fallback: model.openSummary, undo: undoManager) } }
        .background {
            // ⌘A: every message in the list (e.g. all search results); a plain click selects one again.
            hiddenShortcut("Select All", model.typingInField || model.messages.isEmpty ? nil : KeyboardShortcut("a", modifiers: .command)) { model.selectedMessageIDs = Set(model.messages.map(\.id)) }
            // Y: the open mail (or the selection) is archived, like # (not while typing; a text field gets its "y").
            hiddenShortcut("Archive", model.typingInField || (model.openSummary == nil && model.selectedMessageIDs.isEmpty) ? nil : KeyboardShortcut("y", modifiers: [])) {
                if textFieldTakes({ $0.insertText("y", replacementRange: $0.selectedRange()) }) { return }
                Task { await model.archive(model.actionTargets(for: model.openSummary)) }
            }
            // ↓ / ↑: the next / previous row is selected and shown (a text field with the keyboard moves its cursor instead).
            ForEach([(KeyEquivalent.downArrow, 1), (.upArrow, -1)], id: \.1) { key, by in
                hiddenShortcut(by > 0 ? LocalizedStringKey("Next Message") : LocalizedStringKey("Previous Message"), model.typingInField ? nil : KeyboardShortcut(key, modifiers: [])) {
                    if textFieldTakes({ tv in if by > 0 { tv.moveDown(nil) } else { tv.moveUp(nil) } }) { return }
                    step(by)
                }
            }
            // → / ←: the selected conversation unfolds / folds (a text field with the keyboard moves its cursor instead).
            ForEach([(KeyEquivalent.rightArrow, true), (.leftArrow, false)], id: \.1) { key, open in
                hiddenShortcut(open ? LocalizedStringKey("Unfold Conversation") : LocalizedStringKey("Fold Conversation"), model.typingInField ? nil : KeyboardShortcut(key, modifiers: [])) {
                    if textFieldTakes({ tv in if open { tv.moveRight(nil) } else { tv.moveLeft(nil) } }) { return }
                    model.setSelectedThread(open: open)
                }
            }
            // ⇧⌘J: the open mail (or the selection) is junk, like #.
            hiddenShortcut("Move to Junk", model.typingInField || (model.openSummary == nil && model.selectedMessageIDs.isEmpty) ? nil : KeyboardShortcut("j", modifiers: [.command, .shift])) {
                Task { await model.junk(model.actionTargets(for: model.openSummary)) }
            }
            // # (the only owner on the Mac, also with a message open): the open message, not its conversation, or the
            // selection when several are selected (⌘A), as ⌫ and the reader's Move to Trash. Not while typing.
            // "#" is its own key on German keyboards and ⇧3 on US ones, so both are listened to.
            ForEach([EventModifiers(), .shift], id: \.rawValue) { mods in
                hiddenShortcut("Move to Trash", model.typingInField || (model.openSummary == nil && model.selectedMessageIDs.isEmpty) ? nil : KeyboardShortcut("#", modifiers: mods)) {
                    // Any text field that has the keyboard (also ones that don't report typing) gets its "#".
                    if textFieldTakes({ $0.insertText("#", replacementRange: $0.selectedRange()) }) { return }
                    Task { await model.deleteSelection(fallback: model.openSummary, undo: undoManager) }
                }
            }
        }
        #endif
    }

    var statusLine: String {
        let unread = model.currentUnread
        return unread > 0 ? String(localized: "\(unread) unread · push on") : String(localized: "push on")
    }

    var isSentLike: Bool {
        let u = model.currentFolderInfo?.specialUse
        return u == .sent || u == .drafts
    }

    /// A row: a click selects `m`, a double-click opens it; drag and right-click act on `list`.
    func listRow(_ row: some View, open m: MessageSummary, list: [MessageSummary]) -> some View {
        row.contentShape(Rectangle())
            .onTapGesture { select(m) }
            .simultaneousGesture(TapGesture(count: 2).onEnded { openThread(m) })
            .draggable(MailDrag.payload(list)) { MailDragTag(count: list.count) }
            .contextMenu { MessageActions(list: list) }
    }

    /// The rows ↓ / ↑ step through, top to bottom as shown: a conversation, then its unfolded messages.
    typealias Stop = (key: String, message: MessageSummary)
    var stops: [Stop] {
        guard model.showsThreads else { return model.messages.filter { !model.foldedMention($0) }.map { (key: "m:" + $0.id, message: $0) } }
        return model.threads.flatMap { t -> [Stop] in
            let row: Stop = (key: "t:" + t.id, message: t.latest)
            guard t.count > 1, model.expandedThreads.contains(t.id) else { return [row] }
            return [row] + t.messages.reversed().map { (key: "m:" + $0.id, message: $0) }
        }
    }

    /// ↓ / ↑: selects and shows the next / previous row (a draft is only selected, not opened in the writer).
    /// Skimming this way marks nothing read: the reader's timer starts over with every step.
    func step(_ by: Int) {
        let rows = stops
        guard !rows.isEmpty else { return }
        let shown = model.selectedMessageIDs.count == 1 ? model.selectedMessageIDs.first : model.openSummary?.id
        let current = rows.firstIndex { $0.key == cursor && $0.message.id == shown } ?? rows.lastIndex { $0.message.id == shown }
        let next = current.map { min(max($0 + by, 0), rows.count - 1) } ?? 0
        guard next != current else { return }
        let row = rows[next]
        cursor = row.key
        scrollTarget = row.key
        model.selectedMessageIDs = [row.message.id]
        if !model.isEditableDraft(row.message) { Task { await model.open(row.message) } }
    }

    #if os(macOS)
    /// A plain-key shortcut in a text field that has the keyboard (also one that doesn't report typing): the field
    /// gets the key (`apply`), not the list. True when it did.
    func textFieldTakes(_ apply: (NSTextView) -> Void) -> Bool {
        guard AppModel.textHasKeyboard, let tv = NSApp.keyWindow?.firstResponder as? NSTextView else { return false }
        apply(tv)
        return true
    }
    #endif

    /// Double-click: the conversation in its own window (Mac).
    func openThread(_ m: MessageSummary) {
        if model.isEditableDraft(m) { return model.compose(.draft(m)) } // a draft opens in the writer, not a window
        #if os(macOS)
        openWindow(value: m)
        #endif
    }

    func select(_ m: MessageSummary) {
        model.havenQuestion = nil // picking a mail closes Haven's answer pane
        // Clicking a mail leaves the search field, so #, ⌘A and U act on mail again; a plain click selects just this one (not on the field's text).
        searchFocused = false
        model.typingInField = false
        #if os(macOS)
        if NSEvent.modifierFlags.contains(.command) {
            if model.selectedMessageIDs.contains(m.id) { model.selectedMessageIDs.remove(m.id) } else { model.selectedMessageIDs.insert(m.id) }
            return
        }
        // Shift-click: everything between the last selected message and this one.
        if NSEvent.modifierFlags.contains(.shift), let anchor = model.messages.firstIndex(where: { model.selectedMessageIDs.contains($0.id) }),
           let target = model.messages.firstIndex(where: { $0.id == m.id }) {
            let lastAnchor = model.messages.lastIndex(where: { model.selectedMessageIDs.contains($0.id) }) ?? anchor
            let range = target < anchor ? target...lastAnchor : anchor...target
            model.selectedMessageIDs = Set(model.messages[range].map(\.id))
            return
        }
        #endif
        model.selectedMessageIDs = [m.id]
        Task { await model.open(m) }
    }

    /// A thread's menu acts on every selected conversation when this one is part of the selection.
    func targets(_ t: MessageThread) -> [MessageSummary] {
        let sel = model.selectedMessageIDs
        guard t.messages.contains(where: { sel.contains($0.id) }) else { return model.actionable(t.messages) }
        return model.actionable(model.threads.filter { $0.messages.contains { sel.contains($0.id) } }.flatMap(\.messages))
    }

    func targets(_ m: MessageSummary) -> [MessageSummary] {
        model.selectedMessageIDs.contains(m.id) ? model.selectedMessages : [m]
    }
}

/// "No results" / "No messages" over an empty list (desktop and phone).
struct EmptyListNote: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        if model.messages.isEmpty && !model.isRefreshing { Text(model.isSearchActive ? String(localized: "No results") : String(localized: "No messages")).foregroundStyle(Slyy.muted) }
    }
}

/// Dragging mail onto a folder: the payload names every dragged message (a conversation, or the selection).
enum MailDrag {
    static func payload(_ list: [MessageSummary]) -> String { list.map(\.id).joined(separator: "\n") }
    static func ids(_ items: [String]) -> Set<String> {
        Set(items.flatMap { $0.split(separator: "\n").map(String.init) })
    }
}

/// The drag image: a small tag below and to the right of the pointer, so the folder under the pointer stays visible
/// (the whole row as drag image covered the sidebar).
struct MailDragTag: View {
    let count: Int
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "envelope.fill").font(.system(size: 10, weight: .semibold))
            if count > 1 { Text("\(count)").font(Slyy.mono(11)) }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 6)
        .frame(height: 18)
        .background(Slyy.accent)
        // Transparent room above and to the left: the pointer's tip stays free.
        .padding(.leading, 28)
        .padding(.top, 22)
        .padding(.trailing, 4)
        .padding(.bottom, 4)
    }
}

/// In search results: the messages below only mention the words in their text.
/// "Mentioned in the text": search hits only in the text, below the direct ones. A click folds / unfolds them.
struct MentionsDivider: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button { model.mentionsFolded.toggle() } label: {
            HStack(spacing: 6) {
                Image(systemName: model.mentionsFolded ? "chevron.right" : "chevron.down").font(.system(size: 10, weight: .semibold))
                Text("Mentioned in the text")
                Text("\(model.searchMentionIDs.count)").font(Slyy.mono(11))
                Spacer()
            }
            .font(Slyy.font(12)).foregroundStyle(Slyy.muted)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(model.mentionsFolded ? LocalizedStringKey("Show these results") : LocalizedStringKey("Hide these results"))
        .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 6)
        .bottomHairline()
    }
}

/// The actions on one or more messages, in one place for the right-click / long-press menu and the reader's ⋮ menu
/// (and the same labels and targets as the reader's action bar).
struct MessageActions: View {
    @Environment(AppModel.self) private var model
    @Environment(\.undoManager) private var undoManager
    let list: [MessageSummary]
    /// The one message's text when shown (the reader): Snooze… suggests the date it mentions at once.
    var parsed: ParsedMessage? = nil

    var body: some View {
        if list.contains(where: model.isInJunk) {
            Button("Not Junk") { Task { await model.notJunk(list) } }
            Divider()
        } else if model.junkFolder != nil {
            Button("Move to Junk") { Task { await model.junk(list) } }
        }
        Button(list.allSatisfy(\.isSeen) ? LocalizedStringKey("Mark as Unread") : "Mark as Read") { Task { await model.toggleFlag("\\Seen", for: list) } }
        Button(list.allSatisfy(\.isFlagged) ? LocalizedStringKey("Unflag") : "Flag") { Task { await model.toggleFlag("\\Flagged", for: list) } }
        Divider()
        Button("Archive") { Task { await model.archive(list) } }
        if list.contains(where: model.isSnoozed) {
            Button("Unsnooze") { Task { for s in list where model.isSnoozed(s) { await model.unsnooze(s) } } }
        } else {
            // One message: its whole conversation when the list shows conversations (else its row would stay).
            Button("Snooze…") {
                let only = list.count == 1 ? list.first : nil
                model.requestSnooze(only.map { model.snoozeTargets(for: $0) } ?? list,
                                    suggestion: only.flatMap { s in parsed.flatMap { model.dateMentions(for: s, parsed: $0).first } })
            }
        }
        // A task in the calendar to chase this mail later (one message, accounts with a calendar).
        if list.count == 1, let only = list.first, model.hasCalendar {
            Button("Follow up…") { model.requestFollowUp(only, parsed: parsed) }
        }
        Menu("Move to") {
            ForEach(model.moveTargets) { f in
                Button(f.pickerLabel) { Task { await model.move(list, to: f) } }
            }
        }
        if list.count == 1, let only = list.first {
            Button("Edit as New Message") { model.compose(.again(only)) }
            if let first = only.from.first {
                Button("Video call with \(first.display)") { model.call([first]) }
            }
        }
        Divider()
        Button("Move to Trash", role: .destructive) { Task { await model.delete(list, undo: undoManager) } }
    }
}

extension AppModel {
    /// Where messages can be moved: every selectable folder but the open one ("Move to" menus).
    var moveTargets: [IMAPFolder] { folders.filter { $0.isSelectable && $0.serverPath != currentFolder } }
}

extension IMAPFolder {
    /// Name in folder pickers: the name, the whole path only for a nested folder.
    var pickerLabel: String { depth > 0 ? path : name }
}

/// Attachment / replied / flagged as small icons, the same in message and conversation rows.
struct StatusIcons: View {
    var attachment = false, replied = false, flagged = false

    var body: some View {
        if attachment { Image(systemName: "paperclip").imageScale(.small).accessibilityLabel("Attachment") }
        if replied { Image(systemName: "arrowshape.turn.up.left").imageScale(.small).accessibilityLabel("Replied") }
        if flagged { Image(systemName: "flag.fill").imageScale(.small).foregroundStyle(Slyy.orange).accessibilityLabel("Flagged") }
    }
}

struct MessageRow: View {
    let message: MessageSummary
    var showRecipients = false
    var selected = false
    var phone = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(people)
                    .font(Slyy.font(phone ? 15 : 14, message.isSeen ? .regular : .semibold))
                    .lineLimit(1)
                Spacer(minLength: 6)
                Text(Self.shortDate(message.date))
                    .font(Slyy.font(12))
                    .foregroundStyle(selected ? Slyy.ink2 : Slyy.muted)
            }
            HStack(spacing: 6) {
                if message.isInvite { MonoTag(text: "INVITE") }
                Text(MessageBody.subjectLine(message.subject))
                    .font(Slyy.font(phone ? 15 : 14, message.isSeen ? .regular : .semibold))
                    .foregroundStyle(message.isSeen ? Slyy.ink2 : Slyy.ink)
                    .lineLimit(1)
            }
            if message.hasAttachments || message.isAnswered || message.isFlagged {
                HStack(spacing: 6) { StatusIcons(attachment: message.hasAttachments, replied: message.isAnswered, flagged: message.isFlagged) }
                .font(Slyy.font(13))
                .foregroundStyle(selected ? Slyy.ink2 : Slyy.muted)
            }
        }
        .mailRowChrome(unread: !message.isSeen, selected: selected, phone: phone)
    }

    var people: String {
        let list = showRecipients ? message.to : message.from
        let s = list.map(\.display).joined(separator: ", ")
        // Drafts and Sent show recipients: a draft not addressed yet has none (its From is always set).
        return s.isEmpty ? (showRecipients ? String(localized: "(no recipients)") : String(localized: "(unknown)")) : s
    }

    static func shortDate(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return d.formatted(date: .omitted, time: .shortened) }
        if cal.isDateInYesterday(d) { return String(localized: "Yesterday") }
        if let days = cal.dateComponents([.day], from: d, to: Date()).day, days < 7 { return d.formatted(.dateTime.weekday(.wide)) }
        return d.formatted(.dateTime.day().month(.twoDigits))
    }
}

/// iPhone inbox (M1): header, search, next-event banner, list; tapping opens the message.
struct PhoneInboxView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.undoManager) private var undoManager
    /// Select mode: ids of threads (threaded view) or messages.
    @State private var selection: Set<String> = []
    @State private var selecting = false

    var selectedList: [MessageSummary] {
        if model.showsThreads {
            return model.actionable(model.threads.filter { selection.contains($0.id) }.flatMap(\.messages))
        }
        return model.messages.filter { selection.contains($0.id) }
    }

    /// Select mode actions at the bottom (iOS Mail style).
    var bulkBar: some View {
        let list = selectedList
        return HStack(spacing: 0) {
            bulkButton(list.allSatisfy(\.isSeen) && !list.isEmpty ? "Unread" : "Read", icon: "envelope.badge") { await model.toggleFlag("\\Seen", for: list) }
            bulkButton(list.allSatisfy(\.isFlagged) && !list.isEmpty ? "Unflag" : "Flag", icon: "flag") { await model.toggleFlag("\\Flagged", for: list) }
            Menu {
                ForEach(model.moveTargets) { f in
                    Button(f.pickerLabel) { Task { await model.move(list, to: f); endSelecting() } }
                }
            } label: {
                VStack(spacing: 3) { Image(systemName: "folder"); Text("Move").font(Slyy.font(11)) }.frame(maxWidth: .infinity, minHeight: 50)
            }
            .disabled(list.isEmpty)
            bulkButton("Archive", icon: "archivebox") { await model.archive(list); endSelecting() }
            bulkButton("Delete", icon: "trash", role: .destructive) { await model.delete(list, undo: undoManager); endSelecting() }
        }
        .foregroundStyle(Slyy.ink)
        .background(Color.white)
        .overlay(alignment: .top) { Rectangle().fill(Slyy.line).frame(height: 1) }
    }

    func bulkButton(_ title: LocalizedStringKey, icon: String, role: ButtonRole? = nil, action: @escaping () async -> Void) -> some View {
        Button(role: role) { Task { await action() } } label: {
            VStack(spacing: 3) { Image(systemName: icon); Text(title).font(Slyy.font(11)) }
                .frame(maxWidth: .infinity, minHeight: 50)
                .foregroundStyle(role == .destructive ? Slyy.danger : Slyy.ink)
        }
        .buttonStyle(.plain)
        .disabled(selection.isEmpty)
    }

    func endSelecting() {
        selection = []
        selecting = false
    }

    var nextEvent: CalendarEvent? {
        let now = Date()
        return model.visibleEvents.first { !$0.isAllDay && $0.end > now && $0.start < now.addingTimeInterval(3 * 3600) }
    }

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            HStack {
                Menu {
                    ForEach(model.folders.filter(\.isSelectable)) { f in
                        Button(f.pickerLabel) { model.select(.folder(f.serverPath)) }
                    }
                    if model.accounts.count > 1 {
                        // iPhone account switcher: the other accounts, with their unread mail.
                        Section("Accounts") {
                            ForEach(model.accounts) { a in
                                Button {
                                    Task { await model.switchAccount(a.id) }
                                } label: {
                                    let n = model.otherUnread[a.id] ?? 0
                                    if a.id == model.account?.id {
                                        Label(model.label(of: a), systemImage: "checkmark")
                                    } else {
                                        Text(n > 0 ? "\(model.label(of: a)) (\(n))" : model.label(of: a))
                                    }
                                }
                                .disabled(a.id == model.account?.id)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 8) {
                        Circle().fill(model.account.map { model.color(of: $0) } ?? Slyy.accent).frame(width: 14, height: 14)
                        Text(model.currentFolderInfo?.name ?? String(localized: "Inbox")).font(Slyy.font(20, .bold))
                        Image(systemName: "chevron.down").font(.system(size: 11, weight: .semibold)).foregroundStyle(Slyy.muted)
                    }
                    .foregroundStyle(Slyy.ink)
                }
                Spacer()
                if selecting {
                    Text("\(selection.count) selected").font(Slyy.font(14)).foregroundStyle(Slyy.muted)
                    Button("Done") { endSelecting() }
                        .buttonStyle(SlyyOutlineButtonStyle(strong: true))
                } else {
                    Button("Select") { selecting = true }
                        .buttonStyle(.plain)
                        .font(Slyy.font(15))
                        .frame(minHeight: 44)
                        .disabled(model.messages.isEmpty)
                    IconOutlineButton(icon: SlyyIcon.video, label: "Meet now", size: 44) { model.meetNow() }
                    Button { model.compose(.new) } label: {
                        Image(systemName: SlyyIcon.compose).foregroundStyle(.white).frame(width: 44, height: 44).background(Slyy.ink)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("New message")
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 8)
            .padding(.bottom, 8)

            TextField("Search", text: $model.searchText)
                .textFieldStyle(SlyyFieldStyle())
                .font(Slyy.bodyPhone)
                .onSubmit { Task { await model.search() } }
                .onChange(of: model.searchText) { _, _ in model.searchTextChanged() }
                .padding(.horizontal, 18)
                .padding(.bottom, 10)

            if let e = nextEvent {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(e.start > Date() ? String(localized: "Next · in \(Int(e.start.timeIntervalSinceNow / 60) + 1) min") : String(localized: "Now"))
                            .font(Slyy.font(11, .medium))
                            .tracking(0.66)
                            .textCase(.uppercase)
                            .foregroundStyle(Slyy.ink2)
                        Text("\(e.summary), \(e.start.formatted(date: .omitted, time: .shortened))").font(Slyy.font(15, .semibold)).lineLimit(1)
                    }
                    Spacer()
                    if let v = e.videoURL {
                        Button("Join") { model.join(v) }
                            .buttonStyle(.slyyAccent(height: 32))
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(Slyy.tint)
                .padding(.horizontal, 18)
                .padding(.bottom, 12)
            }

            List(selection: $selection) {
                if model.showsThreads {
                    ForEach(model.threads) { t in
                        NavigationLink(value: t.latest) {
                            ThreadRow(thread: t, mine: model.account?.myAddresses ?? [], phone: true)
                        }
                        .modifier(PhoneRow(list: model.actionable(t.messages)))
                        .tag(t.id)
                    }
                } else {
                    let mentionID = model.firstMentionID
                    ForEach(model.messages) { m in
                        if m.id == mentionID { MentionsDivider().listRowSeparator(.hidden) }
                        if !model.foldedMention(m) {
                            NavigationLink(value: m) {
                                MessageRow(message: m, showRecipients: false, phone: true)
                            }
                            .modifier(PhoneRow(list: [m]))
                            .tag(m.id)
                        }
                    }
                }
                if model.canLoadMore && !selecting {
                    Button("Load more") { Task { await model.loadMore() } }
                        .buttonStyle(.slyyOutline)
                        .padding(12)
                        .frame(maxWidth: .infinity)
                        .listRowSeparator(.hidden)
                        .onAppear { Task { await model.loadMore() } }
                }
            }
            .listStyle(.plain)
            #if os(iOS)
            .environment(\.editMode, Binding(get: { selecting ? .active : .inactive }, set: { selecting = $0.isEditing }))
            #endif
            .overlay(alignment: .top) { Rectangle().fill(Slyy.line).frame(height: 1) }
            .overlay { EmptyListNote() }
            .refreshable { await model.refresh() }
            if selecting { bulkBar }
        }
        .background(Color.white)
        #if os(iOS)
        .toolbar(.hidden, for: .navigationBar)
        #endif
        .navigationDestination(for: MessageSummary.self) { m in
            MessageDetailView()
                .task { model.selectedMessageIDs = [m.id]; await model.open(m) }
        }
    }
}

/// One conversation in the list: participants, base subject, message count, unread dot.
struct ThreadRow: View {
    let thread: MessageThread
    var mine: Set<String> = []
    var showRecipients = false
    var selected = false
    var phone = false
    var expanded = false
    /// Replies waiting to go out (Send later, send delay): a clock in the row, a row each when unfolded.
    var queued = 0
    var onToggle: (() -> Void)? = nil

    var body: some View {
        if thread.count + queued == 1 {
            MessageRow(message: thread.latest, showRecipients: showRecipients, selected: selected, phone: phone)
        } else {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if let onToggle {
                        Button(action: onToggle) {
                            Image(systemName: expanded ? "chevron.down" : "chevron.right")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Slyy.ink2)
                                .frame(width: 16, height: 16)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(expanded ? "Fold conversation" : "Unfold conversation")
                    }
                    Text(thread.participants(mine: mine).map { $0 == "Me" ? String(localized: "Me") : $0 }.joined(separator: ", "))
                        .font(Slyy.font(phone ? 15 : 14, thread.unreadCount > 0 ? .semibold : .regular))
                        .lineLimit(1)
                    Text("\(thread.count + queued)")
                        .font(Slyy.mono(10))
                        .foregroundStyle(Slyy.ink2)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .hairlineBorder(Slyy.lineStrong)
                    Spacer(minLength: 6)
                    Text(MessageRow.shortDate(thread.date))
                        .font(Slyy.font(12))
                        .foregroundStyle(selected ? Slyy.ink2 : Slyy.muted)
                }
                HStack(spacing: 6) {
                    if thread.isInvite { MonoTag(text: "INVITE") }
                    Text(MessageBody.displaySubject(thread.subject))
                        .font(Slyy.font(phone ? 15 : 14, thread.unreadCount > 0 ? .semibold : .regular))
                        .foregroundStyle(thread.unreadCount > 0 ? Slyy.ink : Slyy.ink2)
                        .lineLimit(1)
                }
                HStack(spacing: 6) {
                    StatusIcons(attachment: thread.hasAttachments, replied: thread.messages.contains(where: \.isAnswered), flagged: thread.isFlagged)
                    Text(thread.unreadCount > 0 ? String(localized: "\(thread.unreadCount) unread · \(thread.count) messages") : String(localized: "\(thread.count) messages"))
                    if queued > 0 {
                        Label { Text("· \(queued) scheduled") } icon: { Image(systemName: "clock") }
                            .labelStyle(.titleAndIcon)
                            .help("A reply waits to be sent (Send later)")
                    }
                }
                .font(Slyy.font(13))
                .foregroundStyle(selected ? Slyy.ink2 : Slyy.muted)
            }
            .mailRowChrome(unread: thread.unreadCount > 0, selected: selected, phone: phone)
        }
    }
}

extension View {
    /// A message or conversation row: unread dot on the left, padding, selection tint, hairline below.
    func mailRowChrome(unread: Bool, selected: Bool, phone: Bool) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Circle().fill(unread ? Slyy.accent : Color.clear).frame(width: 8, height: 8).padding(.top, 6)
            self
        }
        .padding(.horizontal, phone ? 18 : 16)
        .padding(.vertical, 12)
        .background(selected ? Slyy.tint : Color.white)
        .bottomHairline()
        .accessibilityElement(children: .combine)
    }
}

/// A reply of this conversation still waiting to go out: a subtle clock, when it goes, Stop send (keeps it in Drafts).
struct QueuedChildRow: View {
    @Environment(AppModel.self) private var model
    let pending: AppModel.PendingSend

    var body: some View {
        // Each second only for the send-delay countdown; Send Later shows a fixed day and time.
        TimelineView(.periodic(from: .now, by: pending.draft.sendAt == nil ? 1 : 60)) { ctx in
            HStack(spacing: 8) {
                Image(systemName: "clock").font(.system(size: 11))
                Text("Me").font(Slyy.font(13))
                Spacer(minLength: 6)
                Text(pending.draft.sendAt == nil ? LocalizedStringKey("Sending in \(pending.secondsLeft(at: ctx.date)) s") : "Sends \(SnoozeFormat.dayTime(pending.due))")
                    .font(Slyy.font(12))
                Button("Stop send") { Task { await model.stopSend(pending.id) } }
                    .buttonStyle(.plain)
                    .font(Slyy.font(12, .semibold))
                    .foregroundStyle(Slyy.accent)
            }
        }
        .foregroundStyle(Slyy.muted)
        .padding(.leading, 44)
        .padding(.trailing, 16)
        .padding(.vertical, 8)
        .background(Slyy.sidebar)
        .bottomHairline()
        .help("Waits to be sent; Stop send keeps it in Drafts")
    }
}

/// One message under an unfolded conversation in the list.
struct ThreadChildRow: View {
    let message: MessageSummary
    var mine = false
    var selected = false

    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(message.isSeen ? Color.clear : Slyy.accent).frame(width: 6, height: 6)
            Text(mine ? String(localized: "Me") : (message.from.first?.display ?? "?"))
                .font(Slyy.font(13, message.isSeen ? .regular : .semibold))
                .lineLimit(1)
            StatusIcons(attachment: message.hasAttachments, replied: message.isAnswered, flagged: message.isFlagged).foregroundStyle(Slyy.muted)
            Spacer(minLength: 6)
            Text(MessageRow.shortDate(message.date)).font(Slyy.font(12)).foregroundStyle(Slyy.muted)
        }
        .padding(.leading, 44)
        .padding(.trailing, 16)
        .padding(.vertical, 8)
        .background(selected ? Slyy.tint : Slyy.sidebar)
        .bottomHairline()
        .accessibilityElement(children: .combine)
    }
}

/// One row of the iPhone list: flush layout, swipe actions, long-press menu.
struct PhoneRow: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.undoManager) private var undoManager
    let list: [MessageSummary]

    func body(content: Content) -> some View {
        let seen = list.allSatisfy(\.isSeen)
        let flagged = list.allSatisfy(\.isFlagged)
        content
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.white)
            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                Button { Task { await model.toggleFlag("\\Seen", for: list) } } label: {
                    Label(seen ? "Unread" : "Read", systemImage: seen ? "envelope.badge" : "envelope.open")
                }
                .tint(Slyy.accent)
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                Button(role: .destructive) { Task { await model.delete(list, undo: undoManager) } } label: { Label("Delete", systemImage: "trash") }
                Button { Task { await model.archive(list) } } label: { Label("Archive", systemImage: "archivebox") }
                    .tint(Slyy.ink2)
                Button { Task { await model.toggleFlag("\\Flagged", for: list) } } label: {
                    Label(flagged ? "Unflag" : "Flag", systemImage: flagged ? "flag.slash" : "flag")
                }
                .tint(.orange)
            }
            .contextMenu { MessageActions(list: list) }
    }
}
