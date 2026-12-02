import SwiftUI
import SlyyMailKit

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @State private var newFolderName = ""
    @State private var showNewFolder = false
    /// Folded sidebar sections (click the heading or the chevron), remembered on this device.
    @AppStorage("sidebar.fold.mail") private var foldMail = false
    @AppStorage("sidebar.fold.folders") private var foldFolders = false
    @AppStorage("sidebar.fold.calendar") private var foldCalendar = false
    @State private var renaming: IMAPFolder?
    /// The folder under the pointer while mail is dragged (highlighted, so the drop is precise).
    @State private var dropTarget: String?
    @State private var renameText = ""
    @State private var showSettings = false
    /// The account switcher (popover over the account row).
    @State private var showAccounts = false
    @State private var addingAccount = false
    #if os(macOS)
    @Environment(\.openSettings) private var openSettings
    #endif

    var specialFolders: [IMAPFolder] {
        model.folders.filter { $0.isSelectable && $0.specialUse != nil && $0.specialUse != .all && $0.specialUse != .flagged }
    }

    var customFolders: [IMAPFolder] {
        model.folders.filter { $0.isSelectable && $0.specialUse == nil }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SlyyLogo()
                .padding(.horizontal, 6)
                #if os(macOS)
                .padding(.top, 22) // room for the window buttons (hidden title bar)
                #endif
            if model.sidebarSelection == .calendar {
                Button { model.newEvent(at: nil) } label: {
                    Label("New event", systemImage: "plus")
                }
                .buttonStyle(.slyyPrimary(fullWidth: true))
            } else {
                Button { model.compose(.new) } label: {
                    Label("New message", systemImage: SlyyIcon.compose)
                }
                .buttonStyle(.slyyPrimary(fullWidth: true))
            }
            // Agenda (#195) instead of Meet now, which stays in File ▸ Meet Now (⌥⌘J) and the Calendar header.
            Button { model.toggleAgenda() } label: {
                HStack(spacing: 8) {
                    Image(systemName: "checklist").font(.system(size: 14))
                    Text("Agenda").font(Slyy.font(14, .semibold))
                    Spacer(minLength: 4)
                    #if os(macOS)
                    Text(verbatim: "\u{21E7}\u{2318}A").font(Slyy.mono(10)).foregroundStyle(Slyy.muted)
                    #endif
                }
                .foregroundStyle(Slyy.ink)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, minHeight: 40)
                .background(model.agendaShown ? Slyy.panel : Color.white)
                .overlay(Rectangle().stroke(Slyy.lineStrong, lineWidth: 1))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Agenda: what needs you now (⇧⌘A)")

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    section("Mail", folded: $foldMail) {
                        ForEach(specialFolders) { folderRow($0) }
                    }
                    if !customFolders.isEmpty {
                        section("Folders", folded: $foldFolders) {
                            ForEach(customFolders) { folderRow($0) }
                        }
                    }
                    // Calendar and Contacts under a hairline, no heading (#199); its chevron folds them.
                    VStack(alignment: .leading, spacing: 1) {
                        Button { foldCalendar.toggle() } label: {
                            HStack(spacing: 6) {
                                Rectangle().fill(Slyy.line).frame(height: 1)
                                foldChevron(foldCalendar)
                            }
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(foldCalendar ? LocalizedStringKey("Show Calendar and Contacts") : "Hide Calendar and Contacts")
                        if !foldCalendar {
                        Button { model.select(.calendar) } label: {
                            HStack {
                                Text("Calendar")
                                Spacer()
                                if let next = nextEvent {
                                    Text("Next \(next.start.formatted(date: .omitted, time: .shortened))")
                                        .font(Slyy.font(12))
                                        .foregroundStyle(Slyy.muted)
                                }
                            }
                        }
                        .buttonStyle(SlyyRowButtonStyle(selected: model.sidebarSelection == .calendar))
                        if model.sidebarSelection == .calendar {
                            if model.showsAccountTags {
                                // Several accounts: their calendars grouped under each account, which has its own switch.
                                ForEach(model.calendarAccounts) { a in calendarAccountGroup(a) }
                            } else {
                                ForEach(model.calendars) { c in calendarRow(c) }
                            }
                        }
                        // Address books on the same DAV servers as the calendars (SOGo, Radicale, …), of every account.
                        if model.hasContacts {
                            Button { model.select(.contacts) } label: {
                                HStack {
                                    Text("Contacts")
                                    Spacer()
                                    if let count = model.contactsCount {
                                        Text("\(count)")
                                            .font(Slyy.mono(11))
                                            .foregroundStyle(Slyy.muted)
                                    }
                                }
                            }
                            .buttonStyle(SlyyRowButtonStyle(selected: model.sidebarSelection == .contacts))
                        }
                        }
                    }
                }
            }

            Spacer(minLength: 0)
            if model.passwordRejected {
                // The server refused the stored password: say so here, not silently fail to fetch.
                Button { model.askPassword = true } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Slyy.danger)
                        Text("Password rejected · Enter new password").underline()
                    }
                    .font(Slyy.font(13, .semibold))
                    .foregroundStyle(Slyy.danger)
                    .padding(.horizontal, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("The mail server refused your password. It was probably changed elsewhere.")
            }
            PendingSendBar()
            if let others = model.otherUnreadSummary {
                // Unread mail in the accounts not shown: a click opens the switcher.
                Button { showAccounts = true } label: {
                    HStack(spacing: 6) {
                        Circle().fill(Slyy.accent).frame(width: 6, height: 6)
                        Text(others).lineLimit(1)
                    }
                    .font(Slyy.font(12))
                    .foregroundStyle(Slyy.muted)
                    .padding(.horizontal, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Switch accounts")
            }
            accountFooter
        }
        .font(Slyy.body)
        .foregroundStyle(Slyy.ink)
        .padding(.horizontal, 12)
        .padding(.vertical, 16)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Slyy.sidebar)
        .alert("New Folder", isPresented: $showNewFolder) {
            TextField("Name", text: $newFolderName)
            Button("Create") { let n = newFolderName; newFolderName = ""; Task { await model.createFolder(n) } }
            Button("Cancel", role: .cancel) { newFolderName = "" }
        }
        .alert("Rename Folder", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $renameText)
            Button("Rename") { if let f = renaming { let n = renameText; Task { await model.renameFolder(f, to: n) } }; renaming = nil }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
        #if os(iOS)
        .sheet(isPresented: $showSettings) {
            NavigationStack { SettingsView() }
                .environment(model)
        }
        // iPad: "Fix" in the connection checklist opens Settings on the section asked for.
        .onChange(of: model.settingsRequest) { _, request in if request != nil && !showSettings { showSettings = true } }
        #endif
        .sheet(isPresented: $addingAccount) {
            AccountSetupView(adding: true).environment(model)
        }
    }

    /// Mac: the Settings window (same as ⌘,), resizable; iPad: a sheet. `section` opens it on that section.
    func openSettingsWindow(_ section: SettingsSection? = nil) {
        model.settingsRequest = section
        #if os(macOS)
        openSettings()
        #else
        showSettings = true
        #endif
    }

    var nextEvent: CalendarEvent? {
        model.visibleEvents.first { $0.start > Date() && !$0.isAllDay }
    }

    /// One calendar's switch: its colour and name.
    func calendarRow(_ c: CalDAVCalendar) -> some View {
        CalendarToggle(calendar: c) {
            HStack(spacing: 8) {
                Rectangle().fill(Color(hex: c.color) ?? Slyy.accent).frame(width: 10, height: 10)
                Text(c.name).lineLimit(1)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 2)
    }

    /// An account in the calendar list: its colour dot, label and switch (off hides all its calendars), a quiet
    /// warning when its calendar could not be loaded, then its calendars.
    func calendarAccountGroup(_ a: AccountSettings) -> some View {
        let on = !model.hiddenCalendarAccounts.contains(a.id)
        let name = model.label(of: a)
        return VStack(alignment: .leading, spacing: 1) {
            Toggle(isOn: Binding(get: { on }, set: { model.setCalendarAccount(a.id, shown: $0) })) {
                HStack(spacing: 6) {
                    Circle().fill(model.color(of: a)).frame(width: 8, height: 8)
                    Text(name).font(Slyy.font(13, .semibold)).lineLimit(1)
                    if let error = model.calendarErrors[a.id] {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 10))
                            .foregroundStyle(Slyy.orange)
                            .help(String(localized: "The calendar of \(name) could not be loaded: \(error)"))
                            .accessibilityLabel(String(localized: "The calendar of \(name) could not be loaded: \(error)"))
                    }
                }
            }
            .toggleStyle(SlyyCheckboxStyle())
            .padding(.horizontal, 8)
            .padding(.top, 6)
            .padding(.bottom, 2)
            .help(on ? String(localized: "Hide all calendars of \(name)") : String(localized: "Show the calendars of \(name)"))
            ForEach(model.calendars.filter { $0.accountID == a.id }) { c in
                calendarRow(c).padding(.leading, 14)
            }
            .disabled(!on)
            .opacity(on ? 1 : 0.45)
        }
    }

    /// A sidebar section; a click on its heading folds or unfolds it (remembered on this device).
    @ViewBuilder
    func section<Content: View>(_ title: LocalizedStringKey, folded: Binding<Bool>, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Button { folded.wrappedValue.toggle() } label: {
                HStack {
                    SectionLabel(title)
                    Spacer()
                    foldChevron(folded.wrappedValue)
                }
                .padding(.horizontal, 8).padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if !folded.wrappedValue { content() }
        }
    }

    func foldChevron(_ folded: Bool) -> some View {
        Image(systemName: folded ? "chevron.right" : "chevron.down")
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(Slyy.muted)
            .accessibilityLabel(folded ? LocalizedStringKey("Unfold") : "Fold")
    }

    func folderRow(_ f: IMAPFolder) -> some View {
        let selected = model.sidebarSelection == .folder(f.serverPath)
        let count = model.sidebarCount(f)
        return Button { model.select(.folder(f.serverPath)) } label: {
            HStack {
                Text(f.name)
                    .fontWeight(selected ? .semibold : .regular)
                    .lineLimit(1)
                    .padding(.leading, CGFloat(f.specialUse == nil ? f.depth * 12 : 0))
                Spacer()
                if count > 0 {
                    Text("\(count)")
                        .font(Slyy.mono(11))
                        .foregroundStyle(f.specialUse == .inbox ? Slyy.accent : Slyy.muted)
                }
            }
        }
        .buttonStyle(SlyyRowButtonStyle(selected: selected))
        .overlay {
            if dropTarget == f.serverPath {
                Rectangle().fill(Slyy.accent.opacity(0.12)).overlay(Rectangle().stroke(Slyy.accent, lineWidth: 1.5)).allowsHitTesting(false)
            }
        }
        .contextMenu {
            if f.specialUse == nil {
                Button("Rename…") { renaming = f; renameText = f.name }
                Button("Delete Folder", role: .destructive) { Task { await model.deleteFolder(f) } }
            }
            Button("New Folder…") { showNewFolder = true }
        }
        .dropDestination(for: String.self) { items, _ in
            dropTarget = nil
            let ids = MailDrag.ids(items)
            let list = model.messages.filter { ids.contains($0.id) && $0.folder != f.serverPath }
            guard !list.isEmpty else { return false }
            Task { await model.move(list, to: f) }
            return true
        } isTargeted: { over in
            if over { dropTarget = f.serverPath } else if dropTarget == f.serverPath { dropTarget = nil }
        }
    }

    var accountName: String {
        guard let a = model.account else { return "" }
        return a.displayName.isEmpty ? a.email : a.displayName
    }

    /// The shown account (avatar with its colour dot, name, address, sync state): a click opens the account switcher;
    /// the gear opens Settings.
    var accountFooter: some View {
        HStack(spacing: 6) {
            Button { showAccounts.toggle() } label: {
                HStack(spacing: 10) {
                    InitialsAvatar(name: accountName)
                        .overlay(alignment: .bottomTrailing) {
                            if let a = model.account {
                                Circle().fill(model.color(of: a)).frame(width: 10, height: 10)
                                    .overlay(Circle().stroke(Color.white, lineWidth: 2))
                                    .offset(x: 2, y: 2)
                            }
                        }
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 4) {
                            Text(model.accounts.count > 1 ? (model.account.map { model.label(of: $0) } ?? accountName) : accountName)
                                .font(Slyy.font(13, .semibold))
                                .lineLimit(1)
                            Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Slyy.muted)
                        }
                        HStack(spacing: 5) {
                            Circle().fill(model.passwordRejected ? Slyy.danger : model.isRefreshing ? Slyy.orange : Color(rgb: 0x1F9D55)).frame(width: 6, height: 6)
                            Text(model.account?.email ?? "")
                                .font(Slyy.font(12))
                                .foregroundStyle(Slyy.muted)
                                .lineLimit(1)
                        }
                        .help(model.isRefreshing ? String(localized: "Syncing") : String(localized: "Synced"))
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Switch accounts")
            .popover(isPresented: $showAccounts, arrowEdge: .top) {
                AccountSwitcher(
                    add: { showAccounts = false; addingAccount = true },
                    manage: { showAccounts = false; openSettingsWindow(.accounts) },
                    close: { showAccounts = false }
                )
                .environment(model)
            }
            Button { openSettingsWindow() } label: {
                Image(systemName: "gearshape").foregroundStyle(Slyy.muted).padding(4).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Account settings")
        }
        .padding(.top, 10)
        .padding(.horizontal, 6)
        .overlay(alignment: .top) { Rectangle().fill(Slyy.line).frame(height: 1) }
    }
}

