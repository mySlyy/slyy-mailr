import SwiftUI
import SlyyMailKit
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Contacts from the server's address books (CardDAV; new ones are added from an address in a mail): a searchable list.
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
                if model.showsAccountTags { accountFilter }
                TextField("Search name, company, email, phone", text: $model.contactSearch)
                    .textFieldStyle(SlyyFieldStyle(padding: 8))
                    .focused($searchFocused)
                    .onChange(of: searchFocused) { _, f in model.typingInField = f }
                if let error = model.contactsError {
                    // Several accounts: one account failing is a quiet note, the others' contacts still show.
                    Text(error)
                        .font(Slyy.font(model.showsAccountTags ? 12 : 13))
                        .foregroundStyle(model.showsAccountTags ? Slyy.orange : Slyy.danger)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .headerBar(iOSTop: 14, bottom: 10)

            ScrollView {
                LazyVStack(spacing: 0) {
                    // By `key`: one card can be in two accounts' lists (a shared login).
                    ForEach(list, id: \.key) { c in
                        if phone {
                            NavigationLink(value: c) {
                                ContactRow(contact: c, phone: true, tag: model.accountTag(c.accountID))
                            }
                            .buttonStyle(.plain)
                        } else {
                            ContactRow(contact: c, selected: model.selectedContactID == c.key, tag: model.accountTag(c.accountID))
                                .contentShape(Rectangle())
                                .onTapGesture { model.selectedContactID = c.key }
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

    /// Several accounts: which account's contacts to list (All · <label> · …); segments for up to three accounts,
    /// else a menu.
    @ViewBuilder
    var accountFilter: some View {
        let picker = Picker("Account", selection: Binding<UUID?>(get: { model.shownContactsAccount }, set: { model.contactsAccountFilter = $0 })) {
            Text("All").tag(UUID?.none)
            ForEach(model.calendarAccounts) { a in
                Text(model.label(of: a)).tag(UUID?.some(a.id))
            }
        }
        .labelsHidden()
        if model.calendarAccounts.count <= 3 {
            picker.pickerStyle(.segmented)
        } else {
            picker.pickerStyle(.menu).fixedSize()
        }
    }
}

/// One contact in the list: name, then company and preferred email.
struct ContactRow: View {
    let contact: Contact
    var selected = false
    var phone = false
    /// Its account's label and colour (several accounts only).
    var tag: (label: String, color: Color)?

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
            if let tag {
                AccountTagLabel(tag: tag).font(Slyy.font(11)).foregroundStyle(Slyy.muted)
            }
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
                .id(c.key)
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

/// A contact's details (not edited in Mailr): emails with "Write mail", phones to select or copy, address, note.
struct ContactDetailView: View {
    @Environment(AppModel.self) private var model
    let contact: Contact
    var phone = false
    @State private var copied: String?
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #endif
    /// Conversations with this contact (nil while loading).
    @State private var threads: [MessageThread]?

    var orgLine: String {
        let org = [contact.organization, contact.department].filter { !$0.isEmpty }.joined(separator: ", ")
        return [contact.title, org].filter { !$0.isEmpty && $0 != contact.displayName }.joined(separator: " · ")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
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
                if !contact.emails.isEmpty {
                    section("Email") {
                        ForEach(Array(contact.emailAddresses.enumerated()), id: \.offset) { _, a in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                typeLabel(contact.emails.first { $0.value == a.address }?.label)
                                Text(a.address)
                                    .textSelection(.enabled)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer(minLength: 8)
                                Button("Write mail") { model.compose(.to(a)) }
                                    .buttonStyle(.plain)
                                    .font(Slyy.font(13))
                                    .foregroundStyle(Slyy.accent)
                            }
                        }
                    }
                }
                if !contact.phones.isEmpty {
                    section("Phone") {
                        ForEach(Array(contact.phones.enumerated()), id: \.offset) { _, p in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                typeLabel(p.label)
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
                    section("Address") {
                        ForEach(Array(contact.addresses.enumerated()), id: \.offset) { _, a in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                typeLabel(a.label)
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
                if !contact.emails.isEmpty { correspondence }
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
        #endif
    }

    /// All conversations with this contact in the shown account's mail (whichever account's address book the contact
    /// is in: the mail window shows one account); double-click opens one in its own window (reply / forward there),
    /// on iOS a tap opens it in the Mail tab.
    var correspondence: some View {
        section(model.showsAccountTags ? LocalizedStringKey("Correspondence in \(model.account.map { model.label(of: $0) } ?? "")") : LocalizedStringKey("Correspondence")) {
            if let threads {
                if threads.isEmpty {
                    Text("No mail with this contact yet").foregroundStyle(Slyy.muted)
                } else {
                    VStack(spacing: 0) {
                        ForEach(threads) { t in
                            ThreadRow(thread: t, me: model.account?.email, mine: model.account?.myAddresses ?? [], phone: phone)
                                .contentShape(Rectangle())
                                #if os(macOS)
                                .onTapGesture(count: 2) { openWindow(value: t.latest) }
                                .help("Double-click to open")
                                #else
                                .onTapGesture { model.phonePath.append(t.latest) } // opens in the Mail tab
                                #endif
                        }
                    }
                }
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .task(id: contact.key) {
            threads = nil
            threads = await model.correspondence(with: contact.emailAddresses.map(\.address))
        }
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
                if let tag = model.accountTag(contact.accountID) {
                    AccountTagLabel(tag: tag, titled: true).font(Slyy.font(13)).foregroundStyle(Slyy.muted)
                }
                if !contact.nickname.isEmpty && contact.nickname != contact.displayName {
                    Text(contact.nickname)
                        .font(Slyy.font(13))
                        .foregroundStyle(Slyy.muted)
                }
            }
            Spacer(minLength: 0)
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
