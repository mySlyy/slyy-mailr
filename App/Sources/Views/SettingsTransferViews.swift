import SwiftUI
import SlyyMailKit
#if os(macOS)
import AppKit
#endif

// Settings export and import (backlog #200, docs/proposals/settings-transfer.md): export sheet (Mac), import preview
// and the connection checklist (also Settings → Accounts → Test connections).

/// The connection test of some accounts: incoming and outgoing mail, calendar and contacts, green / amber / red / grey,
/// a one-line reason, and Fix for what is not green. Runs when shown; "Test again" runs it once more.
struct ConnectionChecklist: View {
    @Environment(AppModel.self) private var model
    #if os(macOS)
    @Environment(\.openSettings) private var openSettings
    #endif
    let accounts: [AccountSettings]
    /// Before Fix opens Settings: the sheet showing the checklist closes.
    var beforeFix: () -> Void = {}
    @State private var results: [UUID: [AccountCheck.Result]] = [:]
    @State private var running = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(accounts) { a in
                accountBlock(a)
            }
            HStack(spacing: 10) {
                Button("Test again") { Task { await run() } }
                    .buttonStyle(SlyyOutlineButtonStyle(strong: true))
                    .disabled(running)
                if running {
                    ProgressView().controlSize(.small)
                    Text("Testing\u{2026}").hint()
                }
            }
        }
        .task { await run() }
    }

    func run() async {
        guard !running else { return }
        running = true
        results = [:]
        // One Keychain read per account; the checks of all accounts run at once, 15 s each at most.
        let list: [(AccountSettings, String?)] = accounts.map { a in (a, Keychain.password(for: a.id)) }
        results = await AccountCheck.runAll(list)
        running = false
    }

    func accountBlock(_ a: AccountSettings) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Circle().fill(model.color(of: a)).frame(width: 10, height: 10)
                Text(model.label(of: a)).font(Slyy.font(14, .semibold)).lineLimit(1)
                Text(a.email).font(Slyy.font(12)).foregroundStyle(Slyy.muted).lineLimit(1)
            }
            if let rows = results[a.id] {
                ForEach(rows) { r in
                    row(r, account: a)
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Testing\u{2026}").hint()
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hairlineBorder()
    }

    func row(_ r: AccountCheck.Result, account a: AccountSettings) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                Circle().fill(Self.color(r.status)).frame(width: 8, height: 8).padding(.top, 5)
                Text(Self.title(r.kind)).font(Slyy.font(13, .semibold)).frame(width: 120, alignment: .leading)
                Text(Self.reason(r, account: a))
                    .font(Slyy.font(13))
                    .foregroundStyle(r.status == .failed ? Slyy.danger : Slyy.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 6)
                if r.status == .failed || r.status == .warning {
                    Button { fix(a.id, Self.fixSection(r)) } label: {
                        Text("Fix").font(Slyy.font(13, .semibold)).foregroundStyle(Slyy.accent).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            if let e = r.error, let p = SignInError.appPasswordProvider(e, settings: a) {
                AppPasswordGuide(provider: p, workspace: KnownProvider.isWorkspace(a.email))
            }
        }
    }

    func fix(_ id: UUID, _ section: SettingsSection) {
        beforeFix()
        #if os(macOS)
        let open = openSettings
        #endif
        Task {
            await model.fix(id, section: section)
            #if os(macOS)
            if !model.askPassword { open() }
            #endif
        }
    }

    static func color(_ s: AccountCheck.Status) -> Color {
        switch s {
        case .ok: return Color(rgb: 0x1F9D55)
        case .notSetUp: return Slyy.lineStrong
        case .warning: return Slyy.orange
        case .failed: return Slyy.danger
        }
    }

    static func title(_ k: AccountCheck.Kind) -> LocalizedStringKey {
        switch k {
        case .incoming: return "Incoming mail"
        case .outgoing: return "Outgoing mail"
        case .calendar: return "Calendar"
        case .contacts: return "Contacts"
        }
    }

    /// Where Fix goes: a refused password to Account, other mail problems to Servers, DAV to Calendar Server.
    static func fixSection(_ r: AccountCheck.Result) -> SettingsSection {
        switch r.kind {
        case .incoming, .outgoing:
            if let e = r.error, AccountCheck.isAuthFailure(e) { return .account }
            return .servers
        case .calendar, .contacts:
            return .calendarServer
        }
    }

    static func reason(_ r: AccountCheck.Result, account a: AccountSettings) -> String {
        switch r.outcome {
        case .signedIn(let idle):
            return idle ? String(localized: "Signed in to \(r.host)")
                : String(localized: "Signed in to \(r.host). No live updates; Mailr checks every few minutes.")
        case .accepted:
            return String(localized: "\(r.host) accepts the password")
        case .found(let n):
            if r.kind == .calendar { return n == 0 ? String(localized: "No calendars found") : String(localized: "\(n) calendars found") }
            return n == 0 ? String(localized: "No address books found") : String(localized: "\(n) address books found")
        case .notSetUp:
            return String(localized: "Not set up")
        case .failed(let e):
            return failure(e, kind: r.kind, host: r.host, account: a)
        }
    }

    static func failure(_ e: Error, kind: AccountCheck.Kind, host: String, account a: AccountSettings) -> String {
        if case AccountCheck.Problem.noPassword = e {
            return String(localized: "No password on this device; Fix asks for it.")
        }
        switch kind {
        case .incoming:
            return SignInError.explain(e, settings: a)
        case .outgoing:
            switch e {
            case TransportError.timeout:
                return String(localized: "No answer from \(host). Check the server name and port.")
            case TransportError.connectionFailed, TransportError.closed:
                return String(localized: "Cannot reach \(host):\(a.smtp.port). Check the server name, port and your network.")
            default:
                return SignInError.explain(e, settings: a)
            }
        case .calendar, .contacts:
            if AccountCheck.isAuthFailure(e) { return String(localized: "\(host) refused the password.") }
            if case TransportError.timeout = e { return String(localized: "No answer from \(host).") }
            if kind == .contacts { return String(localized: "No address books found on \(host).") }
            return e.userText
        }
    }
}

