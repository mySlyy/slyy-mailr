import XCTest
import SwiftUI
import SlyyMailKit
import UniformTypeIdentifiers
@testable import SlyyMailr

@MainActor
final class AppLogicTests: XCTestCase {
    func testFontsAreBundledAndLoad() {
        Slyy.registerFonts()
        for name in ["HankenGrotesk-Regular", "HankenGrotesk-Medium", "HankenGrotesk-SemiBold", "HankenGrotesk-Bold", "MartianMono-Regular", "MartianMono-Medium"] {
            #if os(macOS)
            XCTAssertNotNil(NSFont(name: name, size: 14), "\(name) missing from the app bundle")
            #else
            XCTAssertNotNil(UIFont(name: name, size: 14), "\(name) missing from the app bundle")
            #endif
        }
    }

    func testPreviewUsesTheMailTextSizeOfTheWriter() {
        let preview = MailHTMLView.document("<p>Hi</p>", allowRemote: false, textSize: Slyy.mailTextSize)
        XCTAssertTrue(preview.contains("font-size: 15px;"))
        XCTAssertFalse(MailHTMLView.document("<p>Hi</p>", allowRemote: false).contains("font-size:"), "nil: the system size")
        #if os(macOS)
        XCTAssertEqual(MailHTMLView.defaultTextSize, Slyy.mailTextSize)
        #else
        XCTAssertNil(MailHTMLView.defaultTextSize)
        #endif
    }

    /// One mail column for reader, conversation window and writer: it widens with ⌘+ instead of reflowing the bigger
    /// text into a narrow strip, and a 600 px newsletter still fits in a conversation's message box at every zoom step.
    func testMailColumnScalesWithTheZoom() {
        XCTAssertEqual(Slyy.mailTextInset(zoom: 1), 24, "text at 100 % starts where headers and action bars do")
        XCTAssertEqual(Slyy.mailColumnWidth(zoom: 1), 738)
        XCTAssertEqual(Slyy.mailColumnWidth(zoom: 2), 1460)
        XCTAssertEqual(Slyy.mailFontSize(zoom: 1.5), 22.5)
        var last: CGFloat = 0
        for z in AppModel.zoomSteps.map({ CGFloat($0) }) {
            let column = Slyy.mailColumnWidth(zoom: z)
            XCTAssertGreaterThan(column, last, "wider at \(z)")
            last = column
            // The text's line length grows with the text (the insets are small next to it).
            XCTAssertEqual(column - 2 * Slyy.mailTextInset(zoom: z), Slyy.mailMeasure * z, accuracy: 1)
            // Conversation window: column padding, the message box's padding (14) and border; inside, the mail's margins.
            let webView = column - 2 * Slyy.mailColumnPadding - 2 * 14 - 2
            XCTAssertGreaterThanOrEqual(webView, (600 + 2 * Slyy.mailDocumentMargin) * z, "a 600 px newsletter fits at \(z)")
        }
    }

    /// The single reader's web view spans the pane; its text keeps the column's measure, centred, its margin kept.
    func testReaderDocumentCentresTheMeasure() {
        let doc = MailHTMLView.document("<p>Hi</p>", allowRemote: false, measure: Slyy.mailMeasure)
        XCTAssertTrue(doc.contains("body { max-width: 690px; margin: 16px auto; padding: 0 16px; }"))
        let plain = MailHTMLView.document("<p>Hi</p>", allowRemote: false)
        XCTAssertFalse(plain.contains("max-width: 690px"), "conversations and the preview: as wide as their view")
        XCTAssertTrue(plain.contains(" margin: 16px; word-wrap"))
    }

    func testUntouchedNewMessageIgnoresSignature() {
        let sig = "https://slyy.ai | Business Agents"
        let d = ComposeDraft(body: "\n\n-- \n" + sig)
        let opened = d.contentKey(signature: sig)
        XCTAssertFalse(d.isEmpty, "the signature alone makes the body non-empty")
        XCTAssertEqual(d.contentKey(signature: sig), opened, "only the signature: nothing written")
        var other = d
        other.body = "\n\n-- \nAnna · Slyy"
        XCTAssertEqual(other.contentKey(signature: "Anna · Slyy"), opened, "switching the sender swaps the signature, still nothing written")
        var typed = d
        typed.body = "Hallo\n\n-- \n" + sig
        XCTAssertNotEqual(typed.contentKey(signature: sig), opened)
        var addressed = d
        addressed.to = "bob@example.com"
        XCTAssertNotEqual(addressed.contentKey(signature: sig), opened)
    }

    /// One "changed?" test (CR51): the quote, the sender and attachment contents count; the signature alone doesn't.
    func testDraftFingerprintCoversQuoteSenderAndAttachments() {
        let sig = "Anna"
        var d = ComposeDraft(body: ComposeDraft.signatureBlock(sig), quoted: "\n\n> Original")
        d.from = SenderIdentity(email: "anna@slyy.ai")
        let opened = d.contentKey(signature: sig)
        XCTAssertEqual(d.contentKey(signature: sig), opened, "signature-only body: untouched")
        var quoteEdited = d
        quoteEdited.quoted = "\n\n> Original, trimmed"
        XCTAssertNotEqual(quoteEdited.contentKey(signature: sig), opened, "editing only the quote is a change")
        XCTAssertNotEqual(quoteEdited.fingerprint, d.fingerprint)
        var otherSender = d
        otherSender.from = SenderIdentity(email: "info@slyy.ai")
        XCTAssertNotEqual(otherSender.fingerprint, d.fingerprint, "a From change is saved")
        var a = d, b = d
        a.attachments = [OutgoingAttachment(filename: "x.pdf", mimeType: "application/pdf", data: Data([1]))]
        b.attachments = [OutgoingAttachment(filename: "y.pdf", mimeType: "application/pdf", data: Data([1]))]
        XCTAssertNotEqual(a.fingerprint, b.fingerprint, "a replaced attachment is a change")
    }

    func testComposeAddsVideoLinkAndKeepsBccOutOfHeaders() {
        var d = ComposeDraft(to: "\"Schott, Jürgen\" <j@schott.de>, bob@slyy.ai", subject: "Angebot", body: "Hallo")
        d.bcc = "secret@slyy.ai"
        d.videoURL = URL(string: "https://vid.rocket.re-cloud.io/slyy-abc")
        let m = d.message(from: EmailAddress(name: "Anna", address: "anna@slyy.ai"))
        XCTAssertEqual(m.to.map(\.address), ["j@schott.de", "bob@slyy.ai"])
        XCTAssertEqual(m.envelopeRecipients, ["j@schott.de", "bob@slyy.ai", "secret@slyy.ai"])
        XCTAssertTrue(m.text.hasPrefix("Join video call"))
        XCTAssertTrue(m.text.contains("https://vid.rocket.re-cloud.io/slyy-abc"))
        XCTAssertTrue(m.text.hasSuffix("Hallo"))
        XCTAssertFalse(String(decoding: m.render(), as: UTF8.self).contains("secret@slyy.ai"))
    }

    func testOverlappingEventsGetSeparateColumns() {
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        let a = CalendarEvent(uid: "a", summary: "A", start: base, end: base.addingTimeInterval(7200))
        let b = CalendarEvent(uid: "b", summary: "B", start: base.addingTimeInterval(1800), end: base.addingTimeInterval(3600))
        let c = CalendarEvent(uid: "c", summary: "C", start: base.addingTimeInterval(9000), end: base.addingTimeInterval(9600))
        let l = TimeGridView.layout([a, b, c])
        XCTAssertEqual(l["a"]?.0, 0); XCTAssertEqual(l["a"]?.1, 2)
        XCTAssertEqual(l["b"]?.0, 1); XCTAssertEqual(l["b"]?.1, 2)
        XCTAssertEqual(l["c"]?.0, 0); XCTAssertEqual(l["c"]?.1, 1)
    }

    func testCalendarColours() {
        XCTAssertNotNil(Color(hex: "#2B3BFF"))
        XCTAssertNotNil(Color(hex: "#2B3BFFCC"))
        XCTAssertNil(Color(hex: "blue"))
    }

    func testGmailAndWorkspacePointToAppPasswords() {
        let gmail = KnownProvider.google.settings(email: "anna@gmail.com")
        let text = SignInError.explain(IMAPError.authenticationFailed("[ALERT] Application-specific password required"), settings: gmail)
        XCTAssertTrue(text.contains("Google") && text.contains("app password"), text)
        let workspace = KnownProvider.google.settings(email: "anna@firma.de")
        XCTAssertTrue(SignInError.explain(SMTPError.unexpectedReply(command: "AUTH PLAIN", code: 535, text: "bad"), settings: workspace).contains("Google"),
                      "a Workspace domain gets the Google hint too")
        let own = AccountSettings(email: "anna@slyy.ai", imap: ServerEndpoint(host: "mail.slyy.ai", port: 993, security: .tls), smtp: ServerEndpoint(host: "mail.slyy.ai", port: 465, security: .tls))
        XCTAssertFalse(SignInError.explain(IMAPError.authenticationFailed("no"), settings: own).contains("app password"))
        // The settings offer Google's app-password guide when a login is refused for that reason.
        XCTAssertEqual(SignInError.appPasswordProvider(IMAPError.authenticationFailed("[ALERT] Application-specific password required"), settings: gmail), KnownProvider.google)
        XCTAssertNil(SignInError.appPasswordProvider(IMAPError.authenticationFailed("Mailbox full"), settings: gmail))
        XCTAssertNil(SignInError.appPasswordProvider(IMAPError.authenticationFailed("[AUTHENTICATIONFAILED] Invalid credentials"), settings: own))
        XCTAssertNil(SignInError.appPasswordProvider(TransportError.timeout, settings: gmail))
        let s = AccountSettings(email: "anna@slyy.ai", imap: ServerEndpoint(host: "mail.mc1.simplify-erp.de", port: 993, security: .tls), smtp: ServerEndpoint(host: "mail.mc1.simplify-erp.de", port: 587, security: .startTLS))
        XCTAssertTrue(SignInError.explain(IMAPError.authenticationFailed("x"), settings: s).contains("password"))
        XCTAssertTrue(SignInError.explain(TransportError.timeout, settings: s).contains("mail.mc1.simplify-erp.de"))
    }

    func testDraftFromAliasAndReplyPicksAlias() {
        let m = AppModel.sample()
        XCTAssertEqual(m.identities.map(\.email), ["anna@slyy.ai", "info@slyy.ai"])
        var d = ComposeDraft(to: "k@x.de")
        d.from = m.identities[1]
        XCTAssertEqual(d.message(from: m.account!.address).from.address, "info@slyy.ai")
        XCTAssertEqual(d.message(from: m.account!.address).from.name, "Slyy Info")
        m.compose(.reply(ParsedMessage(data: Data("From: k@x.de\r\nTo: info@slyy.ai\r\nSubject: Frage\r\n\r\nx\r\n".utf8))))
        XCTAssertEqual(m.composeDraft?.from?.email, "info@slyy.ai")
        XCTAssertTrue(m.composeDraft?.body.contains("Slyy · info@slyy.ai") == true, "alias signature used")
        XCTAssertTrue(m.isMine("INFO@slyy.ai"))
    }

    func testEachSettingsSectionSavesOnlyItsOwnFields() async throws {
        let m = AppModel.sample()
        var state = SaveState()
        let binding = Binding(get: { state }, set: { state = $0 })
        let before = try XCTUnwrap(m.account)
        let ok = await saveSection(m, state: binding, reconnect: false, apply: { $0.jitsiURL = "https://meet.slyy.ai" })
        XCTAssertTrue(ok)
        XCTAssertTrue(state.saved)
        XCTAssertEqual(m.account?.jitsiURL, "https://meet.slyy.ai")
        XCTAssertEqual(m.account?.imap, before.imap, "other sections are untouched")
        XCTAssertEqual(m.account?.aliases, before.aliases)
        XCTAssertEqual(SettingsTab.mail.sections.first, .accounts, "the account list comes first")
        XCTAssertEqual(SettingsTab.mail.sections.dropFirst().first, .account)
        XCTAssertTrue(SettingsTab.mail.sections.contains(.senders))
        XCTAssertEqual(SettingsTab.calendar.sections, [.calendarServer, .calendars, .booking])
        XCTAssertEqual(SettingsTab.video.sections, [.videoServer], "one page: the meeting link")
        UserDefaults.standard.removeObject(forKey: "accounts.v1")
    }

    // MARK: Several accounts

    /// Forgets the account list and the shown account a test stored.
    func forgetStoredAccounts() { ["accounts.v1", "activeAccount"].forEach { UserDefaults.standard.removeObject(forKey: $0) } }

    /// The sample's account and `secondAccount()` (with `unread` unread mails, if any), both set up in `m`.
    func twoAccounts(_ m: AppModel, unread: Int? = nil) throws -> (AccountSettings, AccountSettings) {
        let work = try XCTUnwrap(m.account), privat = secondAccount()
        m.setSampleAccounts([work, privat], otherUnread: unread.map { [privat.id: $0] } ?? [:])
        return (work, privat)
    }

    func secondAccount(_ email: String = "anna.weber@posteo.de", label: String? = "Privat",
                       caldav: String = "") -> AccountSettings {
        var a = AccountSettings(email: email, displayName: "Anna Weber", imap: ServerEndpoint(host: "posteo.de", port: 993, security: .tls),
                                smtp: ServerEndpoint(host: "posteo.de", port: 465, security: .tls), caldavURL: caldav)
        a.label = label
        return a
    }

    func testAccountNamesColoursAndOtherUnread() throws {
        let m = AppModel.sample()
        defer { forgetStoredAccounts() }
        let (work, privat) = try twoAccounts(m, unread: 3)
        XCTAssertEqual(m.label(of: work), "slyy.ai", "no label: the domain")
        XCTAssertEqual(m.label(of: privat), "Privat")
        XCTAssertEqual(m.color(of: work), Color(sixDigitHex: "#2B3BFF"))
        XCTAssertEqual(m.color(of: privat), Color(sixDigitHex: "#1F9D55"))
        XCTAssertEqual(m.otherUnreadSummary, "3 unread in Privat")
        let third = secondAccount("r3@example.com", label: nil)
        m.setSampleAccounts([work, privat, third], otherUnread: [privat.id: 3, third.id: 2])
        XCTAssertEqual(m.otherUnreadSummary, "5 unread in 2 other accounts")
        m.setSampleAccounts([work, privat, third], shown: privat.id, otherUnread: [third.id: 0])
        XCTAssertNil(m.otherUnreadSummary, "the shown account and accounts without unread mail are not mentioned")

        // Naming or colouring another account changes only that one; the shown account stays.
        var renamed = third
        renamed.label = "Test"
        renamed.colorHex = "#8E44AD"
        m.saveSettings(renamed)
        XCTAssertEqual(m.account?.id, privat.id)
        XCTAssertEqual(m.accounts.map(\.id), [work.id, privat.id, third.id], "stored order kept")
        XCTAssertEqual(m.label(of: m.accounts[2]), "Test")
        XCTAssertEqual(m.color(of: m.accounts[2]), Color(sixDigitHex: "#8E44AD"))
        let stored = try JSONDecoder().decode([AccountSettings].self, from: XCTUnwrap(UserDefaults.standard.data(forKey: "accounts.v1")))
        XCTAssertEqual(stored.map(\.id), [work.id, privat.id, third.id])
        XCTAssertEqual(UserDefaults.standard.string(forKey: "activeAccount"), privat.id.uuidString)
    }

    func testRemovingAnotherAccountKeepsTheShownOne() async throws {
        let m = AppModel.sample()
        defer { forgetStoredAccounts() }
        let (work, privat) = try twoAccounts(m, unread: 3)
        let shownMessages = m.messages.count
        await m.removeAccount(privat.id)
        XCTAssertEqual(m.account?.id, work.id)
        XCTAssertEqual(m.accounts.map(\.id), [work.id])
        XCTAssertNil(m.otherUnread[privat.id])
        XCTAssertEqual(m.messages.count, shownMessages, "the shown account's state is untouched")
    }

    // MARK: Settings export and import (#200)

    func testSettingsFileImportsIntoAnotherDevice() throws {
        let m = AppModel.sample()
        let other = AppModel.sample()
        let oldDelay = other.sendDelay, oldImages = other.imageSenders, oldNotJunk = other.notJunkSenders
        defer {
            other.sendDelay = oldDelay
            other.imageSenders = oldImages
            other.notJunkSenders = oldNotJunk
            forgetStoredAccounts()
        }
        let (work, privat) = try twoAccounts(m)
        var t = m.exportTransfer(recentRecipients: false)
        XCTAssertEqual(t.payload.accounts.map(\.id), [work.id, privat.id], "all accounts in their order")
        XCTAssertEqual(t.payload.defaultAccount, work.id)
        XCTAssertEqual(t.payload.preferences.threaded, m.threaded)
        XCTAssertTrue(t.payload.local.recentRecipients.isEmpty, "recent recipients only when chosen")
        t.payload.secrets = SettingsTransfer.Secrets(passwords: [work.id.uuidString: "pw-work", privat.id.uuidString: "pw-privat"])
        t.payload.preferences.sendDelay = 30
        t.payload.local.imageSenders = ["News@Shop.de"]
        let decoded = try SettingsTransfer.decode(t.encoded())

        // The other device already has the work address (under its own id): kept by default, Privat is added.
        var mine = work
        mine.id = UUID()
        mine.label = "Mine"
        other.setSampleAccounts([mine])
        var stored: [UUID: String] = [:]
        let r = other.importSettings(decoded, choices: [:], preferences: true, lists: true, storePassword: { pw, id in stored[id] = pw })
        XCTAssertEqual(r.kept, [mine.id])
        XCTAssertEqual(other.accounts.map(\.id), [mine.id, privat.id], "imported accounts go to the end")
        XCTAssertEqual(other.accounts[0].label, "Mine", "kept as it was")
        XCTAssertEqual(stored, [privat.id: "pw-privat"], "only imported accounts get the file's password")
        XCTAssertEqual(other.account?.id, mine.id, "the shown account stays")
        XCTAssertEqual(other.sendDelay, 30)
        XCTAssertTrue(other.imageSenders.contains("news@shop.de"), "lists are lower-cased and joined")

        // Replace: the file's settings under the local id, so its password lands there.
        stored = [:]
        let replaced = other.importSettings(decoded, choices: [work.id: .replace, privat.id: .skip], preferences: false, lists: false,
                                            storePassword: { pw, id in stored[id] = pw })
        XCTAssertEqual(replaced.replaced, [mine.id])
        XCTAssertEqual(other.accounts.first { a in a.id == mine.id }?.label, work.label)
        XCTAssertEqual(stored, [mine.id: "pw-work"])
    }