/// The account switcher: every account with its colour, name, address and unread mail; Add account…, Manage accounts….
struct AccountSwitcher: View {
    @Environment(AppModel.self) private var model
    let add: () -> Void
    let manage: () -> Void
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            SectionLabel("Accounts").padding(.horizontal, 8).padding(.bottom, 4)
            ForEach(Array(model.accounts.enumerated()), id: \.element.id) { i, a in
                let shown = a.id == model.account?.id
                let unread = shown ? model.inboxUnread : (model.otherUnread[a.id] ?? 0)
                Button {
                    close()
                    Task { await model.switchAccount(a.id) }
                } label: {
                    HStack(spacing: 10) {
                        Circle().fill(model.color(of: a)).frame(width: 10, height: 10)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(model.label(of: a)).font(Slyy.font(13, shown ? .semibold : .regular)).lineLimit(1)
                            Text(a.email).font(Slyy.font(12)).foregroundStyle(Slyy.muted).lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        if unread > 0 {
                            Text("\(unread)").font(Slyy.mono(11)).foregroundStyle(shown ? Slyy.accent : Slyy.muted)
                        }
                        #if os(macOS)
                        if i < 9 {
                            Text("\u{2303}\u{2318}\(i + 1)").font(Slyy.font(11)).foregroundStyle(Slyy.muted)
                        }
                        #endif
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(SlyyRowButtonStyle(selected: shown))
                .accessibilityAddTraits(shown ? .isSelected : [])
            }
            Divider().padding(.vertical, 4)
            Button(action: add) { Label("Add account…", systemImage: "plus").frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle()) }
                .buttonStyle(SlyyRowButtonStyle())
            Button(action: manage) { Label("Manage accounts…", systemImage: "gearshape").frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle()) }
                .buttonStyle(SlyyRowButtonStyle())
        }
        .font(Slyy.body)
        .foregroundStyle(Slyy.ink)
        .padding(10)
        .frame(width: 300)
        .background(Color.white)
    }
}