/// Settings → Accounts → Test connections: the checklist for every account on this device.
struct ConnectionTestSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Test connections").font(Slyy.font(18, .semibold))
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(.slyyOutline)
                    .keyboardShortcut(.cancelAction)
            }
            Text("Signs in to each server of every account. No mail is sent.").hint()
            ScrollView {
                ConnectionChecklist(accounts: model.accounts, beforeFix: { dismiss() })
                    .padding(.bottom, 4)
            }
        }
        .padding(24)
        #if os(macOS)
        .frame(minWidth: 560, idealWidth: 620, minHeight: 440, idealHeight: 560)
        #endif
        .font(Slyy.body)
        .foregroundStyle(Slyy.ink)
        .background(Color.white)
    }
}

/// The red warning of a file with passwords (export sheet).
struct PasswordWarning: View {
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Slyy.danger)
            Text("This file contains the passwords of your accounts in readable form. Anyone who gets the file can read your mail. Keep it to yourself, and delete it after importing.")
                .font(Slyy.font(13))
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(Color(rgb: 0x8A1C13))
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(Rectangle().stroke(Slyy.danger, lineWidth: 1))
    }
}

#if os(macOS)
/// File ▸ Export Settings… and Settings → Accounts → Export settings… (Mac only in v1): what goes into the file,
/// the password warning, then the Save panel.
struct ExportSettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var recentRecipients = true
    @State private var saved: URL?
    @State private var problem: String?

    var body: some View {
        let prefs = model.currentPreferences
        VStack(alignment: .leading, spacing: 14) {
            Text("Export settings").font(Slyy.font(20, .semibold))
            Text("One file to set up Slyy Mailr on another Mac, iPhone or iPad: open it there (AirDrop, USB stick, Files or mail to yourself). Mail, calendars and contacts come from the servers.")
                .foregroundStyle(Slyy.ink2)
                .fixedSize(horizontal: false, vertical: true)
            SectionLabel("Accounts")
            VStack(alignment: .leading, spacing: 6) {
                ForEach(model.accounts) { a in
                    HStack(spacing: 8) {
                        Circle().fill(model.color(of: a)).frame(width: 10, height: 10)
                        Text(model.label(of: a)).font(Slyy.font(14, .semibold)).lineLimit(1)
                        Text(a.email).font(Slyy.font(12)).foregroundStyle(Slyy.muted).lineLimit(1)
                    }
                }
            }
            Text("With servers, sender addresses, signatures, names, colours and order, and their passwords.").hint()
            SectionLabel("Also included")
            VStack(alignment: .leading, spacing: 6) {
                Text("App preferences: \(TransferText.preferences(prefs))").font(Slyy.font(13)).fixedSize(horizontal: false, vertical: true)
                Text("Images from \(model.imageSenders.count) senders, \(model.notJunkSenders.count) not-junk senders").font(Slyy.font(13))
                Toggle(isOn: $recentRecipients) {
                    Text("Recent recipients for address suggestions (\(model.contacts.contacts.count))").font(Slyy.font(13))
                }
                .toggleStyle(SlyyCheckboxStyle())
            }
            Text("Not included: snoozed mails, mails waiting to be sent, and the mail itself.").hint()
            PasswordWarning()
            if let saved {
                HStack(spacing: 10) {
                    Label("Saved. Open this file on the other device.", systemImage: "checkmark").font(Slyy.font(13))
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([saved]) }
                        .buttonStyle(.plain)
                        .foregroundStyle(Slyy.accent)
                }
            }
            if let problem { Text(problem).font(Slyy.font(13)).foregroundStyle(Slyy.danger) }
            HStack(spacing: 10) {
                Spacer()
                Button(saved == nil ? LocalizedStringKey("Cancel") : LocalizedStringKey("Done")) { dismiss() }
                    .buttonStyle(.slyyOutline)
                    .keyboardShortcut(.cancelAction)
                Button("Save\u{2026}") { save() }
                    .buttonStyle(.slyyPrimary(height: 34))
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.accounts.isEmpty)
            }
        }
        .padding(24)
        .frame(width: 520)
        .font(Slyy.body)
        .foregroundStyle(Slyy.ink)
        .background(Color.white)
    }

    func save() {
        problem = nil
        do {
            if let url = try SettingsFile.saveWithPanel(model.exportTransfer(recentRecipients: recentRecipients)) { saved = url }
        } catch {
            problem = String(localized: "The file could not be saved: \(error.userText)")
        }
    }
}
#endif