    /// CRIE-CG-006: an account whose password cannot be stored is not imported; a replaced one keeps its settings.
    func testImportSkipsAccountsWhosePasswordCannotBeStored() throws {
        struct Refused: Error {}
        let m = AppModel.sample()
        let other = AppModel.sample()
        defer { forgetStoredAccounts() }
        let (work, privat) = try twoAccounts(m)
        var t = m.exportTransfer(recentRecipients: false)
        t.payload.secrets = SettingsTransfer.Secrets(passwords: [work.id.uuidString: "pw-work", privat.id.uuidString: "pw-privat"])
        var mine = work
        mine.id = UUID()
        mine.label = "Mine"
        other.setSampleAccounts([mine])
        var stored: [UUID: String] = [:]
        let r = other.importSettings(t, choices: [work.id: .replace, privat.id: .add], preferences: false, lists: false,
                                     storePassword: { pw, id in
                                         if pw == "pw-work" { throw Refused() }
                                         stored[id] = pw
                                     })
        XCTAssertEqual(other.accounts.first { $0.id == mine.id }?.label, "Mine", "the failed replacement keeps my settings")
        XCTAssertEqual(r.replaced, [])
        XCTAssertEqual(r.added, [privat.id], "the other account is imported")
        XCTAssertEqual(stored, [privat.id: "pw-privat"])
        XCTAssertEqual(other.importFailures.count, 1)
        XCTAssertTrue(other.importFailures[0].contains(work.email))
    }

    func testImportedPreferencesAreCheckedAndRemapped() {
        let m = AppModel.sample()
        let old = (m.bodyZoom, m.replyColorHex, m.sendDelay, m.hiddenCalendarAccounts)
        defer { m.bodyZoom = old.0; m.replyColorHex = old.1; m.sendDelay = old.2; m.hiddenCalendarAccounts = old.3 }
        let fileID = UUID(), localID = UUID(), unknown = UUID()
        m.applyPreferences(SettingsTransfer.Preferences(bodyZoom: 9, replyColor: "blue", sendDelay: -5, hiddenCalendarAccounts: [fileID, unknown]),
                           idMap: [fileID: localID])
        XCTAssertEqual(m.bodyZoom, 2, "clamped to the largest text step")
        XCTAssertEqual(m.replyColorHex, old.1, "not a colour: skipped")
        XCTAssertEqual(m.sendDelay, 0)
        XCTAssertTrue(m.hiddenCalendarAccounts.contains(localID), "hidden calendar accounts follow the new ids")
        XCTAssertFalse(m.hiddenCalendarAccounts.contains(unknown))
        let line = TransferText.preferences(SettingsTransfer.Preferences(threaded: true, bodyZoom: 1.15, sendDelay: 10))
        XCTAssertEqual(line, "Conversation view, text size 115 %, send after 10 s")
    }

