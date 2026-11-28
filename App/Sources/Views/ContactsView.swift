import SwiftUI
import SlyyMailKit
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Contacts from the server's address books (CardDAV, read-only): a searchable list.
/// Desktop: middle pane (the detail is ContactDetailPane); iPhone (`phone`): rows are NavigationLinks with a
/// Contact value, so the NavigationStack around it needs `.navigationDestination(for: Contact.self)` (PhoneShell).
struct ContactListView: View {
    @Environment(AppModel.self) private var model
    var phone = false
    @FocusState private var searchFocused: Bool

    var body: some View {
        @Bindable var model = model
        let list = model.filteredContacts
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Contacts")
                        .font(Slyy.font(20, .semibold))
                    Spacer()
                    Button { Task { await model.loadContacts(force: true) } } label: {
                        HStack(spacing: 5) {
                            if model.isLoadingContacts { ProgressView().controlSize(.mini) } else { Image(systemName: "arrow.clockwise").imageScale(.small) }
                            Text("Reload")
                        }
                        .font(Slyy.font(12))
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                        .hairlineBorder(Slyy.lineStrong)
                    }
                    .buttonStyle(.plain)
                    .disabled(model.isLoadingContacts)
                    .help("Load the contacts from the server again")
                    if model.contactsLoaded {
                        Text("\(list.count) contacts")
                            .font(Slyy.font(12))
                            .foregroundStyle(Slyy.muted)
                    }
                }
                TextField("Search name, company, email, phone", text: $model.contactSearch)
                    .textFieldStyle(SlyyFieldStyle(padding: 8))
                    .focused($searchFocused)
                    .onChange(of: searchFocused) { _, f in model.typingInField = f }
                if let error = model.contactsError {
                    Text(error)
                        .font(Slyy.font(13))
                        .foregroundStyle(Slyy.danger)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .headerBar(iOSTop: 14, bottom: 10)

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(list) { c in
                        if phone {
                            NavigationLink(value: c) {
                                ContactRow(contact: c, phone: true)
                            }
                            .buttonStyle(.plain)
                        } else {
                            ContactRow(contact: c, selected: model.selectedContactID == c.id)
                                .contentShape(Rectangle())
                                .onTapGesture { model.selectedContactID = c.id }
                        }
                    }
                }
            }
            .overlay {
                if list.isEmpty {
                    if model.isLoadingContacts {
                        ProgressView()
                    } else if model.contactsLoaded {
                        Text(model.addressBookContacts.isEmpty ? String(localized: "No contacts found on the server.") : String(localized: "No results"))
                            .foregroundStyle(Slyy.muted)
                            .multilineTextAlignment(.center)
                            .padding(20)
                    }
                }
            }
            .refreshable { await model.loadContacts(force: true) }
        }
        .background(Color.white)
        #if os(iOS)
        .toolbar(.hidden, for: .navigationBar)
        #endif
        .task(id: model.account?.id) { await model.loadContacts(force: false) }
    }
}

/// One contact in the list: name, then company and preferred email.
struct ContactRow: View {
    let contact: Contact
    var selected = false
    var phone = false

    var subtitle: String {
        [contact.organization, contact.primaryEmail ?? ""]
            .filter { !$0.isEmpty && $0 != contact.displayName }
            .joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 12) {
            InitialsAvatar(name: contact.displayName, size: phone ? 34 : 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(contact.displayName.isEmpty ? String(localized: "No name") : contact.displayName)
                    .font(Slyy.font(phone ? 15 : 14, .semibold))
                    .foregroundStyle(contact.displayName.isEmpty ? Slyy.muted : Slyy.ink)
                    .lineLimit(1)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(Slyy.font(12))
                        .foregroundStyle(selected ? Slyy.ink2 : Slyy.muted)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, phone ? 18 : 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(selected ? Slyy.tint : Color.white)
        .bottomHairline()
        .contentShape(Rectangle())
    }
}

/// Desktop right pane: the selected contact, or a hint.
struct ContactDetailPane: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let c = model.selectedContact {
            ContactDetailView(contact: c)
                .id(c.id)
        } else {
            VStack(spacing: 8) {
                Image(systemName: "person.crop.circle")
                    .font(.system(size: 34, weight: .light))
                    .foregroundStyle(Slyy.lineStrong)
                Text(model.addressBookContacts.isEmpty ? "" : String(localized: "Select a contact"))
                    .foregroundStyle(Slyy.muted)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.white)
        }
    }
}

/// A contact's details (read-only): Write mail / Video call, emails, phones to select or copy, address, note,
/// then the mails from this contact (20 at a time, more when the list's end scrolls into view).
struct ContactDetailView: View {
    @Environment(AppModel.self) private var model
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #endif
    let contact: Contact
    var phone = false
    @State private var copied: String?
    @State private var mails = ContactMails()

    var orgLine: String {
        let org = [contact.organization, contact.department].filter { !$0.isEmpty }.joined(separator: ", ")
        return [contact.title, org].filter { !$0.isEmpty && $0 != contact.displayName }.joined(separator: " · ")
    }

