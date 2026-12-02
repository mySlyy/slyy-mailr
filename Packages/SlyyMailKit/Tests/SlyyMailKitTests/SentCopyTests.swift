import XCTest
@testable import SlyyMailKit

/// "Why can't I find Drafts sent in the Sent folder?": where the copy of a sent mail goes, and that a copy the
/// server refuses is reported instead of silently lost.
final class SentCopyTests: XCTestCase {
    override func tearDown() { Transport.factory = nil }

    let account = AccountSettings(email: "sentcopy@example.com", displayName: "", imap: ServerEndpoint(host: "imap.test", port: 143, security: .plain),
                                  smtp: ServerEndpoint(host: "smtp.test", port: 25, security: .plain), caldavURL: "")

    func setUp(_ store: FakeIMAPStore) {
        var inData = false
        let smtp = ScriptedServer(greeting: "220 smtp.test ready") { line in
            if inData {
                if line == "." { inData = false; return ["250 queued"] }
                return []
            }
            switch line.split(separator: " ").first.map({ String($0).uppercased() }) ?? "" {
            case "EHLO": return ["250-smtp.test", "250 AUTH PLAIN"]
            case "AUTH": return ["235 ok"]
            case "DATA": inData = true; return ["354 go ahead"]
            case "QUIT": return ["221 bye"]
            default: return ["250 ok"]
            }
        }
        Transport.factory = { ep in ep.host == "smtp.test" ? smtp : store.server() }
    }

    func draft(text: String) -> OutgoingMessage {
        OutgoingMessage(from: EmailAddress(address: "sentcopy@example.com"), to: [EmailAddress(address: "x@example.com")],
                        subject: "Draft", text: text, messageID: "<sent-draft-1@example.com>")
    }

    func send(_ store: FakeIMAPStore, draftFirst: Bool = true) async throws -> (any Error)? {
        setUp(store)
        let mail = MailService(account: account, password: "secret")
        let uid = draftFirst ? try await mail.saveDraft(draft(text: "one"), replacing: nil) : nil
        let problem: (any Error)? = try await mail.send(draft(text: "final"), replacingDraft: uid)
        await mail.disconnect()
        return problem as (any Error)?
    }