    func testSettingsFileIsOwnerOnlyAndNamedForItsPasswords() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let name = SettingsFile.defaultName(date: Date(timeIntervalSince1970: 1_796_000_000))
        XCTAssertTrue(name.hasPrefix("Slyy Mailr settings 2026-"))
        XCTAssertTrue(name.hasSuffix("(contains passwords).slyysettings"))
        let url = dir.appendingPathComponent(name)
        XCTAssertTrue(SettingsFile.isSettingsFile(url))
        XCTAssertFalse(SettingsFile.isSettingsFile(URL(string: "mailto:anna@slyy.ai")!))
        let t = SettingsTransfer(payload: .init(accounts: [secondAccount()]), appVersion: "test", platform: "macOS")
        try SettingsFile.write(t, to: url)
        try SettingsFile.write(t, to: url) // replacing an existing file keeps the mode
        let mode = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)
        XCTAssertEqual(mode.intValue & 0o777, 0o600)
        XCTAssertEqual(try SettingsFile.read(url).payload.accounts.map(\.email), ["anna.weber@posteo.de"])
        XCTAssertEqual(UTType.slyySettings.identifier, "ai.slyy.mailr.settings")
    }

    func testSwitchingToAnAccountWithoutPasswordAsksForIt() async throws {
        let m = AppModel.sample()
        let work = try XCTUnwrap(m.account)
        let imported = secondAccount() // no Keychain item for its fresh id
        m.setSampleAccounts([work, imported])
        await m.switchAccount(imported.id)
        XCTAssertEqual(m.account?.id, work.id, "not shown without a password")
        XCTAssertTrue(m.askPassword, "the password prompt opens instead of an error")
        XCTAssertEqual(m.passwordFor, imported.id)
        XCTAssertNil(m.errorMessage)
    }

    /// A mail written in one account keeps that account after switching: it goes out through it, not through the
    /// shown one (sendProblem then only checks what that account needs: its password on this device).
    func testMailWrittenInAnotherAccountKeepsItsAccount() throws {
        let m = AppModel.sample()
        let (work, privat) = try twoAccounts(m)
        m.compose(.new)
        var d = try XCTUnwrap(m.composeDraft)
        XCTAssertEqual(d.accountID, work.id)
        d.to = "k@x.de"
        XCTAssertNil(m.sendProblem(d))
        m.setSampleAccounts([work, privat], shown: privat.id)
        XCTAssertFalse(m.belongsToShownAccount(d))
        XCTAssertEqual(m.sendingAccount(d)?.id, work.id, "still sent through the account it was written in")
        XCTAssertEqual(m.sendProblem(d), "The password for anna@slyy.ai is missing on this device. Remove the account and add it again.",
                       "the sample accounts have no password in the Keychain")
        d.accountID = nil
        XCTAssertNil(m.sendProblem(d), "a mail of no particular account goes out from the shown one")
        d.accountID = UUID()
        XCTAssertNil(m.sendingAccount(d))
        XCTAssertEqual(m.sendProblem(d), "The account this mail was written in is no longer on this device. Choose another address under From.")
    }

    /// The From menu: every address of every account, grouped by account in the stored order (the shown one current).
    func testSenderAddressesAreGroupedByAccount() throws {
        let m = AppModel.sample()
        let work = try XCTUnwrap(m.account)
        var privat = secondAccount()
        privat.aliases = [SenderIdentity(name: "Anna", email: "kontakt@posteo.de")]
        m.setSampleAccounts([work, privat], shown: privat.id)
        XCTAssertEqual(m.senderAccounts.map(\.id), [work.id, privat.id])
        XCTAssertEqual(m.senderAccounts.map { $0.identities.map(\.email) }, [["anna@slyy.ai", "info@slyy.ai"], ["anna.weber@posteo.de", "kontakt@posteo.de"]])
        XCTAssertEqual(m.senderAccounts.map { m.label(of: $0) }, ["slyy.ai", "Privat"])
        m.setSampleAccounts([work])
        XCTAssertEqual(m.senderAccounts.map(\.id), [work.id], "one account: one group, as before")
    }

    /// Picking another account's address moves the mail there (sent and saved by it), swaps the signature, forgets the old Drafts UID.
    func testFromAnotherAccountSetsAccountAndSignature() throws {
        let m = AppModel.sample()
        var work = try XCTUnwrap(m.account)
        work.signature = "Anna · Slyy"
        m.setSampleAccount(work)
        var privat = secondAccount()
        privat.signature = "Anna privat"
        m.setSampleAccounts([work, privat])
        m.compose(.new)
        var d = try XCTUnwrap(m.composeDraft)
        XCTAssertEqual(d.body, "\n\n-- \nAnna · Slyy")
        d.body = "Hallo" + d.body
        d.draftUID = 42
        let target = privat.identities[0]
        d.switchSender(to: target, account: privat.id, oldSignature: m.signature(for: work.identities[0], in: work), newSignature: m.signature(for: target, in: privat))
        XCTAssertEqual(d.accountID, privat.id)
        XCTAssertEqual(m.sendingAccount(d)?.id, privat.id)
        XCTAssertEqual(d.from?.email, "anna.weber@posteo.de")
        XCTAssertEqual(d.body, "Hallo\n\n-- \nAnna privat")
        XCTAssertNil(d.draftUID, "the UID was one in the old account's Drafts")
        XCTAssertEqual(d.message(from: privat.address).from.address, "anna.weber@posteo.de")

        // An alias of the same account: the account and the stored copy stay; its own signature comes in.
        d.draftUID = 7
        let alias = work.identities[1]
        d.switchSender(to: alias, account: work.id, oldSignature: "Anna privat", newSignature: m.signature(for: alias, in: work))
        XCTAssertEqual(d.accountID, work.id)
        XCTAssertEqual(d.body, "Hallo\n\n-- \nSlyy · info@slyy.ai")
        XCTAssertNil(d.draftUID, "moved back to the other account")
        d.draftUID = 8
        d.switchSender(to: work.identities[0], account: work.id, oldSignature: "Slyy · info@slyy.ai", newSignature: m.signature(for: work.identities[0], in: work))
        XCTAssertEqual(d.draftUID, 8, "same account: the Drafts copy stays")
        XCTAssertEqual(d.body, "Hallo\n\n-- \nAnna · Slyy")
    }

    /// The old per-address text moves into the library and stays that address's default; the chip's swaps (Auto → a pick
    /// → No signature → back), an edited block (kept unless Replace), and the block's colour in the HTML part.
    func testSignatureSwapsAndDefaultsPerAlias() throws {
        let m = AppModel.sample()
        m.migrateSignatures()
        let a = try XCTUnwrap(m.account)
        let info = try XCTUnwrap(m.signature(a.identities[1].signatureID))
        XCTAssertEqual(info.text, "Slyy · info@slyy.ai")
        XCTAssertEqual(m.signature(for: a.identities[1], in: a), "Slyy · info@slyy.ai", "the alias's default")
        XCTAssertEqual(m.signature(for: a.identities[0], in: a), "", "the account has none")
        XCTAssertEqual(a.aliases?[0].signature, "", "moved, not copied")

        var d = ComposeDraft(body: "Hallo" + ComposeDraft.signatureBlock(info.text))
        d.swapSignature(info.text, "Anna · Slyy")
        XCTAssertEqual(d.body, "Hallo\n\n-- \nAnna · Slyy")
        XCTAssertEqual(d.signatureText, "Anna · Slyy")
        XCTAssertFalse(d.signatureEdited("Anna · Slyy"))
        d.swapSignature("Anna · Slyy", "")
        XCTAssertEqual(d.body, "Hallo", "No signature: the block and its blank line go")
        d.swapSignature("", "Anna · Slyy")
        XCTAssertEqual(d.body, "Hallo\n\n-- \nAnna · Slyy", "back at the end")
        d.body = d.body.replacingOccurrences(of: "Anna", with: "A.")
        XCTAssertTrue(d.signatureEdited("Anna · Slyy"), "edited by hand")
        d.swapSignature("Anna · Slyy", info.text)
        XCTAssertEqual(d.body, "Hallo\n\n-- \nA. · Slyy", "an edited block stays")
        d.swapSignature("Anna · Slyy", info.text, force: true)
        XCTAssertEqual(d.body, "Hallo\n\n-- \nSlyy · info@slyy.ai", "Replace")
        d.signatureColor = "#1F5F6B"
        let block = "<div style=\"color:#1F5F6B\"><div style=\"white-space:pre-wrap\">-- <br>Slyy"
        XCTAssertTrue(d.html.contains(block), d.html)
        XCTAssertTrue(d.plainText.hasSuffix("-- \nSlyy · info@slyy.ai"), "no colour in the text part")
    }

    func testSettingsSectionsAreGroupedByAccount() {
        let groups = SettingsSection.groups(SettingsTab.mail.sections, accountLabel: "Privat")
        XCTAssertNil(groups[0].title)
        XCTAssertEqual(groups[0].sections, [.accounts])
        XCTAssertEqual(groups[1].title, "For Privat")
        XCTAssertEqual(groups[1].sections, [.account, .senders, .servers])
        XCTAssertEqual(groups[2].title, "All accounts")
        XCTAssertTrue(groups[2].sections.starts(with: [.reading, .signatures, .assistant]))
        XCTAssertEqual(SettingsSection.groups(SettingsTab.calendar.sections, accountLabel: "Slyy").map(\.title), ["For Slyy"])
    }

    func testNewMailStartsFromTheDefaultSender() throws {
        let m = AppModel.sample()
        m.compose(.new)
        XCTAssertEqual(m.composeDraft?.from?.email, "anna@slyy.ai")
        var a = try XCTUnwrap(m.account)
        a.defaultSender = "info@slyy.ai"
        m.setSampleAccount(a)
        m.compose(.new)
        XCTAssertEqual(m.composeDraft?.from?.email, "info@slyy.ai")
        XCTAssertTrue(m.composeDraft?.body.contains("Slyy · info@slyy.ai") == true, "the default's signature")
        m.compose(.mailto(URL(string: "mailto:k@x.de?body=Hallo")!))
        XCTAssertEqual(m.composeDraft?.from?.email, "info@slyy.ai")
        XCTAssertTrue(m.composeDraft?.body.hasPrefix("Hallo") == true)
    }

    func testVideoCallMailStartsLikeANewMail() throws {
        let m = AppModel.sample()
        var a = try XCTUnwrap(m.account)
        a.defaultSender = "info@slyy.ai"
        m.setSampleAccount(a)
        m.call([EmailAddress(name: "Bob", address: "bob@x.de")])
        XCTAssertEqual(m.composeDraft?.from?.email, "info@slyy.ai", "the default sender, as for a new mail")
        XCTAssertEqual(m.composeDraft?.body, "\n\n-- \nSlyy · info@slyy.ai", "with its signature")
        XCTAssertEqual(m.composeDraft?.to, "Bob <bob@x.de>")
        XCTAssertNotNil(m.composeDraft?.videoURL)
        XCTAssertEqual(ComposeDraft.signatureBlock(""), "")
        XCTAssertEqual(ComposeDraft.signatureBlock("Anna"), "\n\n-- \nAnna")
    }

    func testHeaderDetailsListEveryAddressAndTheChoiceHolds() {
        let p = ParsedMessage(data: Data("From: Anna <a@x.de>\r\nReply-To: r@x.de\r\nTo: Ben <b@x.de>, c@x.de\r\nDate: Tue, 1 Dec 2026 10:00:00 +0100\r\nSubject: Hi\r\n\r\nx\r\n".utf8))
        let d = MailHeaderDetails(p)
        XCTAssertEqual(d.rows.map(\.0), ["From", "Reply-To", "To"], "no Cc row without Cc")
        XCTAssertEqual(d.rows.map { $0.1.map(\.displayValue) }, [["Anna <a@x.de>"], ["r@x.de"], ["Ben <b@x.de>", "c@x.de"]])
        XCTAssertNotNil(d.date)
        XCTAssertNil(d.subject, "the single mail shows its subject above")
        XCTAssertEqual(MailHeaderDetails(p, subject: true).subject, "Hi")
        let m = AppModel.sample()
        XCTAssertFalse(m.showHeaderDetails)
        m.showHeaderDetails = true // one model per session: the next mail opens with its details shown
        XCTAssertTrue(m.showHeaderDetails)
    }

    /// The open message's body, no server needed; loading it (e.g. Reply on a folded message) does not mark it read.
    func testBodiesComeFromTheShownConversationWithoutServer() async throws {
        let m = AppModel.sample()
        let s = try XCTUnwrap(m.messages.first { !$0.isSeen })
        let p = ParsedMessage(data: Data("From: k@x.de\r\nSubject: Termin\r\n\r\nBitte bis 3.12.2030 antworten.\r\n".utf8))
        m.showForTesting(s, message: p, conversation: [s])
        let shown = await m.body(of: s)
        XCTAssertEqual(shown?.subject, "Termin", "the open message's body, no server needed")
        XCTAssertEqual(m.messages.first { $0.id == s.id }?.isSeen, false, "only the reader's timer or a window marks read")
        let suggestion = await m.dateSuggestion(for: s)
        XCTAssertEqual(suggestion, DateMentions.find(in: p.textBody ?? "", sentAt: s.date).first, "found in the shown body")
    }

    /// Opening another mail of the conversation (linked by References) keeps it, its fetches go on; another conversation's mail is not.
    func testMailOfTheSameConversationIsRecognised() throws {
        let m = AppModel.sample()
        let first = nextRowMessage(901, 0, subject: "Angebot", refs: [])
        let reply = nextRowMessage(902, 0, subject: "Angebot", refs: ["<n901@x>"])
        let other = nextRowMessage(903, 0, subject: "Angebot", refs: ["<z@x>"])
        m.showForTesting(first, message: nil, conversation: [])
        XCTAssertTrue(m.isInOpenConversation(reply), "linked by References while the conversation is still looked up")
        XCTAssertFalse(m.isInOpenConversation(other))
    }

    /// A body that can't be loaded ends in "Couldn't load this mail · Try again", never in a spinner without end; without a
    /// connection the reader says why instead of an empty "Couldn't load this mail".
    func testUnloadableBodyShowsTryAgainInsteadOfASpinner() async throws {
        let m = AppModel.sample()
        let s = try XCTUnwrap(m.messages.first)
        let other = try XCTUnwrap(m.messages.dropFirst().first)
        let p = ParsedMessage(data: Data("From: k@x.de\r\nSubject: Termin\r\n\r\nHallo\r\n".utf8))
        m.showForTesting(s, message: p, conversation: [s, other], bodies: [s.id: p])
        await m.unfold(other, focusing: false) // no server answers here
        XCTAssertTrue(m.expandedMessages.contains(other.id))
        XCTAssertNil(m.conversationBodies[other.id])
        XCTAssertEqual(m.bodyErrors[other.id]?.isEmpty, false, "the section shows Try again with a reason, not a spinner")
        XCTAssertNil(m.errorMessage, "no alert on top of it")
        XCTAssertFalse(m.isLoadingMessage)
        let window = await m.conversationForWindow(other, single: true)
        XCTAssertEqual(window.messages.map(\.id), [other.id])
        let windowBody = await m.windowBody(other)
        XCTAssertNil(windowBody, "the window offers Try again too")
        XCTAssertGreaterThan(AppModel.bodyTimeout, 10)
        XCTAssertLessThanOrEqual(AppModel.bodyTimeout, 60)
    }

    /// A cancelled fetch is "not loaded yet", not "Couldn't load this mail": the card loads again, as does a stale "interrupted" when its
    /// conversation shows again; only a real failure keeps Try again. The body of a mail linked to a conversation being looked up is kept.
    func testCancelledBodyLoadsAgainInsteadOfFailing() async throws {
        let m = AppModel.sample()
        let s = try XCTUnwrap(m.messages.first), other = try XCTUnwrap(m.messages.dropFirst().first)
        let interrupted = AppModel.ReaderError.interrupted.userText, failed = AppModel.ReaderError.notConnected.userText
        m.showForTesting(s, message: nil, conversation: [s, other])
        func cancelledUnfold(tries: Int) async { let t = Task { await m.unfold(other, focusing: false, tries: tries) }; t.cancel(); await t.value }
        func settled() async { for _ in 0..<40 where [nil, interrupted].contains(m.bodyErrors[other.id]) { try? await Task.sleep(for: .milliseconds(200)) } }
        await cancelledUnfold(tries: 1) // e.g. a retry cancelled once more (quick switching, a second window)
        XCTAssertNil(m.bodyErrors[other.id], "loading again, not interrupted")
        await settled()
        XCTAssertEqual(m.bodyErrors[other.id], failed, "the new load's real failure (no server here) offers Try again")
        await cancelledUnfold(tries: 0)
        XCTAssertEqual(m.bodyErrors[other.id], interrupted, "cancelled once more than `tries`: no loop")
        m.reloadCards() // the conversation is shown again
        await settled()
        XCTAssertEqual(m.bodyErrors[other.id], failed, "loaded again")
        m.reloadCards()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(m.bodyErrors[other.id], failed, "a real failure is not retried by itself")
        let original = try XCTUnwrap(m.messages.first { $0.uid == 6 }), reply = try XCTUnwrap(m.messages.first { $0.uid == 3 })
        m.showForTesting(original, message: nil, conversation: []) // conversation still looked up
        XCTAssertTrue(m.wanted(reply, since: -1), "its body is kept")
        XCTAssertFalse(m.wanted(other, since: -1))
    }

    /// The clicked mail loads again after a cancelled fetch too (it showed "interrupted" at once), waiting for the connection; and the
    /// conversation's cards with a stale "interrupted" load again even though the clicked mail failed (before: only after it loaded).
    func testCancelledOpenLoadsAgainAndReloadsTheOtherCards() async throws {
        let m = AppModel.sample()
        let s = try XCTUnwrap(m.messages.first), other = try XCTUnwrap(m.messages.dropFirst().first)
        let interrupted = AppModel.ReaderError.interrupted.userText, failed = AppModel.ReaderError.notConnected.userText
        m.showForTesting(s, message: nil, conversation: [s, other])
        let card = Task { await m.unfold(other, focusing: false, tries: 0) }
        card.cancel()
        await card.value
        XCTAssertEqual(m.bodyErrors[other.id], interrupted)
        let click = Task { await m.open(s) }
        click.cancel()
        await click.value
        XCTAssertNil(m.bodyErrors[s.id], "loading again, not interrupted")
        XCTAssertEqual(m.openSummary?.id, s.id)
        for _ in 0..<40 where [s.id, other.id].contains(where: { [nil, interrupted].contains(m.bodyErrors[$0]) }) { try? await Task.sleep(for: .milliseconds(200)) }
        XCTAssertEqual(m.bodyErrors[s.id], failed, "a real failure (no server here) offers Try again with its reason")
        XCTAssertEqual(m.bodyErrors[other.id], failed, "the other card loaded again too")
        XCTAssertFalse(m.isLoadingMessage)
    }

    /// An attached mail opens in Mailr (a window on the Mac): the window gets a reference, the model keeps the mail.
    func testAttachedMailIsKeptForItsWindow() throws {
        let m = AppModel.sample()
        let eml = "From: k@x.de\r\nSubject: Alt\r\n\r\nalter Text\r\n"
        let reply = "Subject: Re: Alt\r\nContent-Type: multipart/mixed; boundary=\"b\"\r\n\r\n--b\r\nContent-Type: text/plain\r\n\r\nSiehe Anhang\r\n"
            + "--b\r\nContent-Type: message/rfc822\r\nContent-Disposition: attachment\r\n\r\n\(eml)\r\n--b--\r\n"
        let a = try XCTUnwrap(RenderedMessage(ParsedMessage(data: Data(reply.utf8))).files.first)
        XCTAssertTrue(a.isMessage)
        let ref = m.keepAttachedMail(a)
        XCTAssertEqual(ref.filename, "Alt.eml", "named after its subject")
        XCTAssertEqual(ParsedMessage(data: try XCTUnwrap(m.attachedMail(ref)).data).textBody, "alter Text\r\n")
        for _ in 1...5 { _ = m.keepAttachedMail(a) }
        XCTAssertNil(m.attachedMail(ref), "at most five are kept (each can be big)")
        XCTAssertNil(m.attachedMail(AttachedMailRef(id: UUID(), filename: "x.eml")), "after a restart: gone, the window says so")
    }

    func testReopenedDraftKeepsItsAliasBccAndSignatureChoice() throws {
        let a = try XCTUnwrap(AppModel.sample().account)
        let p = ParsedMessage(data: Data("From: Slyy Info <info@slyy.ai>\r\nTo: k@x.de\r\nBcc: Geheim <s@x.de>\r\nSubject: Entwurf\r\nMessage-ID: <d1@slyy.ai>\r\n\r\nHallo\r\n".utf8))
        let draft = AppModel.reopened(p, uid: 7, asDraft: true, account: a)
        XCTAssertEqual(draft.from?.email, "info@slyy.ai", "a draft goes out from the alias it was written from")
        XCTAssertEqual(draft.draftUID, 7)
        XCTAssertEqual(draft.messageID, "<d1@slyy.ai>")
        XCTAssertEqual(draft.bcc, "Geheim <s@x.de>")
        XCTAssertTrue(draft.showCcBcc, "Bcc alone shows the Cc/Bcc fields")
        let again = AppModel.reopened(p, uid: 7, asDraft: false, account: a)
        XCTAssertEqual(again.from?.email, "info@slyy.ai")
        XCTAssertNil(again.draftUID, "Edit as New Message replaces no draft")
        // The chip's choice goes with a draft saved to Drafts (X-Slyy-Signature) and back; the sent mail has no such header.
        let info = Signature(name: "Info", text: "Slyy · info")
        var d = ComposeDraft()
        (d.to, d.body, d.signatureChoice) = ("k@x.de", "Hallo" + ComposeDraft.signatureBlock(info.text), .id(info.id))
        var m = d.message(from: a.address)
        XCTAssertFalse(String(decoding: m.render(), as: UTF8.self).contains("X-Slyy-Signature"), "not on the sent mail")
        m.extraHeaders = DraftExtras.headers(meeting: nil, video: nil, signature: d.signatureChoice)
        let back = AppModel.reopened(ParsedMessage(data: m.render()), uid: 7, asDraft: true, account: a, library: [info])
        XCTAssertEqual(back.signatureChoice, .id(info.id))
        XCTAssertEqual(back.signatureText, info.text, "its block is the one put in: a swap is not asked about")
        let gone = AppModel.reopened(ParsedMessage(data: m.render()), uid: 7, asDraft: true, account: a, library: [])
        XCTAssertNil(gone.signatureChoice, "deleted from the library since: Auto")
    }

    func testAddressBookEmailsFollowTheContacts() {
        let m = AppModel.sample()
        var c = Contact(id: "https://dav.example.org/anna/book/1.vcf")
        c.emails = [Contact.Value(value: "Heiko@Slyy.ai")]
        m.setSampleContacts([c])
        XCTAssertTrue(m.isInAddressBook("heiko@slyy.ai"), "case ignored")
        XCTAssertFalse(m.isInAddressBook("bob@slyy.ai"))
        m.setSampleContacts([])
        XCTAssertFalse(m.isInAddressBook("heiko@slyy.ai"))
    }

    /// A contacts file of its own (and its last-seen file beside it).
    private func tempContactsURL() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("contacts-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir.appendingPathComponent("contacts.json")
    }

    /// Each address once (case ignored); a later name fills an empty one. Written after the delay or on flush.
    func testContactsAreKeptOnceAndWrittenOnFlush() throws {
        let url = try tempContactsURL()
        let store = ContactsStore(url: url, writeDelay: 60)
        store.add([EmailAddress(address: "anna@slyy.ai"), EmailAddress(address: "bob@example.com")])
        store.add([EmailAddress(name: "Anna", address: "Anna@Slyy.ai"), EmailAddress(address: "not an address")])
        XCTAssertEqual(store.contacts.map(\.address), ["anna@slyy.ai", "bob@example.com"])
        XCTAssertEqual(store.contacts.first?.name, "Anna")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "the write waits for its delay")
        store.flush()
        let again = ContactsStore(url: url)
        XCTAssertEqual(again.contacts, store.contacts)
        again.add([EmailAddress(address: "BOB@example.com")])
        XCTAssertEqual(again.contacts.count, 2, "found through the index after loading")
    }

    /// Past the limit the contacts seen longest ago go; the rest keep their order. Last seen survives a restart.
    func testContactsCapKeepsTheMostRecentlySeen() throws {
        let url = try tempContactsURL()
        let a = EmailAddress(address: "a@x.de"), b = EmailAddress(address: "b@x.de"), c = EmailAddress(address: "c@x.de")
        let store = ContactsStore(url: url, limit: 3, writeDelay: 60)
        store.add([a, b, c])
        store.add([a]) // seen again: now more recent than b and c
        store.add([EmailAddress(address: "d@x.de")])
        XCTAssertEqual(store.contacts.map(\.address), ["a@x.de", "c@x.de", "d@x.de"], "b seen longest ago (before c in the list)")
        store.flush()
        let again = ContactsStore(url: url, limit: 3, writeDelay: 60)
        again.add([EmailAddress(address: "e@x.de")])
        XCTAssertEqual(again.contacts.map(\.address), ["a@x.de", "d@x.de", "e@x.de"])
        again.add([b])
        XCTAssertEqual(again.contacts.map(\.address), ["d@x.de", "e@x.de", "b@x.de"], "a was last seen before d")
    }

    /// Suggestions keep their ranking: mail contacts in first-seen order (a repeat doesn't move one), then address-book ones; ≤ limit.
    func testContactSuggestionsKeepTheirOrder() throws {
        let store = ContactsStore(url: try tempContactsURL(), writeDelay: 60)
        store.add([EmailAddress(name: "Zoe", address: "zoe@schott.de"), EmailAddress(name: "Anna Schott", address: "anna@slyy.ai"),
                   EmailAddress(address: "ben@schott.de")])
        store.add([EmailAddress(address: "ben@schott.de"), EmailAddress(address: "zoe@schott.de")])
        store.setDirectory([EmailAddress(name: "Jürgen Schott", address: "j@haustechnik.de"), EmailAddress(address: "anna@slyy.ai")])
        XCTAssertEqual(store.suggestions(for: "schott").map(\.address), ["zoe@schott.de", "anna@slyy.ai", "ben@schott.de", "j@haustechnik.de"])
        XCTAssertEqual(store.suggestions(for: "SCHOTT", limit: 2).map(\.address), ["zoe@schott.de", "anna@slyy.ai"])
        XCTAssertEqual(store.suggestions(for: " ").map(\.address), [])
    }

    func testRepliesAreBlueAndQuoteIsNot() throws {
        let m = AppModel.sample()
        m.blueReplies = true
        defer { UserDefaults.standard.removeObject(forKey: "blueReplies") }
        let orig = ParsedMessage(data: Data("From: k@x.de\r\nTo: anna@slyy.ai\r\nSubject: Frage\r\nMessage-ID: <q1@x.de>\r\n\r\nOriginal text\r\n".utf8))
        m.compose(.reply(orig))
        var d = try XCTUnwrap(m.composeDraft)
        XCTAssertTrue(d.blueReply)
        XCTAssertTrue(d.quoted.contains("> Original text"))
        XCTAssertFalse(d.body.contains("Original text"), "the quote is kept apart from my text")
        d.body = "Meine Antwort" + d.body
        let out = d.message(from: m.account!.address)
        let html = try XCTUnwrap(out.html)
        XCTAssertTrue(html.hasPrefix("<div style=\"color:#2B3BFF\">"), "default: the Slyy dot blue")
        let blueEnd = try XCTUnwrap(html.range(of: "</div></div>"))
        XCTAssertTrue(html[..<blueEnd.lowerBound].contains("Meine Antwort"))
        XCTAssertTrue(html[blueEnd.upperBound...].contains("Original text"), "quote stays outside the blue block")
        XCTAssertTrue(out.text.hasPrefix("Meine Antwort") && out.text.contains("> Original text"))
        XCTAssertEqual(out.inReplyTo, "<q1@x.de>")

        m.compose(.forward(orig))
        XCTAssertEqual(m.composeDraft?.blueReply, true, "my text is in my colour in forwards too")
        let fwd = try XCTUnwrap(m.composeDraft)
        XCTAssertTrue(fwd.quoted.contains("Forwarded message"), "the forwarded mail is the quote, not my text")
        XCTAssertFalse(fwd.body.contains("Forwarded message"))
        let fwdHTML = try XCTUnwrap(fwd.message(from: m.account!.address).html)
        let mineEnd = try XCTUnwrap(fwdHTML.range(of: "</div></div>"))
        XCTAssertTrue(fwdHTML[mineEnd.upperBound...].contains("Forwarded message"), "forwarded block outside my colour")
        m.compose(.new)
        XCTAssertEqual(m.composeDraft?.blueReply, true, "and in new mails")
        m.blueReplies = false
        m.compose(.reply(orig))
        XCTAssertEqual(m.composeDraft?.blueReply, false)
        XCTAssertFalse(m.composeDraft!.message(from: m.account!.address).html!.contains("color:#"))

        m.blueReplies = true
        m.replyColorHex = "#1F8A4C"
        defer { UserDefaults.standard.removeObject(forKey: "replyColor") }
        m.compose(.reply(orig))
        XCTAssertTrue(m.composeDraft!.message(from: m.account!.address).html!.hasPrefix("<div style=\"color:#1F8A4C\">"), "my own colour")
        var evil = try XCTUnwrap(m.composeDraft)
        evil.replyColor = "red;background:url(x)"
        XCTAssertTrue(evil.message(from: m.account!.address).html!.hasPrefix("<div style=\"color:#2B3BFF\">"), "no raw CSS from settings")
        XCTAssertEqual(Color(sixDigitHex: "#2B3BFF")?.hexString, "#2B3BFF")
        XCTAssertNil(Color(sixDigitHex: "blue"))
        XCTAssertNil(Color(sixDigitHex: "#2B3BFFCC"), "reply colours are #RRGGBB only")
    }

    func testAutoSaveKeepsUnsentMailsAcrossACrash() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("journal-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let journal = DraftJournal(directory: dir)
        var d = ComposeDraft(to: "j.schott@schott-haustechnik.de", subject: "Angebot", body: "Guten Tag",
                             quoted: "> Original")
        d.attachments = [OutgoingAttachment(filename: "a.pdf", mimeType: "application/pdf", data: Data([1, 2, 3]))]
        d.draftUID = 42
        journal.save(d)
        var later = ComposeDraft(body: "Zweite Mail")
        journal.save(later)
        // "Crash": nothing removed. The next launch finds both, newest first, with everything restored.
        let back = journal.leftovers()
        XCTAssertEqual(back.count, 2)
        let restored = try XCTUnwrap(back.first { $0.id == d.id })
        XCTAssertEqual(restored.subject, "Angebot")
        XCTAssertEqual(restored.quoted, "> Original")
        XCTAssertEqual(restored.attachments.first?.data, Data([1, 2, 3]))
        XCTAssertEqual(restored.draftUID, 42, "keeps replacing the same server draft")
        // Normal close removes it; an emptied mail is not kept.
        journal.remove(d.id)
        later.body = ""
        journal.save(later)
        XCTAssertTrue(journal.leftovers().isEmpty)
    }

    func testInboxGroupsConversations() {
        let m = AppModel.sample()
        XCTAssertEqual(m.messages.count, 6)
        XCTAssertEqual(m.threads.count, 5, "Jürgen's original and his reply are one conversation")
        let juergen = m.threads.first { $0.subject == "Angebot Wärmepumpe" }
        XCTAssertEqual(juergen?.count, 2)
        XCTAssertEqual(juergen?.unreadCount, 1)
        m.threaded = false
        XCTAssertEqual(m.conversation(of: m.messages[0]).count, 1)
        m.threaded = true
    }

    /// CR11: threads are stored and regrouped when the messages change; conversation(of:) uses the index.
    func testThreadsAreCachedAndFollowTheMessages() throws {
        let m = AppModel.sample()
        m.threaded = true
        let juergen = try XCTUnwrap(m.threads.first { $0.subject == "Angebot Wärmepumpe" })
        for msg in juergen.messages { XCTAssertEqual(m.conversation(of: msg).map(\.id), juergen.messages.map(\.id)) }
        XCTAssertEqual(Set(m.threads), Set(MessageThreads.group(m.messages)))
        let fewer = AppModel.offline(account: nil, messages: m.messages.filter { $0.id != juergen.messages[0].id })
        XCTAssertEqual(Set(fewer.threads), Set(MessageThreads.group(fewer.messages)))
        XCTAssertEqual(fewer.threads.count, 5, "the reply is now a conversation of its own")
        XCTAssertEqual(fewer.conversation(of: juergen.messages[1]).count, 1)
    }

    func testNewMailIsAnnouncedOnceAndNotOnFirstSync() async {
        func msg(_ uid: UInt32, seen: Bool = false) -> MessageSummary {
            MessageSummary(uid: uid, folder: "INBOX", flags: seen ? ["\\Seen"] : [], date: Date(), size: 1, from: [EmailAddress(name: "K", address: "k@x.de")], subject: "S\(uid)")
        }
        XCTAssertNil(MailNotifier.arrivals(in: [msg(5), msg(4)], after: nil), "first sync only sets the baseline")
        let r = MailNotifier.arrivals(in: [msg(8), msg(7, seen: true), msg(6), msg(5)], after: 5)
        XCTAssertEqual(r?.messages.map(\.uid), [8, 6], "new and unread only, newest first")
        XCTAssertEqual(r?.highestUID, 8)
        XCTAssertEqual(MailNotifier.arrivals(in: [msg(8), msg(6)], after: 8)?.messages.count, 0, "nothing twice")
        XCTAssertEqual(MailNotifier.arrivals(in: [], after: 8)?.highestUID, 8, "an empty inbox keeps the mark")

        let store = UserDefaults(suiteName: "notifier-test")!
        store.removePersistentDomain(forName: "notifier-test")
        store.set(false, forKey: "notifyNewMail") // no real notifications from the test host
        let id = UUID()
        await MailNotifier.process(inbox: [msg(3), msg(2)], account: id, store: store)
        XCTAssertEqual(MailNotifier.lastUID(account: id, store: store), 3, "first sync: baseline")
        await MailNotifier.process(inbox: [msg(4), msg(3)], account: id, store: store)
        XCTAssertEqual(MailNotifier.lastUID(account: id, store: store), 4)
    }

    /// The calendar's Agenda: only days with events, in order, within [start, start + window); repeating events on each
    /// occurrence; hidden calendars left out. ‹ › page by the window; d / w / c / a / y switch the view.
    func testAgendaListsDaysWithEventsAndModeKeys() {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let t9 = cal.date(byAdding: .hour, value: 9, to: today)!
        func day(_ n: Int, _ hour: Int = 0) -> Date {
            cal.date(byAdding: .hour, value: hour, to: cal.date(byAdding: .day, value: n, to: today)!)!
        }
        let meeting = CalendarEvent(summary: "Standup", start: day(3, 10), end: day(3, 11))
        var allDay = CalendarEvent(summary: "Messe", start: day(1), end: day(3))
        allDay.isAllDay = true
        let late = CalendarEvent(summary: "Call", start: day(3, 15), end: day(3, 16))
        let outside = [CalendarEvent(summary: "Past", start: day(-1, 8), end: day(-1, 9)),
                       CalendarEvent(summary: "After", start: day(14, 8), end: day(14, 9))]
        let days = CalendarEvent.agenda(from: t9, count: 14, events: [late, meeting, allDay] + outside, today: t9)
        XCTAssertEqual(days.map(\.date), [day(1), day(2), day(3)], "in order, only days with events (not empty today)")
        XCTAssertEqual(days[0].events.map(\.summary), ["Messe"])
        XCTAssertEqual(days[1].events.map(\.summary), ["Messe"], "a two-day event shows on both days")
        XCTAssertEqual(days[2].events.map(\.summary), ["Standup", "Call"])
        XCTAssertTrue(CalendarEvent.agenda(from: t9, count: 3, events: [meeting], today: t9).isEmpty, "ends before day 3")

        var weekly = CalendarEvent(uid: "w", summary: "Jour fixe", start: day(2, 9), end: day(2, 10))
        weekly.recurrence = RecurrenceRule(frequency: .weekly)
        weekly.calendarURL = "https://dav.example.org/team/"
        var hidden = meeting
        hidden.calendarURL = "https://dav.example.org/other/"
        let m = AppModel.offline(account: nil, events: ICalendarReader.expand([weekly, hidden], from: today, to: day(30)))
        m.hiddenCalendars = ["https://dav.example.org/other/"]
        let shown = CalendarEvent.agenda(from: t9, count: CalendarMode.agendaDays, events: m.visibleEvents, today: t9)
        XCTAssertEqual(shown.map(\.date), [day(2), day(9), day(16), day(23)], "each occurrence, no hidden calendar")
        XCTAssertEqual(Set(shown.flatMap(\.events).map(\.summary)), ["Jour fixe"])

        XCTAssertEqual(CalendarMode.switcher, [.day, .week, .month, .agenda])
        let r = m.range(for: t9, mode: .agenda)
        XCTAssertEqual(r.0, today)
        XCTAssertEqual(cal.dateComponents([.day], from: r.0, to: r.1).day, CalendarMode.agendaDays)
        m.calendarMode = .agenda
        m.calendarDate = t9
        m.moveCalendar(by: 1)
        XCTAssertEqual(cal.dateComponents([.day], from: t9, to: m.calendarDate).day, CalendarMode.agendaDays)
        m.calendarMode = .week
        m.moveCalendar(by: -1, in: .agenda)
        XCTAssertEqual(m.calendarDate, t9, "the iPhone's list pages by its window, whatever the desktop mode")

        XCTAssertEqual(CalendarMode.allCases.map(\.shortcut.key.character), ["a", "d", "w", "c", "y"])
        XCTAssertTrue(CalendarMode.allCases.allSatisfy { $0.shortcut.modifiers.isEmpty })
        for mode in [CalendarMode.agenda, .day, .month, .week] {
            m.showCalendar(mode)
            XCTAssertEqual(m.calendarMode, mode)
        }
    }

    /// C, M, N in the main window: the calendar in Month view (also from another view in it), mail back in the folder
    /// shown last, contacts. M in mail stays in its folder.
    func testSectionKeysShowCalendarMonthMailAndContacts() {
        let m = AppModel.sample()
        XCTAssertEqual(AppModel.sectionKeys, ["c": .calendar, "m": .folder("INBOX"), "n": .contacts])
        m.select(.folder("Kunden"))
        m.showSection(.calendar)
        XCTAssertEqual(m.sidebarSelection, .calendar)
        XCTAssertEqual(m.calendarMode, .month, "the sample starts in Week")
        m.showCalendar(.day)
        m.showSection(.calendar)
        XCTAssertEqual(m.calendarMode, .month, "C in the calendar: Month")
        m.showSection(.contacts)
        XCTAssertEqual(m.sidebarSelection, .contacts)
        m.showSection(.folder("INBOX"))
        XCTAssertEqual(m.sidebarSelection, .folder("Kunden"), "the folder shown last, not the Inbox")
        m.select(.folder("Archive"))
        m.showSection(.folder("INBOX"))
        XCTAssertEqual(m.sidebarSelection, .folder("Archive"), "already in mail: stays")
    }

    /// ISO weeks (Monday first, as the grid) at year ends; the agenda panel pages from today by its window, and the
    /// calendar loads the grid and the panel as one span unless the grid is over a year away.
    func testCalendarWeeksAndAgendaPanelPages() {
        let cal = Calendar.current
        func day(_ y: Int, _ m: Int, _ d: Int) -> Date { cal.date(from: DateComponents(year: y, month: m, day: d))! }
        XCTAssertEqual(CalendarMode.week(of: day(2025, 12, 29)), 1, "the week of Thursday 1 Jan 2026")
        XCTAssertEqual(CalendarMode.week(of: day(2026, 12, 28)), 53, "2026 has 53 weeks")
        XCTAssertEqual(CalendarMode.week(of: day(2027, 1, 3)), 53)
        XCTAssertEqual(CalendarMode.week(of: day(2027, 1, 4)), 1)
        let m = AppModel.sample()
        XCTAssertEqual(m.range(for: day(2026, 12, 10), mode: .month).0, day(2026, 11, 30), "grid rows start on Monday")
        XCTAssertEqual(cal.startOfDay(for: m.agendaPanelStart), cal.startOfDay(for: Date()), "the panel starts today")
        m.agendaPanelStart = day(2026, 12, 10)
        m.pageAgendaPanel(by: 1)
        XCTAssertEqual(m.agendaPanelStart, day(2027, 1, 9), "next: one window later")
        m.pageAgendaPanel(by: -2)
        XCTAssertEqual(m.agendaPanelStart, day(2026, 11, 10), "previous: one window earlier")
        m.pageAgendaPanel(by: 0)
        XCTAssertTrue(cal.isDateInToday(m.agendaPanelStart), "Today")
        XCTAssertEqual(CalendarMode.allCases.filter(\.hasAgendaPanel), [.day, .week, .month])
        let grid = m.range(for: day(2026, 12, 10), mode: .month)
        let panel = m.range(for: day(2027, 1, 5), mode: .agenda)
        XCTAssertTrue(CalendarMode.loadSpan(grid, panel: panel) == (day(2026, 11, 30), day(2027, 2, 4)))
        XCTAssertTrue(CalendarMode.loadSpan(grid, panel: nil) == grid)
        let far = m.range(for: day(2029, 6, 1), mode: .month)
        XCTAssertTrue(CalendarMode.loadSpan(far, panel: panel) == far, "a grid years away leaves the panel out")
    }

    /// The calendar's right column: docked only where the window fits it, else over the calendar on demand.
    func testSidePanelPlacement() {
        XCTAssertTrue((1001..<1280).contains(SidePanelPlacement.dockWidth), "docked in the default window, not the smallest")
        func of(wide: Bool, detail: Bool = false, agenda: Bool = true, docked: Bool = true, open: Bool = false) -> SidePanelPlacement {
            .of(wide: wide, detail: detail, agenda: agenda, docked: docked, overlayOpen: open)
        }
        XCTAssertEqual(of(wide: true), .docked)
        XCTAssertEqual(of(wide: true, docked: false), .hidden, "the user hid it")
        XCTAssertEqual(of(wide: true, detail: true, docked: false), .docked, "an open event shows anyway")
        XCTAssertEqual(of(wide: true, agenda: false), .hidden, "Agenda and Year have no column")
        XCTAssertEqual(of(wide: false), .hidden, "narrow: hidden until asked for")
        XCTAssertEqual(of(wide: false, open: true), .overlay)
        XCTAssertEqual(of(wide: false, detail: true, agenda: false), .overlay, "an open event in a narrow window")
        XCTAssertEqual(of(wide: false, agenda: false, open: true), .hidden)
    }

    /// Follow-up tasks: on their due day in the agenda, overdue ones on today, done ones only on their day.
    func testTasksInTheAgendaAndOverdueOnToday() {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let t9 = cal.date(byAdding: .hour, value: 9, to: today)!
        let lastWeek = cal.date(byAdding: .day, value: -5, to: today)!
        let in2 = cal.date(byAdding: .day, value: 2, to: today)!
        let overdue = CalendarTask(uid: "o", summary: "Chase offer", due: lastWeek, isAllDay: true)
        let doneEarlier = CalendarTask(uid: "d", summary: "Done", due: lastWeek, isAllDay: true, isDone: true)
        let soon = CalendarTask(uid: "s", summary: "Call back", due: cal.date(byAdding: .hour, value: 10, to: in2)!)
        let meeting = CalendarEvent(summary: "Standup", start: cal.date(byAdding: .hour, value: 11, to: in2)!, end: cal.date(byAdding: .hour, value: 12, to: in2)!)
        let days = CalendarEvent.agenda(from: t9, count: 14, events: [meeting], tasks: [soon, doneEarlier, overdue],
                                        today: t9)
        XCTAssertEqual(days.map(\.date), [today, in2], "a day with only a task shows; the done task's day is before the list")
        XCTAssertEqual(days[0].tasks.map(\.uid), ["o"], "overdue tasks show on today")
        XCTAssertTrue(days[0].events.isEmpty)
        XCTAssertEqual(days[1].tasks.map(\.uid), ["s"])
        XCTAssertEqual(days[1].events.map(\.summary), ["Standup"])

        // Hiding a calendar hides its tasks too.
        var inOther = soon
        inOther.calendarURL = "https://dav.example.org/other/"
        let m = AppModel.offline(account: nil, tasks: [overdue, inOther])
        m.hiddenCalendars = ["https://dav.example.org/other/"]
        XCTAssertEqual(m.visibleTasks.map(\.uid), ["o"])

        let mail = MessageSummary(uid: 1, folder: "INBOX", date: Date(), size: 1,
                                  from: [EmailAddress(name: "Bob", address: "bob@example.com")], subject: "Re: Angebot", messageID: "<a@b>")
        let title = AppModel.followUpTitle(mail)
        XCTAssertTrue(title.hasSuffix("Angebot") && !title.contains("Re:"), title)
        let task = CalendarTask.followUp(on: mail, title: title, due: in2, allDay: true)
        XCTAssertEqual(task.messageID, "<a@b>")
        XCTAssertEqual(task.mailLine, "From Bob <bob@example.com>: Re: Angebot")
    }

    /// Calendars and contacts of several accounts: every record carries its account (label and colour), Calendar and Contacts filter by
    /// account, calendars are told apart by account and URL. With one calendar account none of that shows and nothing is filtered.
    func testMergedCalendarAndContactsByAccount() throws {
        let keys = ["hiddenCalendarAccounts", "contactsAccountFilter", "accounts.v1", "activeAccount"]
        defer { keys.forEach { UserDefaults.standard.removeObject(forKey: $0) } }
        let work = try XCTUnwrap(AppModel.sample().account)
        let privat = secondAccount(caldav: "https://posteo.de/dav/")
        let url = "https://dav.example.org/anna/calendar/" // the same calendar URL in both accounts
        func cal(_ a: AccountSettings) -> CalDAVCalendar {
            var c = CalDAVCalendar(url: url, name: "Kalender", color: a.id == work.id ? "#2B3BFF" : "#E67E22", ctag: nil, isReadOnly: false)
            c.accountID = a.id
            return c
        }
        func event(_ title: String, _ a: AccountSettings) -> CalendarEvent {
            var e = CalendarEvent(uid: "same-uid", summary: title, start: Date(), end: Date().addingTimeInterval(3600))
            e.calendarURL = url
            e.accountID = a.id
            return e
        }
        func contact(_ name: String, _ a: AccountSettings) -> Contact {
            var c = Contact(id: "https://dav.example.org/anna/book/1.vcf")
            c.fullName = name
            c.accountID = a.id
            return c
        }
        var task = CalendarTask(uid: "t", summary: "Nachfassen", due: Date())
        task.calendarURL = url
        task.accountID = privat.id
        let m = AppModel.offline(account: work, calendars: [cal(work), cal(privat)], events: [event("Jour fixe", work), event("Zahnarzt", privat)], tasks: [task])
        m.setSampleContacts([contact("Heiko Meier", work), contact("Mama", privat)])

        // One calendar account: no tags, no filters; a switch left from before hides nothing.
        m.hiddenCalendarAccounts = [work.id]
        m.contactsAccountFilter = privat.id
        XCTAssertFalse(m.showsAccountTags)
        XCTAssertNil(m.accountTag(work.id))
        XCTAssertEqual(Set(m.visibleEvents.map(\.summary)), ["Jour fixe", "Zahnarzt"])
        XCTAssertEqual(m.filteredContacts.count, 2)
        m.hiddenCalendarAccounts = []
        m.contactsAccountFilter = nil

        // Two: tagged, and filtered by account.
        m.setSampleAccounts([work, privat])
        XCTAssertTrue(m.showsAccountTags)
        XCTAssertEqual(m.accountTag(privat.id)?.label, "Privat")
        XCTAssertEqual(m.accountTag(privat.id)?.color, m.color(of: privat))
        XCTAssertNil(m.accountTag(nil), "untagged records show no account")
        XCTAssertEqual(m.color(of: event("Zahnarzt", privat)), Color(sixDigitHex: "#E67E22"), "each event in its own account's calendar colour")
        m.hiddenCalendars = [cal(privat).id]
        XCTAssertEqual(m.visibleEvents.map(\.summary), ["Jour fixe"], "the same URL switched off in one account only")
        XCTAssertTrue(m.visibleTasks.isEmpty)
        m.hiddenCalendars = []
        m.setCalendarAccount(work.id, shown: false)
        XCTAssertEqual(m.visibleEvents.map(\.summary), ["Zahnarzt"], "an account switched off hides all its calendars")
        XCTAssertEqual(m.visibleTasks.map(\.uid), ["t"])
        XCTAssertEqual(UserDefaults.standard.stringArray(forKey: "hiddenCalendarAccounts"), [work.id.uuidString], "kept on this device")
        m.setCalendarAccount(work.id, shown: true)
        XCTAssertEqual(m.visibleEvents.count, 2)

        m.contactsAccountFilter = privat.id
        XCTAssertEqual(m.filteredContacts.map(\.displayName), ["Mama"])
        m.contactsAccountFilter = nil
        m.contactSearch = "privat"
        XCTAssertEqual(m.filteredContacts.map(\.displayName), ["Mama"], "the search also matches the account's label")
        m.contactSearch = ""
        XCTAssertEqual(Set(m.filteredContacts.map(\.key)).count, 2, "one card URL in two accounts: two contacts")

        // Records belong to their account; a new event to the shown account's calendar.
        XCTAssertEqual(m.owner(privat.id)?.id, privat.id)
        XCTAssertEqual(m.owner(nil)?.id, work.id, "untagged (an invitation in a mail): the shown account")
        m.newEvent(at: nil)
        XCTAssertEqual(m.editingEvent?.accountID, work.id)
        XCTAssertEqual(m.editingEvent?.calendarKey, cal(work).id)
        XCTAssertEqual(m.editingEvent?.organizer?.address, work.email)
    }

    /// Contacts overview (#199): contacts met in the loaded mail, newest mail first, each once; for mail I sent its
    /// recipients; drafts and unknown senders left out; the account filter applies; at most five.
    func testRecentlyInTouch() throws {
        let keys = ["contactsAccountFilter", "accounts.v1", "activeAccount"]
        defer { keys.forEach { UserDefaults.standard.removeObject(forKey: $0) } }
        let work = try XCTUnwrap(AppModel.sample().account)
        let privat = secondAccount(caldav: "https://posteo.de/dav/")
        func mail(_ uid: UInt32, _ minutesAgo: Double, from: String, to: [String] = ["anna@slyy.ai"], draft: Bool = false) -> MessageSummary {
            MessageSummary(uid: uid, folder: "INBOX", flags: draft ? ["\\Draft"] : [], date: Date().addingTimeInterval(-60 * minutesAgo),
                           size: 1, from: [EmailAddress(name: "", address: from)], to: to.map { EmailAddress(name: "", address: $0) },
                           subject: "S\(uid)")
        }
        func contact(_ name: String, _ email: String, _ a: AccountSettings) -> Contact {
            var c = Contact(id: "https://dav.example.org/anna/book/\(name).vcf")
            c.fullName = name
            c.emails = [Contact.Value(value: email)]
            c.accountID = a.id
            return c
        }
        let list = [
            mail(7, 7, from: "mara@ilic-fliesen.de"), mail(3, 3, from: "heiko@slyy.ai"), mail(1, 1, from: "heiko@slyy.ai"),
            mail(9, 0, from: "anna@slyy.ai", to: ["elif@kaya-elektro.de"], draft: true),
            mail(2, 2, from: "anna@slyy.ai", to: ["bob@slyy.ai"]), mail(4, 4, from: "unknown@example.com"),
            mail(5, 5, from: "lena.weber@posteo.de"), mail(6, 6, from: "j.schott@schott-haustechnik.de"),
            mail(8, 8, from: "elif@kaya-elektro.de"),
        ]
        let m = AppModel.offline(account: work, messages: list)
        XCTAssertTrue(m.recentlyInTouch.isEmpty, "no address book, nobody")
        m.setSampleContacts([
            contact("Heiko Meier", "Heiko@Slyy.ai", work), contact("Bob Krause", "bob@slyy.ai", privat),
            contact("Lena Weber", "lena.weber@posteo.de", work), contact("Jürgen Schott", "j.schott@schott-haustechnik.de", work),
            contact("Mara Ilić", "mara@ilic-fliesen.de", work), contact("Elif Kaya", "elif@kaya-elektro.de", work),
        ])
        let recent = m.recentlyInTouch
        XCTAssertEqual(recent.map(\.contact.displayName), ["Heiko Meier", "Bob Krause", "Lena Weber", "Jürgen Schott", "Mara Ilić"],
                       "newest first, each once, my sent mail by its recipient, no draft, at most five")
        XCTAssertEqual(recent.first?.message.uid, 1, "the newest mail with the contact")
        XCTAssertEqual(recent.first?.address.address, "Heiko@Slyy.ai", "written to the address-book address")
        XCTAssertEqual(recent.first?.address.name, "Heiko Meier")

        // Several accounts: the account filter applies.
        m.setSampleAccounts([work, privat])
        m.contactsAccountFilter = privat.id
        XCTAssertEqual(m.recentlyInTouch.map(\.contact.displayName), ["Bob Krause"])
        m.contactsAccountFilter = work.id
        XCTAssertEqual(m.recentlyInTouch.map(\.contact.displayName), ["Heiko Meier", "Lena Weber", "Jürgen Schott", "Mara Ilić", "Elif Kaya"])
    }

    func testHavenDraftReplacesMyTextButKeepsSignatureAndQuote() {
        var d = ComposeDraft(subject: "Re: Angebot", body: "Hallo,\n\n-- \nAnna Weber · Slyy", quoted: "\n\n> Original")
        d.apply(DraftProposal(subject: "Neues Thema", to: [EmailAddress(name: "Jürgen Schott", address: "j.schott@schott-haustechnik.de")], body: "Guten Tag Herr Schott,\n\ndas Angebot kommt Freitag."))
        XCTAssertEqual(d.body, "Guten Tag Herr Schott,\n\ndas Angebot kommt Freitag.\n\n-- \nAnna Weber · Slyy")
        XCTAssertEqual(d.quoted, "\n\n> Original", "the quote is untouched")
        XCTAssertEqual(d.subject, "Re: Angebot", "an existing subject is kept")
        XCTAssertTrue(d.to.contains("j.schott@schott-haustechnik.de"))
        var empty = ComposeDraft()
        empty.apply(DraftProposal(subject: "Termin", body: "Text"))
        XCTAssertEqual(empty.body, "Text")
        XCTAssertEqual(empty.subject, "Termin")
        XCTAssertEqual(HavenRun.toolLabel("odoo__create_task"), "odoo · create task…")
        var withText = ComposeDraft(body: "Meine Zeilen\n\n-- \nAnna")
        withText.insert(DraftProposal(body: "Vorschlag"))
        XCTAssertEqual(withText.body, "Meine Zeilen\n\nVorschlag\n\n-- \nAnna", "Insert below keeps my text and the signature")
        XCTAssertEqual(QuickAction.reader.count, 6)
        XCTAssertEqual(QuickAction.writer.first?.prompt.contains("reply"), true)

        XCTAssertNotEqual(AppModel.sample().havenState, .connected, "no Haven, no assistant bars")
    }

    func testSampleModelMatchesWireframe() {
        let m = AppModel.sample()
        XCTAssertEqual(m.folders.first?.unseen, 12)
        XCTAssertTrue(m.messages.first?.isInvite == true)
        XCTAssertEqual(m.openMessage?.calendarParts.isEmpty, false)
    }

    private func countsFolder(_ path: String, _ use: SpecialUse?, unseen: Int) -> IMAPFolder {
        IMAPFolder(path: path, serverPath: path, name: path, delimiter: "/", flags: [], specialUse: use, unseen: unseen, total: unseen)
    }

    /// An offline model showing INBOX (with `unseen` unread) and these messages.
    private func inboxModel(_ messages: [MessageSummary] = [], unseen: Int, account: AccountSettings? = nil) -> AppModel {
        let m = AppModel.offline(account: account, folders: [countsFolder("INBOX", .inbox, unseen: unseen)], messages: messages)
        m.sidebarSelection = .folder("INBOX")
        return m
    }

    /// Send waits its delay (Stop send keeps the mail); bad recipients are caught before.
    func testSendDelayAndStopSend() async {
        let m = AppModel.sample()
        let old = m.sendDelay
        defer { m.sendDelay = old }
        var d = ComposeDraft()
        XCTAssertNotNil(m.sendProblem(d), "no recipient")
        d.to = "not an address"
        XCTAssertNotNil(m.sendProblem(d))
        d.to = "jan@example.com"
        d.subject = "Hallo"
        XCTAssertNil(m.sendProblem(d))
        m.sendDelay = 10
        m.queueSend(d)
        XCTAssertEqual(m.pendingSends.count, 1, "waits instead of going out")
        await m.stopSend(m.pendingSends[0].id)
        XCTAssertTrue(m.pendingSends.isEmpty, "stopped")
    }

    /// CR47: a reply remembers the mail it answers when it is started, so that one is marked answered when the reply
    /// goes out after its delay, whatever the reader shows by then. A forward answers nothing.
    func testReplyRemembersTheMailItAnswers() throws {
        let m = AppModel.sample()
        let account = try XCTUnwrap(m.account)
        let avis = try XCTUnwrap(m.messages.first { $0.uid == 4 }) // Message-ID <4@slyy.ai>
        func parsed(_ id: String) -> ParsedMessage {
            ParsedMessage(data: OutgoingMessage(from: EmailAddress(name: "Brandt Logistik", address: "dispo@brandt-logistik.de"), to: [account.address],
                                                subject: "Lieferavis KW 49", text: "Avis", messageID: id).render())
        }
        XCTAssertNotEqual(m.openSummary?.id, avis.id, "the reader shows another mail")
        m.compose(.reply(parsed("<4@SLYY.ai>")))
        XCTAssertEqual(m.composeDraft?.repliedTo, RepliedMessage(summary: avis, accountID: account.id), "found in the list, ids compared without case")
        m.composeDraft = nil
        m.compose(.forward(parsed("<4@slyy.ai>")))
        XCTAssertNotNil(m.composeDraft)
        XCTAssertNil(m.composeDraft?.repliedTo, "a forward is not an answer")
        m.composeDraft = nil
        var archived = avis
        archived.folder = "Archive"
        m.compose(.replyAll(parsed("<4@slyy.ai>")), among: [archived])
        XCTAssertEqual(m.composeDraft?.repliedTo?.summary.folder, "Archive", "a conversation window's own messages come first")
        m.composeDraft = nil
        m.compose(.reply(parsed("<nowhere@example.com>")))
        XCTAssertNil(m.composeDraft?.repliedTo, "not loaded: nothing to mark")
    }

    /// CR47 / CR48: the original travels in the crash copy; journals written before it existed still open.
    func testRepliedToSurvivesTheJournal() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("journal-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let journal = DraftJournal(directory: dir)
        let avis = try XCTUnwrap(AppModel.sample().messages.first { $0.uid == 4 })
        var d = ComposeDraft(to: "dispo@brandt-logistik.de")
        d.repliedTo = RepliedMessage(summary: avis, accountID: UUID())
        journal.save(d)
        let back = journal.leftovers().first?.repliedTo
        XCTAssertEqual(back?.summary.id, avis.id)
        XCTAssertEqual(back?.accountID, d.repliedTo?.accountID)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(d)) as? [String: Any])
        json["repliedTo"] = nil
        let old = try JSONDecoder().decode(ComposeDraft.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(old.repliedTo)
        XCTAssertEqual(old.id, d.id)
    }

    /// CR48: a mail waiting for its send delay keeps its crash copy (a quit reopens it at the next launch). When its account goes it is
    /// sent at once; a failed send is said, and the mail is kept (back in the writer when Drafts can't take it either), never dropped.
    func testWaitingMailIsNeverDroppedSilently() async {
        let m = AppModel.sample() // offline: every send and save fails
        let oldDelay = m.sendDelay, oldAutoSave = m.autoSave
        defer { m.sendDelay = oldDelay; if !oldAutoSave { m.autoSave = false } }
        m.autoSave = true
        m.sendDelay = 10
        m.errorMessage = nil
        let d = ComposeDraft(to: "jan@example.com", subject: "Hallo", accountID: m.account?.id)
        m.queueSend(d)
        XCTAssertEqual(m.journal.leftovers().map(\.id), [d.id], "the crash copy stays while it waits")
        await m.flushPendingSends { $0.accountID == UUID() }
        XCTAssertEqual(m.pendingSends.count, 1, "another account going leaves it waiting")
        await m.flushPendingSends { $0.accountID == d.accountID }
        XCTAssertTrue(m.pendingSends.isEmpty, "its account going: sent now")
        XCTAssertNotNil(m.errorMessage, "the failed send is reported")
        XCTAssertEqual(m.composeDraft?.id, d.id, "Drafts can't take it either: back in the writer")
        XCTAssertEqual(m.journal.leftovers().map(\.id), [d.id], "and still in the crash copy")
    }

    /// CR66: with no send delay the mail goes the same way, at once and with no Stop send row; a failed send is reported, the mail kept.
    func testSendWithoutDelayGoesOutAtOnceTheSameWay() async throws {
        let m = AppModel.sample() // offline: every send and save fails
        let oldDelay = m.sendDelay
        defer { m.sendDelay = oldDelay }
        m.sendDelay = 0
        m.errorMessage = nil
        let d = ComposeDraft(to: "jan@example.com", subject: "Sofort", accountID: m.account?.id)
        m.queueSend(d)
        XCTAssertTrue(m.pendingSends.isEmpty, "no delay: no row to stop")
        for _ in 0..<100 where m.composeDraft == nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertNotNil(m.errorMessage, "the failed send is reported")
        XCTAssertEqual(m.composeDraft?.id, d.id, "Drafts can't take it either: back in the writer")
    }

    /// CR52: one row per waiting mail; Stop send stops exactly that one.
    func testStopSendStopsTheMailOfItsRow() async {
        let m = AppModel.sample()
        let old = m.sendDelay
        defer { m.sendDelay = old }
        m.sendDelay = 30
        let first = ComposeDraft(to: "jan@example.com", subject: "Erste")
        let second = ComposeDraft(to: "jan@example.com", subject: "Zweite")
        m.queueSend(first)
        m.queueSend(second)
        XCTAssertEqual(m.pendingSends.map(\.draft.subject), ["Erste", "Zweite"])
        await m.stopSend(m.pendingSends[0].id)
        XCTAssertEqual(m.pendingSends.map(\.draft.subject), ["Zweite"], "the older one stopped, the newer still waits")
        let now = Date()
        let p = AppModel.PendingSend(draft: second, due: now.addingTimeInterval(9.2))
        XCTAssertEqual(p.secondsLeft(at: now), 10)
        XCTAssertEqual(p.secondsLeft(at: now.addingTimeInterval(20)), 0)
        await m.stopSend(m.pendingSends[0].id)
    }

    /// A scheduled reply shows in its conversation (matched by In-Reply-To / References), not in others.
    func testScheduledReplyShowsInItsThread() async {
        let m = AppModel.sample()
        let orig = MessageSummary(uid: 7, folder: "INBOX", date: Date(), size: 1, subject: "CloudFest", messageID: "<cf-1@cloudfest.com>")
        let other = MessageSummary(uid: 8, folder: "INBOX", date: Date(), size: 1, subject: "Other", messageID: "<x@y>")
        var d = ComposeDraft(to: "walid@cloudfest.com")
        d.inReplyTo = "<CF-1@cloudfest.com>"
        m.queueSend(d, at: Date().addingTimeInterval(3600))
        XCTAssertEqual(m.queuedSends(for: MessageThread(id: "a", messages: [orig])).count, 1)
        XCTAssertTrue(m.queuedSends(for: MessageThread(id: "b", messages: [other])).isEmpty)
        await m.stopSend(m.pendingSends[0].id)
    }

    /// A draft saved by another app (no \\Draft flag, but in Drafts) is edited like Mailr's own; a mail elsewhere is not.
    func testDraftsFromOtherAppsAreEditable() {
        func msg(_ folder: String, _ flags: Set<String>) -> MessageSummary {
            MessageSummary(uid: 1, folder: folder, flags: flags, date: Date(), size: 1, subject: "S", messageID: "<d@x>")
        }
        let m = AppModel.offline(account: nil, folders: [countsFolder("INBOX", .inbox, unseen: 0), countsFolder("Entwürfe", .drafts, unseen: 0)])
        XCTAssertTrue(m.isEditableDraft(msg("Entwürfe", [])), "Outlook/webmail draft without the flag")
        XCTAssertTrue(m.isEditableDraft(msg("INBOX", ["\\Draft"])), "flagged draft anywhere")
        XCTAssertFalse(m.isEditableDraft(msg("INBOX", [])))
    }

    /// Add to Calendar needs a calendar; an event already loaded counts as in the calendar.
    func testAddToCalendarWithoutCalendarDoesNothing() async {
        let m = AppModel.sample()
        let e = CalendarEvent(uid: "webinar-1", summary: "Webinar", start: Date(), end: Date().addingTimeInterval(1800))
        XCTAssertFalse(m.isInCalendar(e))
        if m.calendarService == nil { let added = await m.addToCalendar(e); XCTAssertFalse(added, "no calendar: nothing added, no crash") }
    }

    /// An edited quote (gaudy signature removed) goes out as edited, also for HTML; a snippet pasted in a coloured reply stays plain.
    func testEditedQuoteAndPastedSnippet() {
        var d = ComposeDraft(body: "> point one\nAgreed.", quoted: "Original\n-- \nBIG SIGNATURE")
        d.quotedHTML = "<p>Original</p><p>BIG SIGNATURE</p>"
        d.quotedSource = d.quoted
        d.blueReply = true
        XCTAssertTrue(d.html.contains("<p>BIG SIGNATURE</p>"), "unedited: the original HTML")
        XCTAssertTrue(d.html.contains("color:#1a1a1a"), "the snippet is not in the reply colour")
        d.quoted = "Original"
        XCTAssertFalse(d.html.contains("BIG SIGNATURE"), "edited: the edited text is sent")
    }

    /// Markdown in my text is formatted in the HTML part only; the text part and the quoted original stay as typed.
    func testMarkdownInMyTextOnly() {
        let d = ComposeDraft(body: "**Wichtig**\n- eins\n- [Plan](https://x.de/a_b)",
                             quoted: "\n\nOn 1 Dec, K wrote:\n> **nicht** formatieren")
        XCTAssertTrue(d.html.contains("<strong>Wichtig</strong>"), d.html)
        XCTAssertTrue(d.html.contains("<li><a href=\"https://x.de/a_b\">Plan</a></li></ul>"), d.html)
        XCTAssertTrue(d.html.contains("**nicht**"), "the original is not mine")
        XCTAssertEqual(d.plainText, "**Wichtig**\n- eins\n- Plan (https://x.de/a_b)" + d.quoted)
    }

    /// The date picker's quick choices (Calendar.current, as the picker): later today only before 16:00, the next working
    /// day's morning and afternoon, then Monday morning, or on Friday and Saturday tomorrow morning, dimmer.
    func testDatePickerQuickChoices() {
        let cal = Calendar.current
        func at(_ d: Int, _ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: d, hour: h, minute: m))! }
        func check(_ now: Date, _ expected: [(String, Date, Bool)], file: StaticString = #filePath, line: UInt = #line) {
            let got = SnoozeFormat.quickChoices(now: now)
            XCTAssertEqual(got.map(\.title), expected.map { $0.0 }, file: file, line: line)
            XCTAssertEqual(got.map(\.date), expected.map { $0.1 }, file: file, line: line)
            XCTAssertEqual(got.map(\.weekend), expected.map { $0.2 }, file: file, line: line)
        }
        // Tuesday 1 Dec 2026
        check(at(1, 8, 30), [("Later today", at(1, 17), false), ("Tomorrow morning", at(2, 9), false),
                             ("Tomorrow afternoon", at(2, 14), false), ("Monday morning", at(7, 9), false)])
        check(at(1, 16, 30), [("Tomorrow morning", at(2, 9), false), ("Tomorrow afternoon", at(2, 14), false),
                              ("Monday morning", at(7, 9), false)])
        // Friday 4 Dec: Monday next, Saturday dimmer
        check(at(4, 11, 20), [("Later today", at(4, 17), false), ("Monday morning", at(7, 9), false),
                              ("Monday afternoon", at(7, 14), false), ("Tomorrow morning", at(5, 9), true)])
        // Saturday 5 Dec
        check(at(5, 17), [("Monday morning", at(7, 9), false), ("Monday afternoon", at(7, 14), false),
                          ("Tomorrow morning", at(6, 9), true)])
        XCTAssertEqual(SnoozeFormat.nextWorkingMorning(now: at(4, 11, 20)), at(7, 9))
        XCTAssertEqual(SnoozeFormat.defaultTime(nil, now: at(4, 11, 20)), at(7, 9), "no suggestion: the next working morning")
        XCTAssertEqual(SnoozeFormat.day(of: at(10, 0), keepingTimeOf: at(1, 14, 45)), at(10, 14, 45))
        XCTAssertEqual(SnoozeFormat.typedDay("Friday", now: at(1, 14, 57)), at(4, 0))
        XCTAssertNil(SnoozeFormat.typedDay("Fri 10:00", now: at(1, 14, 57)))
        // Relative time, from Tuesday 14:57.
        let now = at(1, 14, 57)
        XCTAssertEqual(SnoozeFormat.relative(at(1, 15, 32), now: now), "in 35 min")
        XCTAssertEqual(SnoozeFormat.relative(at(2, 9), now: now), "in 18 h")
        XCTAssertEqual(SnoozeFormat.relative(at(2, 17), now: now), "tomorrow")
        XCTAssertEqual(SnoozeFormat.relative(at(7, 9), now: now), "in 6 days")
        XCTAssertEqual(SnoozeFormat.relative(at(1, 0), now: now, allDay: true), "today")
        XCTAssertEqual(SnoozeFormat.relative(at(2, 0), now: now, allDay: true), "tomorrow")
        XCTAssertEqual(SnoozeFormat.relative(at(4, 0), now: now, allDay: true), "in 3 days")
    }

    /// Send Later: the mail waits (also with no delay), journalled with its time even without autosave; requeued at launch, not reopened.
    func testSendLaterWaitsAndSurvivesARestart() async {
        let m = AppModel.sample()
        let (oldDelay, oldSave) = (m.sendDelay, m.autoSave)
        defer { m.sendDelay = oldDelay; m.autoSave = oldSave }
        m.sendDelay = 0
        m.autoSave = false
        let d = ComposeDraft(to: "jan@example.com", subject: "Später")
        let at = Date().addingTimeInterval(3600)
        m.queueSend(d, at: at)
        XCTAssertEqual(m.pendingSends.map(\.draft.subject), ["Später"])
        XCTAssertEqual(m.pendingSends.first?.due, at)
        XCTAssertEqual(m.journal.leftovers().first { $0.id == d.id }?.sendAt?.timeIntervalSince1970 ?? 0, at.timeIntervalSince1970, accuracy: 0.01, "journalled with its time")
        // A new start: the journalled mail is queued again, not opened in the writer.
        let restarted = AppModel.sample()
        restarted.journal = m.journal
        restarted.recoverUnsentDrafts()
        XCTAssertEqual(restarted.pendingSends.map(\.draft.id), [d.id])
        XCTAssertTrue(restarted.recovered.isEmpty)
        await m.stopSend(m.pendingSends[0].id)
        await restarted.stopSend(restarted.pendingSends[0].id)
    }

    /// A message deleted on the server (not in Mailr) leaves the reader at the next reload, like the list.
    func testMessageDeletedOnTheServerLeavesTheReader() {
        func msg(_ uid: UInt32) -> MessageSummary { nextRowMessage(uid, Double(uid) / 60) } // higher UID: older
        let m = inboxModel([msg(3), msg(2), msg(1)], unseen: 3)
        m.focus(msg(2))
        XCTAssertEqual(m.openSummary?.id, msg(2).id)
        m.dropVanished(loaded: [msg(3), msg(1)], folder: "INBOX")
        XCTAssertNil(m.openSummary, "gone from the server: gone from the reader")
        m.focus(msg(1))
        m.dropVanished(loaded: [msg(5), msg(4)], folder: "INBOX")
        XCTAssertEqual(m.openSummary?.id, msg(1).id, "older than the loaded page: not judged, stays open")
    }

    /// After a delete the reader shows the next row of the list (the one below), else the one above.
    func testDeleteMovesToTheNextRow() {
        let list = [nextRowMessage(1, 1), nextRowMessage(2, 2), nextRowMessage(3, 3)] // newest first, as the list shows them
        let m = inboxModel(list, unseen: 3)
        XCTAssertEqual(m.nextAfterRemoving([list[1]])?.id, list[2].id, "the one below")
        XCTAssertEqual(m.nextAfterRemoving([list[2]])?.id, list[1].id, "last row: the one above")
        XCTAssertEqual(m.nextAfterRemoving([list[0], list[1]])?.id, list[2].id, "several: after the first removed")
        XCTAssertNil(m.nextAfterRemoving(list), "nothing left")
    }

    private func nextRowMessage(_ uid: UInt32, _ minutesAgo: Double, subject: String? = nil, refs: [String]? = nil,
                                folder: String = "INBOX") -> MessageSummary {
        MessageSummary(uid: uid, folder: folder, date: Date().addingTimeInterval(-minutesAgo * 60), size: 1,
                       subject: subject ?? "Subject \(uid)", messageID: "<n\(uid)@x>", inReplyTo: refs?.last, references: refs)
    }

    /// Snooze from the reader on any message of the conversation, even one only the reader shows (found in Archive), hides it all.
    func testSnoozeTakesTheReadersWholeConversation() {
        let inbox = nextRowMessage(1, 1, refs: ["<n2@x>"])
        let archived = nextRowMessage(2, 2, folder: "Archive")
        let m = inboxModel([inbox], unseen: 1)
        m.showForTesting(inbox, message: nil, conversation: [archived, inbox])
        XCTAssertEqual(Set(m.snoozeTargets(for: archived).map(\.id)), [inbox.id, archived.id])
        XCTAssertEqual(m.snoozeTargets(for: inbox).map(\.id), [inbox.id], "Archive copies stay put when the row is snoozed")
    }

    /// CR49: whatever takes the open message out of the list (Archive, Move, Snooze, Not Junk, Delete, gone from the
    /// server) moves the reader to the next row, as Delete always did; it is opened, not marked read.
    func testRemovingTheOpenMessageMovesToTheNextRow() async {
        let list = [nextRowMessage(1, 1), nextRowMessage(2, 2), nextRowMessage(3, 3), nextRowMessage(4, 4)]
        let account = AccountSettings(email: "cr49@example.com", imap: ServerEndpoint(host: "mail.example.com", port: 993, security: .tls),
                                      smtp: ServerEndpoint(host: "mail.example.com", port: 465, security: .tls))
        defer { SnoozeStore.save([], account: account.id) }
        let m = inboxModel(list, unseen: 4, account: account)
        let later = Date().addingTimeInterval(86400)

        // A message that is not the open one goes: the reader stays as it is.
        m.showForTesting(list[0], message: nil, conversation: [])
        m.selectedMessageIDs = [list[0].id]
        await m.snooze([list[3]], until: later)
        XCTAssertEqual(m.openSummary?.id, list[0].id)
        XCTAssertEqual(m.selectedMessageIDs, [list[0].id])

        // Snooze of the open message (the same removeLocally as Archive, Move and Not Junk): on to the next row.
        m.showForTesting(list[1], message: nil, conversation: [])
        m.selectedMessageIDs = [list[1].id]
        await m.snooze([list[1]], until: later)
        XCTAssertNotEqual(m.openSummary?.id, list[1].id, "the snoozed message left the reader")
        XCTAssertEqual(m.selectedMessageIDs, [list[2].id], "the next row is selected and opened")
        XCTAssertEqual(m.messages.first { $0.id == list[2].id }?.isSeen, false, "opened, still unread")

        // Gone from the server: the same; at the last row, the one above.
        m.showForTesting(list[2], message: nil, conversation: [])
        m.dropVanished(loaded: [list[0]], folder: "INBOX")
        XCTAssertEqual(m.selectedMessageIDs, [list[0].id], "last row: the one above")
    }

    /// CR49: on the iPhone the reader is pushed per message: it does not switch to another one by itself.
    func testPhoneReaderDoesNotMoveToTheNextRow() {
        let list = [nextRowMessage(1, 1), nextRowMessage(2, 2), nextRowMessage(3, 3)]
        let m = inboxModel(list, unseen: 3)
        m.compactLayout = true
        m.showForTesting(list[1], message: nil, conversation: [])
        m.selectedMessageIDs = [list[1].id]
        m.dropVanished(loaded: [list[0], list[2]], folder: "INBOX")
        XCTAssertNil(m.openSummary)
        XCTAssertTrue(m.selectedMessageIDs.isEmpty, "nothing else opened")
    }

    /// CR49: search results are single rows (showsThreads is false), so "next" and a row's thread are single messages too.
    func testSearchResultsUseFlatRowsForNextAndThread() {
        // Newest first: a reply to 3, an unrelated mail, then 3. As conversations: [1, 3], [2]; flat: 1, 2, 3.
        let reply = nextRowMessage(1, 1, subject: "Re: Topic", refs: ["<n3@x>"]), other = nextRowMessage(2, 2), original = nextRowMessage(3, 3, subject: "Topic")
        let m = inboxModel([reply, other, original], unseen: 3)
        let wasThreaded = m.threaded
        defer { m.threaded = wasThreaded }
        m.threaded = true
        XCTAssertEqual(m.threads.count, 2, "the reply and its original are one conversation")
        XCTAssertEqual(m.conversation(of: reply).count, 2)
        XCTAssertEqual(m.nextAfterRemoving([other])?.id, reply.id, "conversations: the row above")
        m.setSearchForTesting("Topic")
        XCTAssertFalse(m.showsThreads)
        XCTAssertEqual(m.conversation(of: reply).map(\.id), [reply.id], "a search row is one message")
        XCTAssertEqual(m.nextAfterRemoving([other])?.id, original.id, "search: the row below, as shown")
    }

    private func countsMessage(_ uid: UInt32, _ folder: String, seen: Bool = false) -> MessageSummary {
        MessageSummary(uid: uid, folder: folder, flags: seen ? ["\\Seen"] : [], date: Date(), size: 1, subject: "S\(uid)")
    }

    /// CR3: marking read lowers the open folder's count only by its own messages that were unread; the open conversation shows it too.
    func testMarkingReadCountsOnlyThisFoldersUnreadMessages() {
        let inbox1 = countsMessage(1, "INBOX"), inbox2 = countsMessage(2, "INBOX"), sent = countsMessage(9, "Sent")
        let m = AppModel.offline(account: nil, folders: [countsFolder("INBOX", .inbox, unseen: 2), countsFolder("Sent", .sent, unseen: 1)],
                                 messages: [inbox1, inbox2, sent])
        m.showForTesting(inbox1, message: nil, conversation: [inbox1, sent])
        m.setLocalFlag("\\Seen", on: true, ids: [inbox1.id, sent.id])
        XCTAssertEqual(m.folders[0].unseen, 1, "the Sent copy is not in the Inbox's count")
        XCTAssertEqual(m.inboxUnread, 1)
        XCTAssertTrue(m.openConversation.allSatisfy(\.isSeen), "the open conversation shows them read")
        m.setLocalFlag("\\Seen", on: true, ids: [inbox1.id])
        XCTAssertEqual(m.folders[0].unseen, 1, "already read: no change")
        m.setLocalFlag("\\Seen", on: false, ids: [inbox1.id, inbox2.id])
        XCTAssertEqual(m.folders[0].unseen, 2, "inbox2 was unread already")
    }

    /// BUG-0001: what the list shows after a change here is kept when a list asked for earlier arrives (`loadMessages`, `syncInboxFlags`).
    func testOwnFlagChangeIsRemembered() {
        let unread = countsMessage(1, "INBOX"), asked = Date()
        let m = AppModel.offline(account: nil, folders: [countsFolder("INBOX", .inbox, unseen: 1)], messages: [unread])
        m.setLocalFlag("\\Seen", on: true, ids: [unread.id])
        XCTAssertEqual(m.ownFlags.applied(to: [unread], since: asked).map(\.isSeen), [true])
    }

    /// CR16 / CR17: ⌫, #, the reader's buttons and its Read/Unread label all use one "selection or this one" rule.
    func testActionTargetsAreTheSelectionOrThisMessage() {
        let a = countsMessage(1, "INBOX", seen: true), b = countsMessage(2, "INBOX"), c = countsMessage(3, "INBOX", seen: true)
        let m = AppModel.offline(account: nil, folders: [countsFolder("INBOX", .inbox, unseen: 1)], messages: [a, b, c])
        XCTAssertEqual(m.actionTargets(for: a).map(\.id), [a.id], "nothing selected: just this message")
        XCTAssertTrue(m.actionTargets(for: nil).isEmpty, "nothing selected, nothing open: nothing to delete")
        m.selectedMessageIDs = [c.id]
        XCTAssertEqual(m.actionTargets(for: a).map(\.id), [a.id], "one other message selected: this one")
        XCTAssertEqual(m.actionTargets(for: c).map(\.id), [c.id])
        XCTAssertEqual(m.actionTargets(for: nil).map(\.id), [c.id], "# with no message open: the selection")
        m.selectedMessageIDs = [b.id, c.id]
        XCTAssertEqual(m.actionTargets(for: a).map(\.id), [b.id, c.id], "several selected: all of them, as the reader's Delete did")
        XCTAssertEqual(m.actionTargets(for: c).map(\.id), [b.id, c.id])
        // CR17: the reader's label follows what U toggles, not the open (read) message.
        XCTAssertFalse(m.actionTargets(for: c).allSatisfy(\.isSeen), "b is unread: the label says Mark as Read")
    }

    /// CR2 / CR6: the badge number is the Inbox's shown count; a new folder list forgets adjustments of gone folders.
    func testNewFolderListPrunesCountAdjustmentsAndBadgeUsesShownCount() {
        let m = AppModel.offline(account: nil, folders: [countsFolder("INBOX", .inbox, unseen: 3), countsFolder("Old", nil, unseen: 2)])
        var hidden = countsMessage(3, "INBOX")
        hidden.flags.insert("\\Deleted")
        let unread = [countsMessage(1, "INBOX"), countsMessage(2, "INBOX"), hidden]
        m.noteUnread("INBOX", hidden: unread.count - m.unreadShown(unread).count)
        m.noteUnread("Old", hidden: 0)
        XCTAssertEqual(m.inboxUnread, 2, "one Inbox message is hidden from the list")
        m.applyFolders([countsFolder("INBOX", .inbox, unseen: 3)])
        XCTAssertNil(m.countAdjust["Old"], "the deleted folder's adjustment is gone")
        XCTAssertEqual(m.countAdjust["INBOX"]?.unseen, 1)
        XCTAssertEqual(m.inboxUnread, 2)
    }

    /// "1 unread" must not show when "Unread only" lists nothing: the count comes from the same list.
    func testUnreadCountMatchesTheUnreadList() {
        let m = inboxModel(unseen: 1)
        var gone = countsMessage(7, "INBOX")
        gone.flags.insert("\\Deleted") // marked deleted by another client, not yet removed: the server still counts it
        XCTAssertEqual(m.currentUnread, 1, "before learning: the server's number")
        m.noteUnread("INBOX", hidden: [gone].count - m.unreadShown([gone]).count)
        XCTAssertEqual(m.currentUnread, 0, "the list hides it, so the number does too")
        XCTAssertEqual(m.countAdjust["INBOX"]?.unseenAt, 1, "learnt against the server's count of 1")
    }

    /// CR50: the unread query stops at 300, the server's count does not: 450 unread, 2 of the newest 300 hidden → 448.
    func testUnreadCountAbove300() {
        let m = inboxModel(unseen: 450)
        var raw = (1...300).map { countsMessage(UInt32($0), "INBOX") }
        raw[0].flags.insert("\\Deleted")
        raw[1].flags.insert("\\Deleted")
        m.noteUnread("INBOX", hidden: raw.count - m.unreadShown(raw).count)
        XCTAssertEqual(m.currentUnread, 448)
        XCTAssertEqual(m.inboxUnread, 448, "the badge too")
    }

    /// CR31 / CR68: one rule for the sidebar's numbers: Drafts counts all, Sent/Trash/Archive none (whatever they hold), the rest unread.
    func testSidebarCountRule() {
        var drafts = countsFolder("Drafts", .drafts, unseen: 0)
        drafts.total = 4
        let m = AppModel.offline(account: nil, folders: [countsFolder("INBOX", .inbox, unseen: 3), drafts, countsFolder("Sent", .sent, unseen: 2),
                                                         countsFolder("Trash", .trash, unseen: 2), countsFolder("Archive", .archive, unseen: 2), countsFolder("Work", nil, unseen: 5)])
        XCTAssertEqual(m.folders.map { m.sidebarCount($0) }, [3, 4, 0, 0, 0, 5])
        XCTAssertEqual(m.inboxFolder?.serverPath, "INBOX")
    }

    private func draftMessage(_ uid: UInt32, id: String, subject: String, replyTo: String? = nil, deleted: Bool = false) -> MessageSummary {
        MessageSummary(uid: uid, folder: "Drafts", flags: deleted ? ["\\Draft", "\\Deleted"] : ["\\Draft"],
                       date: Date(timeIntervalSince1970: Double(uid)), size: 1, subject: subject, messageID: id, inReplyTo: replyTo)
    }

    private func draftsFolder(total: Int) -> IMAPFolder {
        IMAPFolder(path: "Drafts", serverPath: "Drafts", name: "Drafts", delimiter: "/", flags: [], specialUse: .drafts, unseen: 0, total: total)
    }

    /// Bug report "Drafts 2" over an empty Drafts list: both drafts flagged \Deleted (a STORE whose EXPUNGE never came)
    /// still count on the server (STATUS MESSAGES 2), the list hides them, so the number is 0.
    func testDraftsNumberIsZeroWhenBothDraftsAreDeleted() {
        let m = AppModel.offline(account: nil, folders: [countsFolder("INBOX", .inbox, unseen: 0), draftsFolder(total: 2)])
        XCTAssertEqual(m.sidebarCount(m.folders[1]), 2, "before learning: the server's number")
        m.learnTotal(folder: "Drafts", page: ([draftMessage(2, id: "<b@x>", subject: "B", deleted: true), draftMessage(1, id: "<a@x>", subject: "A", deleted: true)], 2))
        XCTAssertEqual(m.sidebarCount(m.folders[1]), 0, "the list shows no draft, so neither does the sidebar")
    }

    /// The reported case: the folder list still says 2 (its STATUS was taken before both drafts were sent or discarded)
    /// when Drafts opens empty (SELECT: 0 EXISTS). The number follows the page, not the older folder list.
    func testDraftsNumberFollowsTheOpenedEmptyList() {
        let m = AppModel.offline(account: nil, folders: [draftsFolder(total: 2)])
        m.sidebarSelection = .folder("Drafts")
        m.learnTotal(folder: "Drafts", loaded: [], shown: [], total: 0, complete: true) // what loadMessages learns from ([], 0)
        XCTAssertEqual(m.sidebarCount(m.folders[0]), 0)
    }

    /// Drafts counts rows: drafts of one conversation are one row (threaded), a hidden older copy none. A learnt
    /// adjustment applies only to the count it was learnt at, and is relearnt when the count changes.
    func testDraftsNumberEqualsGroupedRows() {
        let m = AppModel.offline(account: nil, folders: [draftsFolder(total: 4)])
        let wasThreaded = m.threaded
        defer { m.threaded = wasThreaded }
        m.threaded = true
        let reply1 = draftMessage(1, id: "<r1@x>", subject: "Re: Plan", replyTo: "<plan@x>")
        let reply2 = draftMessage(2, id: "<r2@x>", subject: "Re: Plan", replyTo: "<r1@x>")
        let other = draftMessage(3, id: "<o@x>", subject: "Other")
        let olderCopy = draftMessage(0, id: "<o@x>", subject: "Other") // an autosave copy whose expunge failed
        m.learnTotal(folder: "Drafts", page: ([other, reply2, reply1, olderCopy], 4))
        XCTAssertEqual(m.sidebarCount(m.folders[0]), 2, "two rows: the conversation and the other draft")
        m.threaded = false
        m.learnTotal(folder: "Drafts", page: ([other, reply2, reply1, olderCopy], 4))
        XCTAssertEqual(m.sidebarCount(m.folders[0]), 3, "flat: one row per draft, the older copy hidden")
        m.threaded = true
        m.learnTotal(folder: "Drafts", page: ([other, reply2, reply1, olderCopy], 4))
        // Both replies sent elsewhere: the new folder list says 2. The old adjustment (2 hidden of 4) would show 0.
        m.applyFolders([draftsFolder(total: 2)])
        XCTAssertNotEqual(m.sidebarCount(m.folders[0]), 0, "an adjustment learnt at 4 does not apply to 2")
        m.learnTotal(folder: "Drafts", page: ([other, olderCopy], 2))
        XCTAssertEqual(m.sidebarCount(m.folders[0]), 1)
    }

    /// A draft not addressed yet shows "(no recipients)" in Drafts, not "(unknown)" (which read as a missing sender).
    func testUnaddressedDraftRowSaysNoRecipients() {
        let d = draftMessage(1, id: "<d@x>", subject: "Fwd: Thursday")
        XCTAssertEqual(MessageRow(message: d, showRecipients: true).people, String(localized: "(no recipients)"))
        XCTAssertEqual(MessageRow(message: d, showRecipients: false).people, String(localized: "(unknown)"))
    }

    /// Dropping rows onto a folder moves the dragged mail of the list, never mail already in that folder or not dragged.
    func testMailDropMovesTheDraggedMail() {
        let folders = ["INBOX", "INBOX", "Archive", "INBOX"]
        let listed = zip(UInt32(1)..., folders).map { MessageSummary(uid: $0, folder: $1, date: .now, subject: "S") }
        let payload = MailDrag.payload(Array(listed.prefix(3)))
        XCTAssertEqual(MailDrag.moving(payload, among: listed, to: "Work").map(\.uid), [1, 2, 3], "a conversation: all of it")
        XCTAssertEqual(MailDrag.moving(payload, among: listed, to: "Archive").map(\.uid), [1, 2], "not what is there already")
        XCTAssertEqual(MailDrag.moving(MailDrag.payload([listed[3]]), among: listed, to: "Work").map(\.uid), [4])
        XCTAssertTrue(MailDrag.moving("INBOX#9", among: listed, to: "Work").isEmpty, "gone from the list: nothing moves")
    }

    /// Contacts shows no number before the address book loaded, nor for an empty or missing one; once loaded, the count its list shows.
    func testContactsNumberHiddenUntilLoaded() {
        let m = AppModel.offline(account: nil)
        XCTAssertNil(m.contactsCount, "not loaded yet: no 0")
        m.setSampleContacts([])
        XCTAssertNil(m.contactsCount, "no contacts (or no address book on the server): no number")
        var a = Contact(id: "https://dav.example.org/anna/book/1.vcf"), b = Contact(id: "https://dav.example.org/anna/book/2.vcf")
        a.emails = [Contact.Value(value: "a@slyy.ai")]
        b.emails = [Contact.Value(value: "b@slyy.ai")]
        m.setSampleContacts([a, b])
        XCTAssertEqual(m.contactsCount, 2)
    }

    /// CR44: takeDue hands back what is due and what stays, and stores only what stays.
    func testTakeDueReturnsDueAndRest() {
        let store = UserDefaults(suiteName: "snooze-test")!
        store.removePersistentDomain(forName: "snooze-test")
        let id = UUID(), now = Date()
        let past = SnoozeEntry(countsMessage(1, "INBOX"), until: now.addingTimeInterval(-60))
        let future = SnoozeEntry(countsMessage(2, "INBOX"), until: now.addingTimeInterval(3600))
        SnoozeStore.save([past, future], account: id, store: store)
        let (due, rest) = SnoozeStore.takeDue(account: id, now: now, store: store)
        XCTAssertEqual(due.map(\.key), [past.key])
        XCTAssertEqual(rest.map(\.key), [future.key])
        XCTAssertEqual(SnoozeStore.entries(account: id, store: store).map(\.key), [future.key], "only what stays is stored")
    }

    /// CR35 / CR40: shared address-list and error-text helpers.
    func testHeaderListAndErrorText() {
        let list = [EmailAddress(name: "Schott, Jürgen", address: "j@schott.de"), EmailAddress(name: "", address: "bob@slyy.ai")]
        XCTAssertEqual(EmailAddress.parseList(ComposeDraft.headerList(list)).map(\.address), ["j@schott.de", "bob@slyy.ai"])
        XCTAssertFalse(TransportError.timeout.userText.isEmpty)
    }

    /// CR32: every "Move to" menu lists the same folders (not the open one, not \Noselect) under one label:
    /// the name, the path only for a nested folder. CR43: one mapping from Reply / Reply all / Forward to the writer.
    func testMoveTargetsAndReplyKinds() throws {
        let parent = IMAPFolder(path: "Projects", serverPath: "Projects", name: "Projects", delimiter: "/", flags: ["\\Noselect"], specialUse: nil, unseen: 0, total: 0)
        let nested = IMAPFolder(path: "Projects/Haven", serverPath: "Projects/Haven", name: "Haven", delimiter: "/", flags: [], specialUse: nil, unseen: 0, total: 0)
        let m = AppModel.offline(account: nil, folders: [countsFolder("INBOX", .inbox, unseen: 0), countsFolder("Sent", .sent, unseen: 0), parent, nested])
        m.sidebarSelection = .folder("INBOX")
        XCTAssertEqual(m.moveTargets.map(\.serverPath), ["Sent", "Projects/Haven"])
        XCTAssertEqual(m.moveTargets.map(\.pickerLabel), ["Sent", "Projects/Haven"])
        XCTAssertEqual(countsFolder("Archive", .archive, unseen: 0).pickerLabel, "Archive")
        // Below them a submenu per other account whose folders are known, the same folders (no open one there: its Inbox too).
        let privat = secondAccount(), third = secondAccount("r3@example.com", label: nil), shown = secondAccount("s@example.com")
        m.setSampleAccounts([privat, third, shown], shown: shown.id, otherFolders: [privat.id: [parent, nested, m.folders[0]]])
        XCTAssertEqual(m.otherMoveTargets.map(\.account.id), [privat.id], "not the shown one, nor one whose folders are unknown")
        XCTAssertEqual(m.otherMoveTargets.first?.folders.map(\.pickerLabel), ["Projects/Haven", "INBOX"])

        let p = try XCTUnwrap(AppModel.sample().openMessage)
        guard case .reply = ComposeKind.answer(.reply, p), case .replyAll = ComposeKind.answer(.replyAll, p),
              case .forward = ComposeKind.answer(.forward, p) else { return XCTFail("wrong compose kind") }
    }

    /// A conversation (reader or window) opens with only its newest message unfolded, unread or not, and the older one clicked.
    func testConversationsUnfoldOnlyTheNewest() {
        let convo = (UInt32(1)...4).map { MessageSummary(uid: $0, folder: "INBOX", flags: $0 == 2 ? ["\\Seen"] : [], date: Date(), subject: "S") }
        XCTAssertEqual(AppModel.unfolded(convo, opened: convo[3]), [convo[3].id], "unread older mails start folded too")
        XCTAssertEqual(AppModel.unfolded(convo, opened: convo[1]), [convo[1].id, convo[3].id])
        XCTAssertEqual(AppModel.unfolded([], opened: convo[0]), [convo[0].id])
    }

    /// The reader shows the list's conversation at once (a lookup's finds grouped into both, once), the newest unfolded and its body
    /// asked for first, before any lookup; a body fetched lately shows at once. A selected conversation row's Y, menu and reader buttons
    /// act on all its mail in this folder (my copies in Sent stay, as the row's menu does); a sub-row and ⌫/# on just that mail.
    func testListAndReaderShareTheConversation() async throws {
        let m = AppModel.sample(), p = ParsedMessage(data: Data("Subject: Termin\r\n\r\nHallo\r\n".utf8))
        let reply = try XCTUnwrap(m.messages.first { $0.uid == 3 }), original = try XCTUnwrap(m.messages.first { $0.uid == 6 })
        let mine = MessageSummary(uid: 90, folder: "Sent", flags: ["\\Seen"], date: original.date.addingTimeInterval(60), subject: "Re: Angebot",
                                  messageID: "<90@slyy.ai>", inReplyTo: "<6@slyy.ai>", references: ["<6@slyy.ai>"])
        m.addLookedUp([mine, reply])
        let row = try XCTUnwrap(m.threads.first { $0.messages.contains { $0.id == reply.id } }).messages.map(\.id)
        XCTAssertEqual(row, [original.id, mine.id, reply.id])
        _ = Task { await m.open(original) } // a click on the older sub-row; no server here (it ends in Try again)
        for _ in 0..<20 where m.openSummary?.id != original.id { await Task.yield() }
        XCTAssertEqual(m.openConversation.map(\.id), row, "the list's set, before any lookup")
        XCTAssertEqual(m.expandedMessages, [original.id, reply.id])
        m.selectedMessageIDs = [reply.id]
        m.selectedThreadRow = reply.id
        XCTAssertEqual(m.actionTargets(for: reply).map(\.id), [original.id, reply.id], "the conversation row")
        XCTAssertEqual(m.actionTargets(for: reply, row: false).map(\.id), [reply.id], "⌫ / #: one mail")
        m.selectedThreadRow = nil
        XCTAssertEqual(m.actionTargets(for: reply).map(\.id), [reply.id], "its sub-row")
        let again = AppModel.sample()
        again.rememberBodyForTesting(p, for: reply)
        await again.open(reply)
        XCTAssertEqual(again.openMessage?.subject, "Termin", "fetched lately: shown at once, no spinner, no server")
        XCTAssertEqual(again.expandedMessages, [reply.id])
    }

    /// Opening another conversation cancels the body fetches of the one shown before (nobody will see them), but not
    /// the fetch of the mail being opened (Try again waits for it) nor fetches the reader did not start for it.
    func testOpeningAnotherConversationCancelsOnlyItsStaleBodyLoads() {
        let stale = AppModel.staleBodyLoads(["a1", "a2", "b", "reply-original"], shown: ["a1", "a2", "a3"], keeping: "b")
        XCTAssertEqual(stale, ["a1", "a2"])
        XCTAssertEqual(AppModel.staleBodyLoads(["a1"], shown: ["a1"], keeping: "a1"), [], "Try again keeps its own fetch")
        XCTAssertEqual(AppModel.staleBodyLoads(["a1", "x"], shown: ["a1"], keeping: nil), ["a1"], "leaving the folder: all shown ones")
    }

    /// Text first: chips for the files sent with the text, then parts left out (loaded on click); one loaded meanwhile keeps chip and spot.
    func testAttachmentChipsShowFilesThenPendingParts() throws {
        let full = ParsedMessage(data: Data("Subject: x\r\nContent-Type: multipart/mixed; boundary=b\r\n\r\n--b\r\nContent-Type: text/plain\r\n\r\nHi\r\n--b\r\nContent-Type: application/pdf; name=\"a.pdf\"\r\nContent-Disposition: attachment; filename=\"a.pdf\"\r\n\r\nPDF\r\n--b--\r\n".utf8))
        let pdf = try XCTUnwrap(full.files.first)
        let pending = [AttachmentInfo(part: "3", filename: "b.zip", mimeType: "application/zip", size: 3000),
                       AttachmentInfo(part: "4", filename: "Termin.eml", mimeType: "message/rfc822", size: 900)]
        let chips = AttachmentChip.list(files: [pdf], pending: pending)
        XCTAssertEqual(chips.map(\.id), ["file-\(pdf.id)", "part-3", "part-4"])
        XCTAssertEqual(chips.map { $0.file != nil }, [true, false, false], "pending chips load when clicked")
        XCTAssertEqual(chips.map { $0.part?.part }, [nil, "3", "4"])
        XCTAssertEqual(chips.map(\.isMessage), [false, false, true], "an attached mail opens in Mailr once loaded")
        XCTAssertEqual(chips[1].size, 3000)
        let zip = pending[0].attachment(Data("ZIP".utf8), id: 99)
        let after = AttachmentChip.list(files: [pdf], pending: pending, loaded: ["3": zip])
        XCTAssertEqual(after.map(\.id), chips.map(\.id), "a loaded part keeps its chip")
        XCTAssertEqual(after[1].file?.data, Data("ZIP".utf8))
        XCTAssertEqual(after[1].size, 3)
        XCTAssertNil(after[2].file)
    }

    /// Only forwarding a text-first body waits for the whole message (files go along); replies quote text, selections carry none.
    func testOnlyAForwardOfATextFirstBodyNeedsTheWholeMessage() {
        let complete = ParsedMessage(data: Data("Subject: x\r\n\r\nHallo Welt\r\n".utf8))
        var partial = complete
        partial.pendingAttachments = [AttachmentInfo(part: "2", filename: "a.pdf", mimeType: "application/pdf", size: 10)]
        XCTAssertFalse(partial.isComplete)
        XCTAssertTrue(AppModel.needsCompleteMessage(.forward, partial))
        XCTAssertFalse(AppModel.needsCompleteMessage(.reply, partial))
        XCTAssertFalse(AppModel.needsCompleteMessage(.replyAll, partial))
        XCTAssertFalse(AppModel.needsCompleteMessage(.forward, complete))
        XCTAssertFalse(AppModel.needsCompleteMessage(.forward, partial.quoting("Hallo")), "a selection carries no attachments")
    }

    /// A reply of a text-first body is written at once; completeMessage serves a complete body the reader keeps without
    /// a server; a text-first body and the whole message are rendered apart (chips, inline images).
    func testRepliesDoNotWaitAndCompleteBodiesAreReused() async throws {
        let m = AppModel.sample()
        let s = try XCTUnwrap(m.messages.first)
        let full = ParsedMessage(data: Data("From: k@x.de\r\nSubject: Termin\r\nContent-Type: multipart/mixed; boundary=b\r\n\r\n--b\r\nContent-Type: text/plain\r\n\r\nHallo\r\n--b\r\nContent-Type: application/pdf; name=\"a.pdf\"\r\nContent-Disposition: attachment; filename=\"a.pdf\"\r\n\r\nPDF\r\n--b--\r\n".utf8))
        var partial = ParsedMessage(data: Data("From: k@x.de\r\nSubject: Termin\r\n\r\nHallo\r\n".utf8))
        partial.pendingAttachments = [AttachmentInfo(part: "2", filename: "a.pdf", mimeType: "application/pdf", size: 3)]
        m.showForTesting(s, message: partial, conversation: [s], bodies: [s.id: partial])

        m.answer(.reply, partial, of: s)
        XCTAssertEqual(m.composeDraft?.subject, "Re: Termin", "written at once, no fetch")
        XCTAssertTrue(m.completing.isEmpty)
        m.composeDraft = nil

        XCTAssertEqual(m.rendered(s.id, partial).pendingFiles.map(\.filename), ["a.pdf"])
        XCTAssertEqual(m.rendered(s.id, full).files.map(\.filename), ["a.pdf"])
        XCTAssertEqual(m.renderedCountForTesting, 2, "rendered apart, by completeness")

        m.showForTesting(s, message: full, conversation: [s], bodies: [s.id: full])
        let complete = try await m.completeMessage(s)
        XCTAssertEqual(complete.files.map(\.filename), ["a.pdf"], "the kept complete body, no server needed")
        m.answer(.forward, full, of: s)
        XCTAssertEqual(m.composeDraft?.attachments.map(\.filename), ["a.pdf"], "a forward takes the files along")
    }

    func testRecentCacheForgetsTheLeastRecentlyUsed() {
        var c = RecentCache<Int>(limit: 3)
        c.insert(1, for: "a")
        c.insert(2, for: "b")
        c.insert(3, for: "c")
        XCTAssertEqual(c.value(for: "a"), 1) // a is now the most recent
        c.insert(4, for: "d")
        XCTAssertNil(c.value(for: "b"), "the least recently used goes")
        XCTAssertEqual(c.count, 3)
        c.insert(5, for: "a") // replacing does not grow it
        XCTAssertEqual(c.count, 3)
        XCTAssertEqual(c.value(for: "a"), 5)
        c.removeAll()
        XCTAssertEqual(c.count, 0)
        XCTAssertNil(c.value(for: "c"))
    }

    /// Renderings hold inline images and attachments: at most 30 are kept, and leaving the reader drops them.
    func testRenderingsAreCappedAndDroppedWithTheReader() {
        let m = AppModel.sample(conversation: true)
        let p = ParsedMessage(data: Data("From: k@x.de\r\nSubject: Termin\r\n\r\nHallo\r\n".utf8))
        for i in 0..<45 { _ = m.rendered("m\(i)", p) }
        XCTAssertEqual(m.renderedCountForTesting, 30)
        XCTAssertFalse(m.conversationBodies.isEmpty)
        m.select(.folder("INBOX"))
        XCTAssertEqual(m.renderedCountForTesting, 0)
        XCTAssertTrue(m.conversationBodies.isEmpty && m.openConversation.isEmpty && m.expandedMessages.isEmpty)
    }

    // MARK: Agenda (#195); the rules themselves are tested in the library (AgendaTests)

    /// The model feeds AgendaBuilder what it loaded (Inbox, tasks, events) and builds once per refresh; the lines read as in the wireframe.
    func testAgendaFromTheLoadedInboxCalendarAndTasks() {
        let me = AccountSettings(email: "anna@slyy.ai", imap: ServerEndpoint(host: "mail.slyy.ai", port: 993, security: .tls),
                                 smtp: ServerEndpoint(host: "mail.slyy.ai", port: 465, security: .tls))
        let now = Date()
        let juergen = EmailAddress(name: "Jürgen Schott", address: "j.schott@schott-haustechnik.de")
        let unread = MessageSummary(uid: 1, folder: "INBOX", date: now.addingTimeInterval(-600), size: 1, from: [juergen],
                                    to: [EmailAddress(address: "anna@slyy.ai")], subject: "AW: Angebot Wärmepumpe", messageID: "<w@x>")
        let meeting = CalendarEvent(summary: "Planung Q1", start: now.addingTimeInterval(600), end: now.addingTimeInterval(2400),
                                    organizer: EmailAddress(name: "Bob Krause", address: "bob@krause.de"),
                                    attendees: [Attendee(email: "anna@slyy.ai", status: .accepted)], videoURL: URL(string: "https://vid.example/slyy-q1"))
        let overdue = CalendarTask(summary: "Montage-Angebot", due: Calendar.current.date(byAdding: .day, value: -2, to: now)!,
                                   mailSender: "Jürgen Schott <j.schott@schott-haustechnik.de>")
        let m = AppModel.offline(account: me, messages: [unread], events: [meeting], tasks: [overdue])
        XCTAssertTrue(m.agenda.isEmpty, "nothing is built before the Agenda opens")
        m.refreshAgenda(now: now)
        XCTAssertEqual(m.agenda.map(\.action), [.finish, .meet, .reply])
        XCTAssertEqual(m.agenda.map(\.group), [.now, .now, .today])

        let lines = m.agenda.map(AgendaFormat.sentence)
        XCTAssertEqual(lines, ["Finish Montage-Angebot for Jürgen", "Meet Bob about Planung Q1", "Reply to Jürgen about Angebot Wärmepumpe"])
        XCTAssertEqual(m.agenda.map(AgendaFormat.button), ["Send Jürgen", "Meet Bob", "Reply Jürgen"])
        XCTAssertEqual(AgendaFormat.tag(m.agenda[0].highlight), "OVERDUE")
        XCTAssertEqual(AgendaFormat.tag(m.agenda[1].highlight), "IN 10 MIN")
        XCTAssertNil(AgendaFormat.tag(m.agenda[2].highlight))
        XCTAssertTrue(AgendaFormat.time(m.agenda[2].time, now: now).hasPrefix("since "))

        // The person is the bold part of the sentence.
        let bold = AgendaFormat.attributed(m.agenda[2]).runs.filter { run in run.inlinePresentationIntent == .stronglyEmphasized }
        XCTAssertEqual(bold.count, 1)

        // Opening the Agenda builds its lines; closing keeps them until the next opening.
        m.agendaShown = true
        XCTAssertEqual(m.agenda.count, 3)
        m.agendaShown = false
        XCTAssertEqual(m.agenda.count, 3)
    }

    /// The time column: today's clock, a weekday within the week, "open N days".
    func testAgendaTimeWording() {
        let cal = Calendar.current
        let now = cal.date(bySettingHour: 9, minute: 50, second: 0, of: Date())!
        let later = cal.date(bySettingHour: 14, minute: 0, second: 0, of: now)!
        let inThreeDays = cal.date(byAdding: .day, value: 3, to: later)!
        XCTAssertEqual(AgendaFormat.time(.back(later), now: now), "back " + later.formatted(date: .omitted, time: .shortened))
        XCTAssertEqual(AgendaFormat.time(.at(inThreeDays), now: now),
                       inThreeDays.formatted(.dateTime.weekday(.abbreviated)) + " " + inThreeDays.formatted(date: .omitted, time: .shortened))
        XCTAssertEqual(AgendaFormat.time(.due(cal.startOfDay(for: now), allDay: true), now: now), "due today")
        XCTAssertEqual(AgendaFormat.time(.open(days: 8), now: now), "open 8 days")
        XCTAssertTrue(AgendaFormat.time(.sends(inThreeDays), now: now).hasPrefix("sends "))
    }
}