    var body: some View {
        ScrollView {
            // Lazy, with the mail rows as its direct children: a row's onAppear fires when it scrolls into view,
            // which loads the next page (in a plain VStack all rows would "appear" at once and load everything).
            LazyVStack(alignment: .leading, spacing: 0) {
                details
                    .padding(.bottom, 18)
                mailsHeader
                ForEach(mails.shown) { m in
                    mailRow(m)
                        .onAppear { if m.id == mails.shown.last?.id { Task { await mails.loadMore() } } }
                }
                if mails.isLoading {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(12)
                }
            }
            .padding(phone ? 18 : 24)
            #if os(macOS)
            .padding(.top, 16)
            #endif
            .frame(maxWidth: phone ? CGFloat.infinity : 640, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(phone ? Slyy.bodyPhone : Slyy.body)
        .foregroundStyle(Slyy.ink)
        .background(Color.white)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(for: MessageSummary.self) { m in
            MessageDetailView()
                .task { model.selectedMessageIDs = [m.id]; await model.open(m) }
        }
        #endif
        .task(id: contact.id) { await mails.start(contact.emails.map(\.value), mail: model.mail) }
    }

    /// Write mail / Video call: right of the name on the desktop, below it on the iPhone (too narrow).
    @ViewBuilder
    var actions: some View {
        if let first = contact.emailAddresses.first {
            HStack(spacing: 8) {
                Button { model.compose(.to(first)) } label: {
                    Label("Write mail", systemImage: SlyyIcon.mail)
                }
                .buttonStyle(.slyyPrimary(height: 36))
                Button { model.call([first]) } label: {
                    Label("Video call", systemImage: SlyyIcon.video)
                }
                .buttonStyle(SlyyOutlineButtonStyle(strong: true, height: 36))
                .help("Start a video call and send the link to this contact")
            }
        }
    }

    /// Everything above the mails (one child of the lazy stack).
    var details: some View {
        VStack(alignment: .leading, spacing: 18) {
                header
                if phone { actions }
                if !contact.emails.isEmpty {
                    let typed = contact.emails.contains { !Self.typeName($0.label).isEmpty }
                    section("Email") {
                        ForEach(Array(contact.emailAddresses.enumerated()), id: \.offset) { _, a in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                if typed { typeLabel(contact.emails.first { $0.value == a.address }?.label) }
                                Text(a.address)
                                    .textSelection(.enabled)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer(minLength: 0)
                            }
                        }
                    }
                }
                if !contact.phones.isEmpty {
                    let typed = contact.phones.contains { !Self.typeName($0.label).isEmpty }
                    section("Phone") {
                        ForEach(Array(contact.phones.enumerated()), id: \.offset) { _, p in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                if typed { typeLabel(p.label) }
                                Text(p.value)
                                    .font(Slyy.mono(13))
                                    .textSelection(.enabled)
                                Spacer(minLength: 8)
                                Button {
                                    model.copyToClipboard(p.value)
                                    copied = p.value
                                } label: {
                                    Label(copied == p.value ? String(localized: "Copied") : String(localized: "Copy"),
                                          systemImage: copied == p.value ? "checkmark" : "doc.on.doc")
                                        .font(Slyy.font(13))
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(Slyy.accent)
                                .help("Copy the number")
                            }
                        }
                    }
                }
                if !contact.addresses.isEmpty {
                    let typed = contact.addresses.contains { !Self.typeName($0.label).isEmpty }
                    section("Address") {
                        ForEach(Array(contact.addresses.enumerated()), id: \.offset) { _, a in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                if typed { typeLabel(a.label) }
                                Text(a.lines.joined(separator: "\n"))
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                            }
                        }
                    }
                }
                if let birthday = Self.birthdayText(contact) {
                    section("Birthday") {
                        Text(birthday).textSelection(.enabled)
                    }
                }
                if !contact.urls.isEmpty {
                    section("Web") {
                        ForEach(Array(contact.urls.enumerated()), id: \.offset) { _, u in
                            if let url = URL(string: u.value), url.scheme?.lowercased().hasPrefix("http") == true {
                                Link(u.value, destination: url)
                                    .foregroundStyle(Slyy.accent)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            } else {
                                Text(u.value).textSelection(.enabled)
                            }
                        }
                    }
                }
                if !contact.note.isEmpty {
                    section("Note") {
                        Text(contact.note)
                            .font(Slyy.font(13))
                            .foregroundStyle(Slyy.ink2)
                            .lineSpacing(3)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
        }
    }

    /// "Messages" label with the count, or why there are none.
    var mailsHeader: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                SectionLabel("Messages")
                if let total = mails.total, total > 0 {
                    Text("\(total)").font(Slyy.font(12)).foregroundStyle(Slyy.muted)
                }
                if mails.total == nil && mails.error == nil { ProgressView().controlSize(.mini) }
            }
            if let error = mails.error {
                Text(error).font(Slyy.font(13)).foregroundStyle(Slyy.danger).textSelection(.enabled)
            } else if mails.total == 0 {
                Text("No mails from this contact.").font(Slyy.font(13)).foregroundStyle(Slyy.muted)
            }
        }
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .bottomHairline()
    }

    /// Mac: double-click opens the conversation in its own window (as in the mail list); iPhone: tap opens it.
    @ViewBuilder
    func mailRow(_ m: MessageSummary) -> some View {
        #if os(macOS)
        MessageRow(message: m)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { openWindow(value: m) }
            .help("Double-click to open")
        #else
        NavigationLink(value: m) { MessageRow(message: m, phone: true) }
            .buttonStyle(.plain)
        #endif
    }

    var header: some View {
        HStack(alignment: .center, spacing: 14) {
            avatar
            VStack(alignment: .leading, spacing: 3) {
                Text(contact.displayName.isEmpty ? String(localized: "No name") : contact.displayName)
                    .font(Slyy.font(phone ? 22 : 24, .semibold))
                    .textSelection(.enabled)
                if !orgLine.isEmpty {
                    Text(orgLine)
                        .foregroundStyle(Slyy.ink2)
                        .textSelection(.enabled)
                }
                if !contact.nickname.isEmpty && contact.nickname != contact.displayName {
                    Text(contact.nickname)
                        .font(Slyy.font(13))
                        .foregroundStyle(Slyy.muted)
                }
            }
            Spacer(minLength: 12)
            if !phone { actions }
        }
        .padding(.bottom, 14)
        .bottomHairline()
    }

    @ViewBuilder
    var avatar: some View {
        #if os(macOS)
        if let data = contact.photo, let image = NSImage(data: data) {
            Image(nsImage: image).resizable().scaledToFill().frame(width: 52, height: 52).clipShape(Circle())
        } else {
            InitialsAvatar(name: contact.displayName, size: 52)
        }
        #else
        if let data = contact.photo, let image = UIImage(data: data) {
            Image(uiImage: image).resizable().scaledToFill().frame(width: 52, height: 52).clipShape(Circle())
        } else {
            InitialsAvatar(name: contact.displayName, size: 52)
        }
        #endif
    }

    /// A section: muted label, its rows, a hairline below.
    func section<Content: View>(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(title)
            content()
        }
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .bottomHairline()
    }

    /// "Work", "Mobile", … in a fixed-width muted column.
    func typeLabel(_ type: String?) -> some View {
        Text(Self.typeName(type))
            .font(Slyy.font(12))
            .foregroundStyle(Slyy.muted)
            .frame(width: 64, alignment: .leading)
    }

    static func typeName(_ type: String?) -> String {
        guard let type = type?.lowercased(), !type.isEmpty else { return "" }
        switch type {
        case "work": return String(localized: "Work")
        case "home": return String(localized: "Home")
        case "cell", "mobile", "iphone": return String(localized: "Mobile")
        case "fax": return String(localized: "Fax")
        case "pager": return String(localized: "Pager")
        case "main": return String(localized: "Main")
        case "other": return String(localized: "Other")
        default: return type.hasPrefix("x-") ? String(type.dropFirst(2)).capitalized : type.capitalized
        }
    }

    static func birthdayText(_ c: Contact) -> String? {
        guard let comps = c.birthdayComponents else { return c.birthday.isEmpty ? nil : c.birthday }
        let cal = Calendar(identifier: .gregorian)
        if comps.year != nil, let d = cal.date(from: comps) {
            return d.formatted(date: .long, time: .omitted)
        }
        var noYear = comps
        noYear.year = 2000
        if let d = cal.date(from: noYear) {
            return d.formatted(.dateTime.day().month(.wide))
        }
        return c.birthday
    }
}