extension Color {
    /// "#RRGGBB" or "#RRGGBBAA" (as CalDAV servers store calendar colours).
    init?(hex: String?) {
        guard var s = hex?.trimmingCharacters(in: .whitespaces), s.hasPrefix("#") else { return nil }
        s.removeFirst()
        guard s.count == 6 || s.count == 8, let v = UInt64(s, radix: 16) else { return nil }
        let rgb = s.count == 8 ? v >> 8 : v
        self.init(red: Double((rgb >> 16) & 0xFF) / 255, green: Double((rgb >> 8) & 0xFF) / 255, blue: Double(rgb & 0xFF) / 255)
    }
}

/// Mails waiting for their send delay, one row each: the seconds left, the subject and Stop send (keeps that mail in
/// Drafts). In the sidebar (Mac, iPad) and, with `phone`, above the iPhone's tab bar.
struct PendingSendBar: View {
    @Environment(AppModel.self) private var model
    var phone = false

    var body: some View {
        if !model.pendingSends.isEmpty {
            // Each second only while a send-delay countdown shows; Send Later rows show a fixed day and time.
            TimelineView(.periodic(from: .now, by: model.pendingSends.contains { $0.draft.sendAt == nil } ? 1 : 60)) { ctx in
                VStack(spacing: phone ? 6 : 2) {
                    ForEach(model.pendingSends) { p in row(p, now: ctx.date) }
                }
            }
            .padding(.horizontal, phone ? 16 : 6)
            .padding(.vertical, 6)
            .background(phone ? Color.white : Color.clear)
            .overlay(alignment: .top) { if phone { Rectangle().fill(Slyy.line).frame(height: 1) } }
        }
    }

    func row(_ p: AppModel.PendingSend, now: Date) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(p.draft.sendAt == nil ? LocalizedStringKey("Sending in \(p.secondsLeft(at: now)) s") : "Sends \(SnoozeFormat.dayTime(p.due))")
                    .font(Slyy.font(phone ? 14 : 13))
                    .foregroundStyle(Slyy.muted)
                Text(p.draft.subject.isEmpty ? String(localized: "(no subject)") : p.draft.subject)
                    .font(Slyy.font(12))
                    .foregroundStyle(Slyy.muted)
            }
            .lineLimit(1)
            Spacer(minLength: 4)
            Button("Stop send") { Task { await model.stopSend(p.id) } }
                .buttonStyle(.plain)
                .font(Slyy.font(phone ? 14 : 13, .semibold))
                .foregroundStyle(Slyy.accent)
                .help("Keep this mail in Drafts instead of sending it")
        }
    }
}