/// ⌘V and drops of images in the writer (bug: a screenshot on the clipboard could not be pasted into a mail).
final class ClipboardAttachmentTests: XCTestCase {
    func testWhatPasteDoesWithTheClipboard() {
        XCTAssertEqual(ClipboardAttachment.kind(of: ["public.png"]), .image, "screenshot to the clipboard (⌃⇧⌘4)")
        XCTAssertEqual(ClipboardAttachment.kind(of: ["public.tiff", "com.adobe.pdf"]), .image, "copied in Preview")
        XCTAssertEqual(ClipboardAttachment.kind(of: ["public.png", "public.html"]), .image, "Copy Image in Chrome")
        XCTAssertEqual(ClipboardAttachment.kind(of: ["public.tiff", "public.url", "public.utf8-plain-text"]), .image,
                       "Copy Image in Safari: the image, not its address")
        XCTAssertEqual(ClipboardAttachment.kind(of: ["public.file-url", "public.utf8-plain-text", "public.tiff"]), .files,
                       "a file copied in the Finder: the file, not its name or icon")
        XCTAssertEqual(ClipboardAttachment.kind(of: ["public.utf8-plain-text"]), .text)
        XCTAssertEqual(ClipboardAttachment.kind(of: ["public.utf8-plain-text", "public.url"]), .text, "a copied link")
        XCTAssertEqual(ClipboardAttachment.kind(of: ["public.rtf", "public.utf8-plain-text", "public.png"]), .text,
                       "text from Word or Pages comes with a picture of itself: it stays text")
        XCTAssertEqual(ClipboardAttachment.kind(of: ["com.adobe.pdf"]), .text, "nothing to attach: the text view decides")
        XCTAssertEqual(ClipboardAttachment.kind(of: []), .text)
    }