/// Mails from one contact, newest first, across the mail folders (MailService.messageRefs): all hits are
/// found up front (folder + UID + arrival date only), headers are fetched 20 at a time.
@MainActor @Observable
final class ContactMails {
    static let pageSize = 20

    private(set) var shown: [MessageSummary] = []
    /// Number of mails found; nil while searching.
    private(set) var total: Int?
    private(set) var isLoading = false
    private(set) var error: String?
    private var refs: [MailService.MessageRef] = []
    private var mail: MailService?
    /// Gmail-style servers keep one mail in several folders: show it once.
    private var seenIDs = Set<String>()

    func start(_ addresses: [String], mail: MailService?) async {
        self.mail = mail
        shown = []; seenIDs = []; refs = []; total = nil; error = nil
        guard let mail, !addresses.isEmpty else { total = 0; return }
        do {
            refs = try await mail.messageRefs(from: addresses)
            total = refs.count
            await loadMore()
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// The next 20 (no-op while loading or when all are shown).
    func loadMore() async {
        guard !isLoading, let mail else { return }
        let next = Array(refs.prefix(Self.pageSize))
        guard !next.isEmpty else { return }
        isLoading = true
        defer { isLoading = false }
        refs.removeFirst(next.count)
        do {
            let page = try await mail.summaries(next)
            shown += page.filter { seenIDs.insert($0.messageID ?? $0.id).inserted }
        } catch {
            refs.insert(contentsOf: next, at: 0) // retried on the next scroll
            self.error = error.localizedDescription
        }
    }
}
