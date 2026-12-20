import SwiftUI
import SlyyMailKit
import UniformTypeIdentifiers

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        @Bindable var model = model
        Group { if model.account == nil { AccountSetupView() } else if sizeClass == .compact { PhoneShell() } else { DesktopShell() } }
        .font(Slyy.body).foregroundStyle(Slyy.ink).tint(Slyy.accent).background(Color.white).preferredColorScheme(.light)
        .onChange(of: sizeClass == .compact, initial: true) { _, compact in model.compactLayout = compact }
        .alert("Mails to attendees not sent", isPresented: Binding(get: { model.unsentNotices != nil }, set: { if !$0 { model.unsentNotices = nil } })) {
            Button("Send Again") { Task { await model.sendUnsentNotices() } }
            Button("Not Now", role: .cancel) { model.unsentNotices = nil }
        } message: { Text(model.unsentNotices?.failure.localizedDescription ?? "") }
        .alert(model.errorTitle.map(Text.init) ?? Text("Something went wrong"), isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil; model.errorTitle = nil } })) {
            Button("OK", role: .cancel) { model.errorMessage = nil; model.errorTitle = nil }
        } message: { Text(model.errorMessage ?? "") }
        .sheet(isPresented: $model.askPassword, onDismiss: { model.passwordFor = nil }) { NewPasswordView().environment(model) }
        // A settings file (#200): opened, AirDropped or picked. Closing the sheet shows the imported account.
        .sheet(item: $model.importRequest, onDismiss: { Task { await model.finishImport() } }) { request in
            ImportSettingsView(request: request).environment(model)
        }.fileImporter(isPresented: $model.pickSettingsFile, allowedContentTypes: [.slyySettings]) { result in
            if case .success(let url) = result { model.openSettingsFile(url) }
        }
        #if os(macOS)
        .sheet(isPresented: $model.showExport) { ExportSettingsView().environment(model) }
        #endif
        .sheet(item: $model.composeDraft, onDismiss: { model.openNextRecovered() }) { draft in
            ComposeView(draft: draft).environment(model)
        }.sheet(item: $model.editingEvent) { event in
            EventEditorView(event: event).environment(model)
        }
        // "Snooze…" from a message menu: when should it come back?
        .sheet(item: $model.snoozeRequest) { request in
            SnoozePicker(messages: request.messages, suggestion: request.suggestion) { model.snoozeRequest = nil }
                .environment(model).presentationDetents([.large])
        }
        // "Follow up…" from a message menu: when, and what.
        .sheet(item: $model.followUpRequest) { request in
            FollowUpPicker(request: request) { model.followUpRequest = nil }.environment(model).presentationDetents([.large])
        }
        #if os(macOS)
        // New messages open in their own resizable windows.
        .onAppear { model.openComposeWindow = { id in openWindow(id: "compose", value: id) } }.onChange(of: model.videoCall) { _, url in
            if let url {
                openWindow(value: url)
                model.videoCall = nil
            }
        }
        #else
        .fullScreenCover(isPresented: Binding(get: { model.videoCall != nil }, set: { if !$0 { model.videoCall = nil } })) {
            if let url = model.videoCall {
                VideoCallView(url: url).environment(model)
            }
        }
        #endif
    }
}