    func testImageTypeAndConversion() {
        XCTAssertEqual(ClipboardAttachment.pick(["public.tiff", "public.png"])?.type, "public.png")
        XCTAssertEqual(ClipboardAttachment.pick(["public.tiff", "public.png"])?.convert, false)
        XCTAssertEqual(ClipboardAttachment.pick(["public.jpeg"])?.convert, false, "a photo stays JPEG")
        XCTAssertEqual(ClipboardAttachment.pick(["com.compuserve.gif"])?.convert, false)
        XCTAssertEqual(ClipboardAttachment.pick(["public.tiff"])?.type, "public.tiff")
        XCTAssertEqual(ClipboardAttachment.pick(["public.tiff"])?.convert, true, "TIFF becomes PNG")
        XCTAssertEqual(ClipboardAttachment.pick(["public.heic"])?.convert, true)
        XCTAssertNil(ClipboardAttachment.pick(["public.html", "public.utf8-plain-text"]))
        XCTAssertEqual(ClipboardAttachment.fileExtension(.jpeg), "jpg")
        XCTAssertEqual(ClipboardAttachment.fileExtension(.png), "png")
    }

    func testTIFFBecomesPNG() throws {
        #if os(macOS)
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4,
                                                 hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let source = try XCTUnwrap(rep.tiffRepresentation)
        #else
        let image = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2)).image { _ in }
        let source = try XCTUnwrap(image.jpegData(compressionQuality: 0.9))
        #endif
        let png = try XCTUnwrap(ClipboardAttachment.image(source, type: "public.tiff", convert: true))
        XCTAssertEqual(png.type, .png)
        XCTAssertEqual(Array(png.data.prefix(4)), [0x89, 0x50, 0x4E, 0x47], "PNG signature")
        XCTAssertEqual(ClipboardAttachment.image(source, type: "public.png", convert: false)?.data, source, "kept as it is")
        XCTAssertNil(ClipboardAttachment.image(Data("no image".utf8), type: "public.tiff", convert: true))
    }

    #if os(macOS)
    /// Bug: ⌘V of copied rich text lost all formatting. Now bold, italic, links, lists and headings come as Markdown.
    func testRichTextPastesAsMarkdown() throws {
        let body = try XCTUnwrap(NSFont(name: "Helvetica", size: 12)), fm = NSFontManager.shared, bold = fm.convert(body, toHaveTrait: .boldFontMask)
        let s = NSMutableAttributedString()
        func add(_ text: String, _ extra: [NSAttributedString.Key: Any] = [:]) {
            s.append(NSAttributedString(string: text, attributes: ([.font: body] as [NSAttributedString.Key: Any]).merging(extra) { $1 }))
        }
        for (text, extra) in [("Big News\n", [.font: fm.convert(bold, toSize: 18)]), ("Hi ", [:]), ("dear ", [.font: bold]),
                              ("you", [.font: fm.convert(body, toHaveTrait: .italicFontMask)]), (", see ", [:]),
                              ("the site", [.link: URL(string: "https://slyy.ai")!]), (".\n\n", [:])] as [(String, [NSAttributedString.Key: Any])] { add(text, extra) }
        let items: [(NSTextList.MarkerFormat, String)] = [(.disc, "one"), (.disc, "two"), (.decimal, "first"), (.decimal, "second")]
        for (n, (format, item)) in items.enumerated() {
            let style = NSMutableParagraphStyle(), list = NSTextList(markerFormat: format, options: 0)
            style.textLists = [list]
            add("\t\(list.marker(forItemNumber: n % 2 + 1))\t\(item)\n", [.paragraphStyle: style])
        }
        add("plain end\n")
        XCTAssertEqual(RichTextMarkdown.markdown(s), "## Big News\nHi **dear** *you*, see [the site](https://slyy.ai).\n\n- one\n- two\n1. first\n2. second\nplain end")
        XCTAssertEqual(RichTextMarkdown.markdown(NSAttributedString(string: "just text\n")), "just text", "no formatting: pasted as before")
        let html = "<h1>Title</h1><p>A <b>bold</b> <i>word</i> and <a href=\"https://slyy.ai/help\">a link</a></p><ul><li>x</li><li>y</li></ul><ol><li>z</li></ol>"
        let md = RichTextMarkdown.markdown(try NSAttributedString(data: Data(html.utf8), options: [.documentType: NSAttributedString.DocumentType.html,
                                                                  .characterEncoding: String.Encoding.utf8.rawValue], documentAttributes: nil))
        for part in ["# Title", "A **bold** *word* and [a link](https://slyy.ai/help)", "- x\n- y", "1. z"] { XCTAssertTrue(md.contains(part), md) }
    }
    #endif

    func testPastedImagesGetTheirOwnNames() {
        func name(_ existing: [String], suggested: String? = nil, ext: String = "png") -> String {
            ClipboardAttachment.filename(base: "Pasted image", suggested: suggested, ext: ext, existing: existing)
        }
        XCTAssertEqual(name([]), "Pasted image 1.png")
        XCTAssertEqual(name(["Pasted image 1.png", "Offer.pdf"]), "Pasted image 2.png")
        XCTAssertEqual(name(["Pasted image 2.png"]), "Pasted image 1.png", "the first free number, never a name twice")
        XCTAssertEqual(name(["Pasted image 1.png"], ext: "jpg"), "Pasted image 1.jpg")
        XCTAssertEqual(name([], suggested: "kitten.jpeg", ext: "jpg"), "kitten.jpg", "a dragged image keeps its name")
        XCTAssertEqual(name([], suggested: "Screenshot.tiff"), "Screenshot.png", "with the extension of the data sent")
        XCTAssertEqual(name([], suggested: " "), "Pasted image 1.png")
    }
}