    /// mailcow marks several folders \Sent ("Sent", "Sent Items", "Gesendete Objekte", …); the copy went to the
    /// one first in alphabetical order ("Gesendete Objekte"), not to "Sent", which SOGo and other clients use.
    func testSeveralSentFoldersFileIntoTheDefaultOne() async throws {
        let store = FakeIMAPStore(uidplus: true)
        store.list = [#"* LIST (\HasNoChildren) "/" "INBOX""#, #"* LIST (\HasNoChildren \Drafts) "/" "Drafts""#,
                      #"* LIST (\HasNoChildren \Sent) "/" "Gesendete Objekte""#, #"* LIST (\HasNoChildren \Sent) "/" "Sent""#,
                      #"* LIST (\HasNoChildren \Sent) "/" "Sent Items""#, #"* LIST (\HasNoChildren \Drafts) "/" "Entw&APw-rfe""#]
        store.folders["Gesendete Objekte"] = []
        store.folders["Sent Items"] = []
        store.folders["Entw&APw-rfe"] = []
        let problem = try await send(store)
        XCTAssertNil(problem)
        XCTAssertEqual(store.uids("Sent").count, 1, "the copy is in Sent")
        XCTAssertEqual(store.uids("Gesendete Objekte"), [])
        XCTAssertEqual(store.uids("Sent Items"), [])
        XCTAssertEqual(store.uids("Drafts"), [], "the draft was saved in and removed from Drafts, not Entwürfe")
    }

    /// Without SPECIAL-USE, the folders found by name: "Sent" before "Gesendet" (not the alphabetical first).
    func testNameGuessPrefersTheDefaultName() async throws {
        let store = FakeIMAPStore(uidplus: true)
        store.list = [#"* LIST (\HasNoChildren) "/" "INBOX""#, #"* LIST (\HasNoChildren) "/" "Drafts""#,
                      #"* LIST (\HasNoChildren) "/" "Gesendet""#, #"* LIST (\HasNoChildren) "/" "Sent""#]
        store.folders["Gesendet"] = []
        let problem = try await send(store)
        XCTAssertNil(problem)
        XCTAssertEqual(store.uids("Sent").count, 1)
        XCTAssertEqual(store.uids("Gesendet"), [])
    }

    /// A refused APPEND (over quota, message too large) was swallowed: the mail went out but no copy anywhere and no
    /// word to the user. Now send succeeds and returns the reason; the draft still leaves Drafts (the mail is out).
    func testRefusedCopyIsReported() async throws {
        let store = FakeIMAPStore(uidplus: true)
        setUp(store)
        let mail = MailService(account: account, password: "secret")
        let uid = try await mail.saveDraft(draft(text: "one"), replacing: nil)
        store.refuseAppend = "[OVERQUOTA] Quota exceeded"
        let problem: (any Error)? = try await mail.send(draft(text: "final"), replacingDraft: uid)
        await mail.disconnect()
        let text = try XCTUnwrap(problem, "the missing copy is reported").localizedDescription
        XCTAssertTrue(text.contains("Quota exceeded"), text)
        XCTAssertEqual(store.uids("Sent"), [])
        XCTAssertEqual(store.uids("Drafts"), [], "the mail is out: its draft goes")
    }

    /// Courier and Dovecot with an "INBOX." prefix keep every folder below the Inbox and refuse "Sent" beside it:
    /// a missing Sent was created as "Sent" (refused, copy lost silently). Now as "INBOX.Sent".
    func testMissingSentIsCreatedInTheInboxNamespace() async throws {
        let store = FakeIMAPStore(uidplus: true)
        store.list = [#"* LIST (\HasChildren) "." "INBOX""#, #"* LIST (\HasNoChildren) "." "INBOX.Drafts""#,
                      #"* LIST (\HasNoChildren) "." "INBOX.Trash""#]
        store.folders["INBOX.Drafts"] = []
        store.folders["INBOX.Trash"] = []
        store.createPrefix = "INBOX."
        let problem = try await send(store, draftFirst: false)
        XCTAssertNil(problem)
        XCTAssertTrue(store.log.contains { $0.contains(#"CREATE "INBOX.Sent""#) }, store.log.joined(separator: "\n"))
        XCTAssertEqual(store.uids("INBOX.Sent").count, 1)
    }

    /// Creating Sent fails too: reported, not swallowed.
    func testSentThatCannotBeCreatedIsReported() async throws {
        let store = FakeIMAPStore(uidplus: true)
        store.list = [#"* LIST (\HasNoChildren) "/" "INBOX""#, #"* LIST (\HasNoChildren \Drafts) "/" "Drafts""#]
        store.createPrefix = "nothing allowed"
        let problem = try await send(store)
        XCTAssertNotNil(problem)
        XCTAssertEqual(store.uids("Drafts"), [])
    }

    /// Sent renamed or deleted in another app after the folder list was loaded: APPEND says [TRYCREATE]; the list is
    /// read again and the copy filed where Sent is now.
    func testStaleSentIsLookedUpAgain() async throws {
        let store = FakeIMAPStore(uidplus: true)
        setUp(store)
        let mail = MailService(account: account, password: "secret")
        _ = try await mail.folders()
        store.folders["Sent"] = nil
        store.folders["Sent Messages"] = []
        store.list = [#"* LIST (\HasNoChildren) "/" "INBOX""#, #"* LIST (\HasNoChildren \Drafts) "/" "Drafts""#,
                      #"* LIST (\HasNoChildren \Sent) "/" "Sent Messages""#]
        let problem: (any Error)? = try await mail.send(draft(text: "final"))
        await mail.disconnect()
        XCTAssertNil(problem)
        XCTAssertEqual(store.uids("Sent Messages").count, 1)
    }

    func testPreferenceOrder() {
        XCTAssertLessThan(SpecialUse.preference("Sent", for: .sent), SpecialUse.preference("Gesendete Objekte", for: .sent))
        XCTAssertLessThan(SpecialUse.preference("gesendet", for: .sent), SpecialUse.preference("My sent stuff", for: .sent))
        XCTAssertEqual(SpecialUse.from(name: "Éléments envoyés"), .sent)
        XCTAssertEqual(SpecialUse.from(name: "Entwürfe"), .drafts)
    }
}

/// The same against the local Dovecot (SLYY_IT=1): a saved draft sent, its copy in Sent once, the draft gone.
/// Also run against a Dovecot configured like mailcow (several localized \Sent folders): the copy lands in "Sent".
final class SentCopyIntegrationTests: XCTestCase {
    func testDraftSentLandsInSent() async throws {
        let acc = try TestAccount.local("sentcopy@example.com")
        let mail = acc.mail()
        var m = OutgoingMessage(from: acc.address, to: [EmailAddress(address: "nobody@example.invalid")], subject: acc.tagged("sent from a draft"), text: "hello")
        m.messageID = "<sentcopy-\(UUID().uuidString)@example.com>"
        let uid = try await mail.saveDraft(m, replacing: nil)
        let problem = try await mail.send(m, replacingDraft: uid)
        XCTAssertNil(problem)
        let found = try await mail.folder(.sent)
        let sent = try XCTUnwrap(found)
        XCTAssertEqual(sent.name, "Sent")
        let inSent = try await mail.messages(in: sent.serverPath, page: 0).messages.filter { $0.subject == m.subject }
        XCTAssertEqual(inSent.count, 1)
        let drafts = try await mail.folderPath(.drafts)
        let inDrafts = try await mail.messages(in: drafts, page: 0).messages.filter { $0.subject == m.subject }
        XCTAssertEqual(inDrafts.count, 0)
        await acc.cleanUp(mail)
        await mail.disconnect()
    }
}