/// Mac and iPad: sidebar | list | reader (mail), sidebar | calendar | details (calendar) or sidebar | contacts | contact.
struct DesktopShell: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 0) {
            SidebarView().frame(width: 232).trailingHairline()
            if model.sidebarSelection == .calendar {
                // Narrow window: the column slides over the calendar instead of pushing the content past the edges.
                CalendarView().frame(maxWidth: .infinity, maxHeight: .infinity).overlay(alignment: .trailing) {
                    if model.sidePanel == .overlay { sideColumnOverlay }
                }
                if model.sidePanel == .docked {
                    sideColumn.overlay(alignment: .leading) { Rectangle().fill(Slyy.line).frame(width: 1) }
                }
            } else if model.sidebarSelection == .contacts {
                ContactListView().frame(minWidth: 300, idealWidth: 370, maxWidth: 400)
                    .clipped() // nothing in the list may draw over the sidebar
                    .trailingHairline()
                ContactDetailPane().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                MessageListView().frame(minWidth: 300, idealWidth: 370, maxWidth: 400).trailingHairline()
                if let q = model.havenQuestion {
                    HavenAnswerView(question: q).id(q).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    MessageDetailView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }.background(Color.white).animation(.easeOut(duration: 0.2), value: model.sidePanel)
        .background {
            // C calendar (Month), M mail, N contacts: anywhere in the main window, no modifier (a field keeps its letter).
            ForEach(AppModel.sectionKeys.keys.sorted(), id: \.self) { k in
                letterKey("", k, typing: model.typingInField) { model.showSection(AppModel.sectionKeys[k]!) }
            }
        }
        .onGeometryChange(for: Bool.self) { $0.size.width >= SidePanelPlacement.dockWidth } action: { model.calendarWide = $0 }
        // The calendar's right column on/off (Day, Week, Month): in the title bar's top right corner, above the column.
        .overlay(alignment: .topTrailing) {
            if model.sidebarSelection == .calendar, model.calendarMode.hasAgendaPanel {
                Button { model.toggleSidePanel() } label: { Image(systemName: "sidebar.right").frame(width: 16) }
                    .buttonStyle(SlyyOutlineButtonStyle(strong: true, height: 24, selected: model.sidePanel != .hidden))
                    .help("Agenda column").accessibilityLabel("Agenda column").padding(.top, 3).padding(.trailing, 16)
            }
        }
        // The Agenda (#195) covers the whole window, sidebar included.
        .overlay { if model.agendaShown { AgendaOverlay() } }
        #if os(macOS)
        .frame(minWidth: 1000, minHeight: 640) // the sidebar and the narrowest calendar (232 + 720) fit
        #endif
    }

    /// The calendar's right column: an open event or task, else the agenda.
    var sideColumn: some View {
        Group {
            if let e = model.selectedEvent { EventDetailView(event: e) } else if let t = model.selectedTask { TaskDetailView(task: t) }
            else { AgendaSidePanel() }
        }.frame(width: 310)
    }

    /// The column over the calendar, from the right with a shadow; a click beside it or Esc closes it.
    var sideColumnOverlay: some View {
        ZStack(alignment: .trailing) {
            Color.black.opacity(0.001).onTapGesture { model.toggleSidePanel() }
            sideColumn.frame(maxHeight: .infinity).background(Color.white).shadow(color: .black.opacity(0.18), radius: 16)
        }.transition(.move(edge: .trailing)).background {
            hiddenShortcut("Close", model.agendaShown ? nil : KeyboardShortcut.cancelAction) { model.toggleSidePanel() }
        }
    }
}

/// iPhone: Mail / Calendar / Contacts / Settings tabs, as in the mobile wireframes (Contacts only with a DAV server).
struct PhoneShell: View {
    @Environment(AppModel.self) private var model
    @State private var tab = 0

    var body: some View {
        @Bindable var model = model
        TabView(selection: $tab) {
            NavigationStack(path: $model.phonePath) { PhoneInboxView() }
            .safeAreaInset(edge: .bottom, spacing: 0) { PendingSendBar(phone: true) } // Stop send, list and reader
            .tabItem { Label("Mail", systemImage: "envelope") }.badge(model.inboxUnread).tag(0)

            NavigationStack { CalendarView() }.tabItem { Label("Calendar", systemImage: "calendar") }.tag(1)

            if model.hasContacts {
                NavigationStack {
                    ContactListView(phone: true)
                        .navigationDestination(for: Contact.self) { c in ContactDetailView(contact: c, phone: true) }
                }.tabItem { Label("Contacts", systemImage: "person.crop.circle") }.tag(3)
            }

            NavigationStack { SettingsView() }.tabItem { Label("Settings", systemImage: "gearshape") }.tag(2)
        }.onChange(of: tab) { _, t in
            if t == 1 {
                model.select(.calendar)
            } else if t == 3 {
                model.select(.contacts)
            } else if t == 0, model.sidebarSelection == .calendar || model.sidebarSelection == .contacts { model.select(.folder("INBOX")) }
        }.sheet(item: $model.selectedEvent) { detailSheet(EventDetailView(event: $0)) }
        .sheet(item: $model.selectedTask) { detailSheet(TaskDetailView(task: $0)) }
        // "Open mail" on a task: the mail opens in the Mail tab.
        .onChange(of: model.phonePath) { _, path in if !path.isEmpty && tab != 0 { tab = 0 } }
        // "Fix" in the connection checklist: Settings, where the section asked for is taken.
        .onChange(of: model.settingsRequest) { _, request in if request != nil && tab != 2 { tab = 2 } }
    }