#if os(macOS)
@MainActor
final class CleanupTests: XCTestCase {
    var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("cleanup-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    func touch(_ path: String, modified: Date = Date()) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: url.path, contents: Data("x".utf8))
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
    }

    func testRemovesOnlyOurOldInstallers() throws {
        let installed = Date()
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Applications/Slyy Mailr.app/Contents"), withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.modificationDate: installed], ofItemAtPath: root.appendingPathComponent("Applications/Slyy Mailr.app").path)
        try touch("Downloads/slyy-mailr-0.2.1-mac-apple-silicon.dmg")
        try touch("Downloads/slyy-mailr-0.2.1-mac-apple-silicon.dmg.sha256")
        try touch("Downloads/slyy-mailr-0.2.2-mac-apple-silicon.dmg")         // = running version → old installer
        try touch("Downloads/slyy-mailr-0.3.0-mac-apple-silicon.dmg")         // newer → keep
        try touch("Downloads/SlyyMailr.dmg", modified: installed.addingTimeInterval(-3600)) // before install → old
        try touch("Downloads/SlyyMailr (1).dmg", modified: installed.addingTimeInterval(3600)) // after install → keep
        try touch("Downloads/slyy-desktop-1.0.dmg")                            // other product → keep
        try touch("Downloads/Rechnung.pdf")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Volumes/Slyy Mailr 0.2.1/Slyy Mailr.app"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Volumes/Backup"), withIntermediateDirectories: true)

        var trashed: [String] = []
        var ejected: [String] = []
        var c = InstallerCleanup(currentVersion: "0.2.2", appBundle: root.appendingPathComponent("Applications/Slyy Mailr.app"),
                                 downloads: root.appendingPathComponent("Downloads"))
        c.volumes = root.appendingPathComponent("Volumes")
        c.trash = { trashed.append($0.lastPathComponent) }
        c.eject = { ejected.append($0.lastPathComponent) }
        let report = c.run()

        XCTAssertEqual(Set(trashed), ["slyy-mailr-0.2.1-mac-apple-silicon.dmg", "slyy-mailr-0.2.1-mac-apple-silicon.dmg.sha256", "slyy-mailr-0.2.2-mac-apple-silicon.dmg", "SlyyMailr.dmg"])
        XCTAssertEqual(ejected, ["Slyy Mailr 0.2.1"])
        XCTAssertTrue(report.failed.isEmpty)
        XCTAssertTrue(report.summary.contains("4"))
    }

    func testNeverTouchesTheVolumeItRunsFrom() {
        var c = InstallerCleanup(currentVersion: "0.2.2", appBundle: URL(fileURLWithPath: "/Volumes/Slyy Mailr 0.2.2/Slyy Mailr.app"), downloads: nil)
        c.eject = { _ in XCTFail("must not eject the running app's disk") }
        XCTAssertEqual(c.runningFromVolume?.lastPathComponent, "Slyy Mailr 0.2.2")
    }

    /// CR4: removing the account forgets all its state (conversation, selection, search, calendar range once survived it).
    func testRemovingTheAccountForgetsAllOfItsState() async {
        let m = AppModel.sample(calendar: true, conversation: true)
        defer { UserDefaults.standard.removeObject(forKey: "accounts.v1") }
        m.searchText = "Angebot"
        m.quoteSelection = [m.messages[0].id: "Hallo"]
        m.phonePath = [m.messages[0]]
        XCTAssertFalse(m.openConversation.isEmpty)
        await m.removeAccount(m.account!.id)
        XCTAssertNil(m.account)
        XCTAssertEqual(m.sidebarSelection, .folder("INBOX"))
        XCTAssertTrue(m.folders.isEmpty && m.messages.isEmpty && m.totalMessages == 0)
        XCTAssertTrue(m.selectedMessageIDs.isEmpty && m.expandedThreads.isEmpty && m.expandedMessages.isEmpty)
        XCTAssertNil(m.openSummary)
        XCTAssertNil(m.openMessage)
        XCTAssertTrue(m.openConversation.isEmpty && m.conversationBodies.isEmpty && m.companions.isEmpty)
        XCTAssertTrue(m.searchText.isEmpty && !m.isSearchActive && m.quoteSelection.isEmpty && m.phonePath.isEmpty)
        XCTAssertTrue(m.events.isEmpty && m.calendars.isEmpty)
        XCTAssertNil(m.selectedEvent)
        XCTAssertTrue(m.countAdjust.isEmpty && !m.canUndoTrash && m.snoozes.isEmpty)
    }

    func testVersionParsing() {
        XCTAssertEqual(InstallerCleanup.version(inInstallerName: "slyy-mailr-0.3.5-mac-apple-silicon.dmg"), "0.3.5")
        XCTAssertNil(InstallerCleanup.version(inInstallerName: "SlyyMailr.dmg"))
        XCTAssertTrue(InstallerCleanup.isOlder("0.9.2", than: "0.10.0"))
        XCTAssertFalse(InstallerCleanup.isOlder("0.2.2", than: "0.2.2"))
    }
}