/// The import sheet: preview with a checkbox per account and Keep mine / Replace for addresses already here,
/// then "Import and test" saves everything chosen and shows the connection checklist. Done shows the account.
struct ImportSettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let request: SettingsImportRequest
    @State private var selected: Set<UUID> = []
    @State private var replace: Set<UUID> = []
    @State private var applyPreferences = false
    @State private var addLists = true
    @State private var prepared = false
    /// After "Import and test": the imported accounts (as stored here), tested by the checklist.
    @State private var imported: [AccountSettings]?
    @State private var fileGone = false
    @State private var trashProblem: String?

    var transfer: SettingsTransfer { request.transfer }
    var fileAccounts: [AccountSettings] { transfer.payload.accounts }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let imported {
                results(imported)
            } else {
                preview
            }
        }
        .padding(24)
        #if os(macOS)
        .frame(minWidth: 560, idealWidth: 620, minHeight: 480, idealHeight: 600)
        #endif
        .font(Slyy.body)
        .foregroundStyle(Slyy.ink)
        .background(Color.white)
        .onAppear(perform: prepare)
    }

    func prepare() {
        guard !prepared else { return }
        prepared = true
        selected = Set(fileAccounts.map(\.id))
        // On a device without accounts the preferences come along; otherwise the ones here stay unless ticked.
        applyPreferences = model.accounts.isEmpty
    }

    // MARK: Preview

    var preview: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Import settings").font(Slyy.font(20, .semibold))
            Text("Exported \(transfer.exportedAt.formatted(date: .abbreviated, time: .shortened)) with Slyy Mailr \(transfer.appVersion).")
                .hint()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if !fileAccounts.isEmpty {
                        SectionLabel("Accounts")
                        VStack(spacing: 0) {
                            ForEach(fileAccounts) { a in
                                accountRow(a)
                                if a.id != fileAccounts.last?.id { Divider() }
                            }
                        }
                        .hairlineBorder()
                        if !transfer.containsPasswords {
                            Text("This file has no passwords. Mailr asks for each one when you show the account.").hint()
                        }
                    }
                    if !transfer.payload.preferences.isEmpty {
                        Toggle(isOn: $applyPreferences) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("App preferences").font(Slyy.font(14, .semibold))
                                Text(TransferText.preferences(transfer.payload.preferences)).hint()
                            }
                        }
                        .toggleStyle(SlyyCheckboxStyle())
                    }
                    if transfer.payload.preferences.skippedKeys > 0 {
                        Text("\(transfer.payload.preferences.skippedKeys) settings from a newer version were skipped.").hint()
                    }
                    if !transfer.payload.local.isEmpty {
                        Toggle(isOn: $addLists) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Senders and recent recipients").font(Slyy.font(14, .semibold))
                                Text(TransferText.lists(transfer.payload.local)).hint()
                            }
                        }
                        .toggleStyle(SlyyCheckboxStyle())
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 10) {
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(.slyyOutline)
                    .keyboardShortcut(.cancelAction)
                Button("Import and test") { importNow() }
                    .buttonStyle(.slyyPrimary(height: 34))
                    .keyboardShortcut(.defaultAction)
                    .disabled(selected.isEmpty && !applyPreferences && !addLists)
            }
        }
    }

    func accountRow(_ a: AccountSettings) -> some View {
        let local = SettingsMerge.match(a, in: model.accounts)
        let isOn = selected.contains(a.id)
        return VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: Binding(get: { selected.contains(a.id) }, set: { on in if on { selected.insert(a.id) } else { selected.remove(a.id) } })) {
                HStack(spacing: 8) {
                    Circle().fill(Color(sixDigitHex: AccountList.colorHex(of: a, in: fileAccounts)) ?? Slyy.accent).frame(width: 10, height: 10)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(AccountList.label(of: a, among: fileAccounts)).font(Slyy.font(14, .semibold)).lineLimit(1)
                        Text(verbatim: "\(a.email) · \(a.imap.host)").font(Slyy.font(12)).foregroundStyle(Slyy.muted).lineLimit(1)
                    }
                }
            }
            .toggleStyle(SlyyCheckboxStyle())
            if let local, isOn {
                VStack(alignment: .leading, spacing: 6) {
                    Text(SettingsMerge.serversDiffer(a, local)
                         ? LocalizedStringKey("Already on this device, with other servers.")
                         : LocalizedStringKey("Already on this device."))
                        .hint()
                    Picker("", selection: Binding(get: { replace.contains(a.id) }, set: { on in if on { replace.insert(a.id) } else { replace.remove(a.id) } })) {
                        Text("Keep mine").tag(false)
                        Text("Replace with imported").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
                .padding(.leading, 24)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    func choice(for a: AccountSettings) -> SettingsMerge.Choice {
        guard selected.contains(a.id) else { return .skip }
        guard SettingsMerge.match(a, in: model.accounts) != nil else { return .add }
        return replace.contains(a.id) ? .replace : .keepMine
    }

    func importNow() {
        let choices = Dictionary(fileAccounts.map { a in (a.id, choice(for: a)) }, uniquingKeysWith: { first, _ in first })
        let r = model.importSettings(transfer, choices: choices, preferences: applyPreferences, lists: addLists)
        imported = r.imported.compactMap { id in model.accounts.first { a in a.id == id } }
    }

    // MARK: After the import

    func results(_ accounts: [AccountSettings]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Connection test").font(Slyy.font(20, .semibold))
            if accounts.isEmpty {
                Text("Settings imported. No accounts were added.").foregroundStyle(Slyy.ink2)
            } else {
                Text("The accounts are saved, also those with a red row: Fix opens the right settings.").hint()
                ScrollView {
                    ConnectionChecklist(accounts: accounts, beforeFix: { dismiss() })
                        .padding(.bottom, 4)
                }
            }
            if let url = request.url, !fileGone {
                VStack(alignment: .leading, spacing: 4) {
                    Button { discard(url) } label: {
                        #if os(macOS)
                        Label("Move the file to the Trash", systemImage: "trash")
                        #else
                        Label("Delete the file", systemImage: "trash")
                        #endif
                    }
                    .buttonStyle(SlyyOutlineButtonStyle(strong: true))
                    Text("It contains your passwords in readable form.").hint()
                }
            }
            if fileGone {
                Label("The file is gone.", systemImage: "checkmark").font(Slyy.font(13))
            }
            if let trashProblem { Text(trashProblem).font(Slyy.font(13)).foregroundStyle(Slyy.danger) }
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(.slyyPrimary(height: 34))
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    func discard(_ url: URL) {
        do {
            try SettingsFile.discard(url)
            fileGone = true
            trashProblem = nil
        } catch {
            trashProblem = String(localized: "The file could not be removed (\(error.userText)). Delete it yourself.")
        }
    }
}