    /// Event or task details in a sheet, with their own navigation bar.
    func detailSheet(_ detail: some View) -> some View {
        NavigationStack { detail }.environment(model).presentationDetents([.medium, .large])
    }
}

struct VideoCallView: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var model
    @State private var copied = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button { dismiss() } label: {
                    Label("Leave", systemImage: "phone.down.fill")
                        .font(Slyy.font(14, .semibold)).foregroundStyle(.white).padding(.horizontal, 14).frame(minHeight: 34)
                        .background(Slyy.leave)
                }.buttonStyle(.plain)
                Text(url.deletingFragment.lastPathComponent).font(Slyy.font(14, .semibold)).foregroundStyle(.white).lineLimit(1)
                Spacer()
                callChip(Label(copied ? LocalizedStringKey("Link copied") : "Copy link", systemImage: "link")) {
                    model.copyToClipboard(url.deletingFragment.absoluteString)
                    copied = true
                }
                callChip(Text("Open in browser")) { openExternally(url) }
            }.font(Slyy.body).padding(.horizontal, 16).padding(.vertical, 10).background(Slyy.callBackground)
            .overlay(alignment: .bottom) { Rectangle().fill(Color(rgb: 0x2A2A2A)).frame(height: 1) }

            JitsiWebView(url: url).background(Slyy.callBackground)
        }.background(Slyy.callBackground).preferredColorScheme(.dark).ignoresSafeArea(edges: .bottom)
    }

    /// "Copy link" / "Open in browser": white on the dark bar, grey outline.
    func callChip(_ label: some View, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            label.foregroundStyle(.white).padding(.horizontal, 12).frame(minHeight: 34).overlay(Rectangle().stroke(Slyy.ink2, lineWidth: 1))
        }.buttonStyle(.plain)
    }
}

extension URL {
    /// The URL without "#..." (display names etc. stay private when sharing the link).
    var deletingFragment: URL {
        guard var c = URLComponents(url: self, resolvingAgainstBaseURL: false) else { return self }
        c.fragment = nil
        return c.url ?? self
    }
}

/// The mail server refused the stored password: enter the new one (checked against the servers before it is saved).
struct NewPasswordView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var checking = false
    @State private var problem: String?

    /// An account without a password on this device (`AppModel.passwordFor`), else nil (the shown one was rejected).
    var missing: AccountSettings? { model.passwordFor.flatMap { id in model.accounts.first { a in a.id == id } } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let missing {
                Text("Password needed").font(Slyy.font(18, .semibold))
                Text("There is no password for \(missing.email) on this device yet. Enter it to show this account.")
                    .foregroundStyle(Slyy.ink2).fixedSize(horizontal: false, vertical: true)
                if let p = KnownProvider.forSettings(missing) { AppPasswordGuide(provider: p, workspace: KnownProvider.isWorkspace(missing.email)) }
            } else {
                Text("Password rejected").font(Slyy.font(18, .semibold))
                Text("The mail server refused the password for \(model.account?.email ?? ""). If you changed it elsewhere, enter the new one.")
                    .foregroundStyle(Slyy.ink2).fixedSize(horizontal: false, vertical: true)
            }
            SecureField(missing == nil ? LocalizedStringKey("New password") : LocalizedStringKey("Password"), text: $password)
                .textFieldStyle(SlyyFieldStyle(padding: 8)).onSubmit { Task { await save() } }
            if let problem { Text(problem).font(Slyy.font(13)).foregroundStyle(Slyy.danger) }
            HStack {
                Spacer()
                Button("Later") { dismiss() }.buttonStyle(.slyyOutline).keyboardShortcut(.cancelAction)
                Button { Task { await save() } } label: { checking ? AnyView(ProgressView().controlSize(.small)) : AnyView(Text("Save and reconnect")) }
                    .buttonStyle(.slyyPrimary(height: 34)).keyboardShortcut(.defaultAction).disabled(password.isEmpty || checking)
            }
        }.padding(20).frame(minWidth: 380, maxWidth: 460).font(Slyy.body).foregroundStyle(Slyy.ink).background(Color.white)
    }

    func save() async {
        guard !password.isEmpty, !checking else { return }
        checking = true
        problem = await model.retryLogin(password: password)
        checking = false
        if problem == nil { dismiss() }
    }
}