/// Renders the main screens with sample data to PNGs (uploaded by CI) to compare with the wireframes.
@MainActor
final class ScreenshotTests: XCTestCase {
    var outDir: URL {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SLYY_SNAPSHOT_DIR"] ?? NSTemporaryDirectory()).appendingPathComponent("screens")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Renders in a real (off-screen) window so scroll views, lists and text fields draw like in the app.
    func render<V: View>(_ view: V, _ name: String, width: CGFloat = 1280, height: CGFloat = 800) throws {
        Slyy.registerFonts()
        let content = view.frame(width: width, height: height).font(Slyy.body).foregroundStyle(Slyy.ink).background(Color.white)
            .environment(\.colorScheme, .light)
        let host = NSHostingView(rootView: content)
        host.frame = NSRect(x: 0, y: 0, width: width, height: height)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        window.orderFrontRegardless()
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(1.0)) // lazy stacks, async layout, fonts
        host.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds), "\(name) did not render")
        host.cacheDisplay(in: host.bounds, to: rep)
        window.orderOut(nil)
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        try png.write(to: outDir.appendingPathComponent("\(name).png"))
        XCTAssertGreaterThan(png.count, 5_000, "\(name) looks empty")
    }

    func testMail() throws {
        try render(DesktopShell().environment(AppModel.sample()), "1-mail")
    }

    func testConversation() throws {
        let m = AppModel.sample(conversation: true)
        m.havenState = .connected
        try render(DesktopShell().environment(m), "6-conversation")
    }

    func testCompose() throws {
        let m = AppModel.sample()
        var d = ComposeDraft(to: "\"Jürgen Schott\" <j.schott@schott-haustechnik.de>, ", subject: "Re: Angebot Wärmepumpe")
        d.body = "Hallo Herr Schott,\n\nanbei das überarbeitete Angebot. Wollen wir die Details morgen kurz per Video besprechen?\n\n-- \nAnna Weber · Slyy"
        d.videoURL = URL(string: "https://vid.rocket.re-cloud.io/slyy-p3w8kx2m9qtz7ghd4fna")
        d.attachments = [OutgoingAttachment(filename: "Angebot-2026-118.pdf", mimeType: "application/pdf", data: Data(count: 212_000))]
        d.lastSaved = Date()
        d.blueReply = true
        d.quoted = "\n\nOn 26 Nov 2026 at 09:12, Jürgen Schott <j.schott@schott-haustechnik.de> wrote:\n> Guten Morgen Frau Weber,\n> können Sie das Angebot bis Freitag anpassen?"
        m.havenState = .connected
        try render(ComposeView(draft: d).environment(m), "2-compose", width: 860, height: 680)
    }

    func testAskHaven() throws {
        let m = AppModel.sample()
        m.havenState = .connected
        let start = Calendar.current.date(bySettingHour: 10, minute: 0, second: 0, of: Date().addingTimeInterval(4 * 86400))!
        let bar = AskHavenBar(context: { .forMessage(m.openMessage!, me: "anna@slyy.ai") }, quickActions: QuickAction.reader,
                              draftButtons: [("Reply with this", { _ in })],
                              placeholder: "Ask Haven about this mail…",
                              seed: (answer: "Herr Schott möchte das Angebot für die Wärmepumpe bis Freitag. In Odoo gibt es dazu die Aufgabe „Angebot Schott“ (neu angelegt).",
                                     proposals: [
                                        .draft(DraftProposal(body: "Guten Tag Herr Schott,\n\nvielen Dank für Ihre Anfrage. Das Angebot erhalten Sie bis Freitag.")),
                                        .event(EventProposal(title: "Abstimmung Angebot Schott", start: start, end: start.addingTimeInterval(1800),
                                                             attendees: [EmailAddress(name: "Jürgen Schott", address: "j.schott@schott-haustechnik.de")], video: true)),
                                        .action(ActionProposal(title: "Task in Odoo", detail: "Montage in SO-2026-118 ergänzen · Anna · due Friday",
                                                               tool: "odoo__create_task", arguments: ["name": "Montage ergänzen"])),
                                     ]))
        try render(VStack(spacing: 0) { Spacer(); bar }.environment(m), "10-ask-haven", width: 760, height: 620)
    }

    func testUpdateWindow() throws {
        let notes = """
        Slyy Mailr 0.3.3 — Gmail and Google Workspace

        **Gmail and Google Workspace accounts**: type the address and Slyy Mailr fills in Google's servers by itself
        and shows how to create an app password.

        **Gmail behaves like Gmail**: Archive moves mail to All Mail, and sent mail is no longer filed twice.

        - Same on Mac, iPhone and iPad.
        - Signed with Developer ID and notarized by Apple.
        """
        let blocks = MarkdownNotes.blocks(notes)
        XCTAssertEqual(blocks.first, .heading("Slyy Mailr 0.3.3 — Gmail and Google Workspace"))
        XCTAssertEqual(blocks[1], .paragraph("**Gmail and Google Workspace accounts**: type the address and Slyy Mailr fills in Google's servers by itself and shows how to create an app password."), "hard-wrapped lines become one paragraph")
        XCTAssertEqual(blocks.suffix(2), [.bullet("Same on Mac, iPhone and iPad."), .bullet("Signed with Developer ID and notarized by Apple.")])
        XCTAssertEqual(String(MarkdownNotes.inline("**Gmail** works").characters), "Gmail works", "Markdown markers are rendered, not shown")

        let prompt = UpdatePrompt()
        prompt.phase = .found(version: "0.3.3", notes: notes, downloaded: false)
        try render(UpdateView(prompt: prompt), "12-update", width: 520, height: 470)
    }

    func testSettingsTabs() throws {
        for (tab, section, name) in [(SettingsTab.mail, SettingsSection.account, "7-settings-mail"), (.mail, .senders, "7b-settings-senders"),
                                     (.calendar, .calendarServer, "8-settings-calendar"), (.video, .videoServer, "9-settings-video")] {
            let m = AppModel.sample(calendar: true)
            try render(SettingsView(tab: tab, section: section).environment(m), name, width: 880, height: 680)
        }
    }

    func testSetup() throws {
        let m = AppModel.sample()
        try render(AccountSetupView().environment(m), "3-setup")
        try render(AccountSetupView(initialEmail: "anna@gmail.com").environment(m), "3b-setup-gmail", height: 900)
    }

    /// Wide: the agenda docked. The smallest window: hidden, then over the calendar (the header's toggle).
    func testCalendar() throws {
        let m = AppModel.sample(calendar: true)
        try render(DesktopShell().environment(m), "4-calendar")
        try render(DesktopShell().environment(m), "4b-calendar-narrow", width: 1000)
        m.toggleSidePanel() // closes the event over the calendar
        m.toggleSidePanel() // opens the agenda over it
        try render(DesktopShell().environment(m), "4c-calendar-overlay", width: 1000)
    }

    func testEventEditor() throws {
        let m = AppModel.sample(calendar: true)
        var e = CalendarEvent(summary: "Abstimmung Angebot Schott", start: Date(), end: Date().addingTimeInterval(1800))
        e.attendees = [Attendee(email: "j.schott@schott-haustechnik.de", name: "Jürgen Schott"), Attendee(email: "heiko@slyy.ai", name: "Heiko Meier")]
        e.organizer = EmailAddress(name: "Anna Weber", address: "anna@slyy.ai")
        e.videoURL = URL(string: "https://vid.rocket.re-cloud.io/slyy-r4t9mw2kq8zx7bnhc3pe")
        e.notes = "Montage-Option und Lieferzeit klären."
        try render(EventEditorView(event: e).environment(m), "5-new-meeting", width: 640, height: 800)
    }
}
#endif
