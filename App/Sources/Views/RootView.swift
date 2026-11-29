import SwiftUI
import SlyyMailKit

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #endif

    var body: some View {
        @Bindable var model = model
        Group {
            if model.account == nil {
                AccountSetupView()
            } else if sizeClass == .compact {
                PhoneShell()
            } else {
                DesktopShell()
            }
        }
        .font(Slyy.body)
        .foregroundStyle(Slyy.ink)
        .tint(Slyy.accent)
        .background(Color.white)
        .preferredColorScheme(.light)
        .onChange(of: sizeClass == .compact, initial: true) { _, compact in model.compactLayout = compact }
        .alert("Something went wrong", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK", role: .cancel) { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
        .sheet(isPresented: $model.askPassword) {
            NewPasswordView().environment(model)
        }
        .sheet(item: $model.composeDraft, onDismiss: { model.openNextRecovered() }) { draft in
            ComposeView(draft: draft)
                .environment(model)
        }
        .sheet(item: $model.editingEvent) { event in
            EventEditorView(event: event)
                .environment(model)
        }
        // "Snooze…" from a message menu: when should it come back?
        .sheet(item: $model.snoozeRequest) { request in
            SnoozePicker(messages: request.messages, suggestion: request.suggestion) { model.snoozeRequest = nil }
                .environment(model)
                .presentationDetents([.large])
        }
        // "Follow up…" from a message menu: when, and what.
        .sheet(item: $model.followUpRequest) { request in
            FollowUpPicker(request: request) { model.followUpRequest = nil }
                .environment(model)
                .presentationDetents([.large])
        }
        #if os(macOS)
        // New messages open in their own resizable windows.
        .onAppear { model.openComposeWindow = { id in openWindow(id: "compose", value: id) } }
        .onChange(of: model.videoCall) { _, url in
            if let url {
                openWindow(value: url)
                model.videoCall = nil
            }
        }
        #else
        .fullScreenCover(isPresented: Binding(get: { model.videoCall != nil }, set: { if !$0 { model.videoCall = nil } })) {
            if let url = model.videoCall {
                VideoCallView(url: url)
                    .environment(model)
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
            SidebarView()
                .frame(width: 232)
                .trailingHairline()
            if model.sidebarSelection == .calendar {
                CalendarView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if let e = model.selectedEvent {
                    EventDetailView(event: e)
                        .frame(width: 310)
                        .overlay(alignment: .leading) { Rectangle().fill(Slyy.line).frame(width: 1) }
                } else if let t = model.selectedTask {
                    TaskDetailView(task: t)
                        .frame(width: 310)
                        .overlay(alignment: .leading) { Rectangle().fill(Slyy.line).frame(width: 1) }
                }
            } else if model.sidebarSelection == .contacts {
                ContactListView()
                    .frame(minWidth: 300, idealWidth: 370, maxWidth: 400)
                    .trailingHairline()
                ContactDetailPane()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                MessageListView()
                    .frame(minWidth: 300, idealWidth: 370, maxWidth: 400)
                    .trailingHairline()
                if let q = model.havenQuestion {
                    HavenAnswerView(question: q)
                        .id(q)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    MessageDetailView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .background(Color.white)
        #if os(macOS)
        .frame(minWidth: 1000, minHeight: 640)
        #endif
    }
}

/// iPhone: Mail / Calendar / Contacts / Settings tabs, as in the mobile wireframes (Contacts only with a DAV server).
struct PhoneShell: View {
    @Environment(AppModel.self) private var model
    @State private var tab = 0

    var body: some View {
        @Bindable var model = model
        TabView(selection: $tab) {
            NavigationStack(path: $model.phonePath) {
                PhoneInboxView()
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { PendingSendBar(phone: true) } // Stop send, list and reader
            .tabItem { Label("Mail", systemImage: "envelope") }
            .badge(model.inboxUnread)
            .tag(0)

            NavigationStack {
                CalendarView()
            }
            .tabItem { Label("Calendar", systemImage: "calendar") }
            .tag(1)

            if model.hasContacts {
                NavigationStack {
                    ContactListView(phone: true)
                        .navigationDestination(for: Contact.self) { c in
                            ContactDetailView(contact: c, phone: true)
                        }
                }
                .tabItem { Label("Contacts", systemImage: "person.crop.circle") }
                .tag(3)
            }

            NavigationStack {
                SettingsView()
            }
            .tabItem { Label("Settings", systemImage: "gearshape") }
            .tag(2)
        }
        .onChange(of: tab) { _, t in
            if t == 1 {
                model.select(.calendar)
            } else if t == 3 {
                model.select(.contacts)
            } else if t == 0, model.sidebarSelection == .calendar || model.sidebarSelection == .contacts {
                model.select(.folder("INBOX"))
            }
        }
        .sheet(item: Binding(get: { model.selectedEvent }, set: { model.selectedEvent = $0 })) { e in
            NavigationStack {
                EventDetailView(event: e)
            }
            .environment(model)
            .presentationDetents([.medium, .large])
        }
        .sheet(item: Binding(get: { model.selectedTask }, set: { model.selectedTask = $0 })) { t in
            NavigationStack {
                TaskDetailView(task: t)
            }
            .environment(model)
            .presentationDetents([.medium, .large])
        }
        // "Open mail" on a task: the mail opens in the Mail tab.
        .onChange(of: model.phonePath) { _, path in if !path.isEmpty && tab != 0 { tab = 0 } }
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
                        .font(Slyy.font(14, .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 34)
                        .background(Slyy.leave)
                }
                .buttonStyle(.plain)
                Text(url.deletingFragment.lastPathComponent)
                    .font(Slyy.font(14, .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Spacer()
                Button {
                    model.copyToClipboard(url.deletingFragment.absoluteString)
                    copied = true
                } label: {
                    Label(copied ? "Link copied" : "Copy link", systemImage: "link")
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 34)
                        .overlay(Rectangle().stroke(Slyy.ink2, lineWidth: 1))
                }
                .buttonStyle(.plain)
                Button { openExternally(url) } label: {
                    Text("Open in browser")
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 34)
                        .overlay(Rectangle().stroke(Slyy.ink2, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
            .font(Slyy.body)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Slyy.callBackground)
            .overlay(alignment: .bottom) { Rectangle().fill(Color(rgb: 0x2A2A2A)).frame(height: 1) }

            JitsiWebView(url: url)
                .background(Slyy.callBackground)
        }
        .background(Slyy.callBackground)
        .preferredColorScheme(.dark)
        .ignoresSafeArea(edges: .bottom)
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

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Password rejected").font(Slyy.font(18, .semibold))
            Text("The mail server refused the password for \(model.account?.email ?? ""). If you changed it elsewhere, enter the new one.")
                .foregroundStyle(Slyy.ink2)
                .fixedSize(horizontal: false, vertical: true)
            SecureField("New password", text: $password)
                .textFieldStyle(SlyyFieldStyle(padding: 8))
                .onSubmit { Task { await save() } }
            if let problem { Text(problem).font(Slyy.font(13)).foregroundStyle(Slyy.danger) }
            HStack {
                Spacer()
                Button("Later") { dismiss() }.buttonStyle(.slyyOutline).keyboardShortcut(.cancelAction)
                Button { Task { await save() } } label: { checking ? AnyView(ProgressView().controlSize(.small)) : AnyView(Text("Save and reconnect")) }
                    .buttonStyle(.slyyPrimary(height: 34))
                    .keyboardShortcut(.defaultAction)
                    .disabled(password.isEmpty || checking)
            }
        }
        .padding(20)
        .frame(minWidth: 380, maxWidth: 460)
        .font(Slyy.body)
        .foregroundStyle(Slyy.ink)
        .background(Color.white)
    }

    func save() async {
        guard !password.isEmpty, !checking else { return }
        checking = true
        problem = await model.retryLogin(password: password)
        checking = false
        if problem == nil { dismiss() }
    }
}
