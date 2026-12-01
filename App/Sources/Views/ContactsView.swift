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
                    pillButton("Reload", icon: "arrow.clockwise", busy: model.isLoadingContacts, help: "Load the contacts from the server again") {
                        Task { await model.loadContacts(force: true) }
                    }
                }
                if model.showsAccountTags || model.contactsLoaded {
                    HStack(spacing: 8) {
                        if model.showsAccountTags { accountFilter }
                        Spacer(minLength: 0)
                        if model.contactsLoaded {
                            Text("\(list.count) contacts")
                                .font(Slyy.font(12))
                                .foregroundStyle(Slyy.muted)
                                .lineLimit(1)
                        }
                    }
                }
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

            ScrollViewReader { proxy in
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
                // A contact picked in the overview: the list shows its row too.
                .onChange(of: model.selectedContactID) { _, key in
                    if !phone, let key { withAnimation { proxy.scrollTo(key) } }
                }
            }
        }
        .background(Color.white)
        #if os(iOS)
        .toolbar(.hidden, for: .navigationBar)
        #endif
        .task(id: model.account?.id) { await model.loadContacts(force: false) }
    }

    /// Several accounts: which account's contacts to list, one menu (All accounts · <label> · …) that never outgrows
    /// the list column; its button shows the account's dot and label, cut short.
    var accountFilter: some View {
        let shown = model.calendarAccounts.first { $0.id == model.shownContactsAccount }
        let title = shown.map { model.label(of: $0) } ?? String(localized: "All accounts")
        return Menu {
            Picker("Account", selection: Binding<UUID?>(get: { model.shownContactsAccount }, set: { model.contactsAccountFilter = $0 })) {
                Text("All accounts").tag(UUID?.none)
                ForEach(model.calendarAccounts) { a in
                    Text(model.label(of: a)).tag(UUID?.some(a.id))
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: 6) {
                if let shown {
                    Circle().fill(model.color(of: shown)).frame(width: 8, height: 8)
                } else {
                    Circle().strokeBorder(Slyy.muted, lineWidth: 1).frame(width: 8, height: 8)
                }
                Text(title.count > 28 ? String(title.prefix(27)) + "…" : title)
                    .font(Slyy.font(13))
                    .foregroundStyle(Slyy.ink)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Slyy.muted)
            }
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(Color.white)
            .hairlineBorder(Slyy.lineStrong)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Which account’s contacts to list")
        .accessibilityLabel(Text("Account: \(title)"))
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

/// Desktop right pane: the selected contact (× or Esc goes back), or the overview.
struct ContactDetailPane: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let c = model.selectedContact {
            ContactDetailView(contact: c)
                .id(c.key) // another contact starts at the top, its correspondence loading
                .background(hiddenShortcut("Back to overview", model.typingInField ? nil : KeyboardShortcut(.escape, modifiers: [])) {
                    model.selectedContactID = nil
                })
                #if os(macOS)
                .onExitCommand { model.selectedContactID = nil }
                #endif
        } else {
            ContactsOverview()
        }
    }
}

/// Nothing selected (#199): who you were recently in touch with and who was added last, from data Mailr already
/// has; a click shows the contact. Empty address book: the empty pane.
struct ContactsOverview: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let recent = model.recentlyInTouch
        let added = Array(model.filteredContacts.prefix(5))
        if model.addressBookContacts.isEmpty || (recent.isEmpty && added.isEmpty) {
            emptyPane("person.crop.circle", .system(size: 34, weight: .light), Text(verbatim: ""))
                .background(Color.white)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    if !recent.isEmpty {
                        VStack(alignment: .leading, spacing: 0) {
                            SectionLabel("Recently in touch").padding(.bottom, 6)
                            ForEach(recent) { r in recentRow(r) }
                            Text("Contacts in your latest mail, newest first. A click shows the contact.")
                                .hint()
                                .padding(.top, 8)
                        }
                    }
                    if !added.isEmpty {
                        VStack(alignment: .leading, spacing: 0) {
                            SectionLabel("Recently added").padding(.bottom, 8)
                            AddressFlow(spacing: 8) {
                                ForEach(added, id: \.key) { c in chip(c) }
                            }
                            Text("The first five of the list (newest first). New people come from a mail: click the sender ▸ Add to address book. Cards are edited on the server.")
                                .hint()
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.top, 10)
                        }
                    }
                }
                .frame(maxWidth: 560, alignment: .leading)
                .padding(24)
                #if os(macOS)
                .padding(.top, 16)
                #endif
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(Slyy.body)
            .foregroundStyle(Slyy.ink)
            .background(Color.white)
        }
    }

    /// Avatar, name, the mail's subject and time (a click shows the contact), then Write mail and Video call.
    func recentRow(_ r: RecentContact) -> some View {
        let name = r.contact.displayName.isEmpty ? r.address.address : r.contact.displayName
        return HStack(spacing: 10) {
            Button { model.selectedContactID = r.contact.key } label: {
                HStack(spacing: 10) {
                    InitialsAvatar(name: name, size: 24)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(name)
                            .font(Slyy.font(14, .semibold))
                            .lineLimit(1)
                        Text(MessageBody.subjectLine(r.message.subject))
                            .font(Slyy.font(12))
                            .foregroundStyle(Slyy.muted)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Text(MessageRow.shortDate(r.message.date))
                        .font(Slyy.font(12))
                        .foregroundStyle(Slyy.muted)
                        .lineLimit(1)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Show this contact")
            iconButton(SlyyIcon.mail, help: "Write mail", label: Text("Write mail to \(name)")) {
                model.compose(.to(r.address))
            }
            iconButton(SlyyIcon.video, help: "Video call", label: Text("Video call with \(name)")) {
                model.call([r.address])
            }
        }
        .padding(.vertical, 7)
        .bottomHairline()
    }

    func iconButton(_ icon: String, help: LocalizedStringKey, label: Text, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 13))
                .foregroundStyle(Slyy.muted)
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(label)
    }

    /// A small chip: avatar, name and the day the card last changed (REV).
    func chip(_ c: Contact) -> some View {
        Button { model.selectedContactID = c.key } label: {
            HStack(spacing: 7) {
                InitialsAvatar(name: c.displayName, size: 20)
                Text(c.displayName.isEmpty ? String(localized: "No name") : c.displayName)
                    .font(Slyy.font(13))
                    .lineLimit(1)
                if let rev = c.revision {
                    Text(rev.formatted(.dateTime.day().month(.abbreviated)))
                        .font(Slyy.font(11))
                        .foregroundStyle(Slyy.muted)
                        .lineLimit(1)
                }
            }
            .padding(.leading, 4)
            .padding(.trailing, 10)
            .frame(height: 28)
            .background(Color.white)
            .hairlineBorder()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
                                Button { model.compose(.to(a)) } label: {
                                    Text("Write mail").font(Slyy.font(13)).contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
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
                                        .contentShape(Rectangle())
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
                        NotesText(text: contact.note)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if !contact.emails.isEmpty { correspondence }
            }
            .frame(maxWidth: phone ? CGFloat.infinity : 640, alignment: .leading) // the text column, as in the overview
            .padding(phone ? 18 : 24)
            #if os(macOS)
            .padding(.top, 16)
            #endif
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
                            ThreadRow(thread: t, mine: model.account?.myAddresses ?? [], phone: phone)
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
            Spacer(minLength: phone ? 0 : 32) // room for the ×
        }
        .padding(.bottom, 14)
        .bottomHairline()
        .overlay(alignment: .topTrailing) {
            if !phone { // iPhone: the navigation bar's Back
                Button { model.selectedContactID = nil } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Slyy.muted)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Back to overview")
                .accessibilityLabel("Close contact")
            }
        }
    }

    @ViewBuilder
    var avatar: some View {
        #if os(macOS)
        let photo = contact.photo.flatMap(NSImage.init(data:)).map(Image.init(nsImage:))
        #else
        let photo = contact.photo.flatMap(UIImage.init(data:)).map(Image.init(uiImage:))
        #endif
        if let photo {
            photo.resizable().scaledToFill().frame(width: 52, height: 52).clipShape(Circle())
        } else {
            InitialsAvatar(name: contact.displayName, size: 52)
        }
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
