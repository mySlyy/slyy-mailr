import XCTest
@testable import SlyyMailKit

/// A tiny stateful IMAP server: folders with UIDs, Message-IDs, subjects and \Deleted flags; UIDPLUS optional.
final class FakeIMAPStore: @unchecked Sendable {
    struct Mail { var uid: UInt32; var messageID: String; var deleted = false; var subject = "" }
    var uidValidity: UInt32 = 1
    let uidplus: Bool
    var folders: [String: [Mail]] = ["INBOX": [], "Drafts": [], "Sent": [], "Trash": []]
    var nextUID: UInt32 = 1
    var selected: String?
    /// The folder list (LIST replies without the tag line).
    var list = [#"* LIST (\HasNoChildren) "/" "INBOX""#, #"* LIST (\HasNoChildren \Drafts) "/" "Drafts""#,
                #"* LIST (\HasNoChildren \Sent) "/" "Sent""#, #"* LIST (\HasNoChildren \Trash) "/" "Trash""#]
    /// An APPEND refused with this text (e.g. "[OVERQUOTA] Quota exceeded").
    var refuseAppend: String?
    /// CREATE refused unless the name starts with this (Courier: only below "INBOX.").
    var createPrefix = ""
    private(set) var log: [String] = []
    // APPEND in progress (LITERAL+: the message lines follow the command line)
    private var appendTag: String?
    private var appendFolder = ""
    private var appendRemaining = 0
    private var appendMessageID = ""

    init(uidplus: Bool) { self.uidplus = uidplus }

    func server() -> ScriptedServer {
        ScriptedServer(greeting: "* OK ready") { [self] line in handle(line) }
    }

    func uids(_ folder: String) -> [UInt32] { (folders[folder] ?? []).map(\.uid) }

    private static func quoted(_ s: Substring) -> String? {
        guard let a = s.firstIndex(of: "\"") else { return nil }
        let rest = s[s.index(after: a)...]
        guard let b = rest.firstIndex(of: "\"") else { return nil }
        return String(rest[..<b])
    }

    private static func allQuoted(_ s: String) -> [String] {
        s.components(separatedBy: "\"").enumerated().filter { $0.offset % 2 == 1 }.map(\.element)
    }

    /// FETCH replies with the headers (or the whole source for BODY.PEEK[]) as a literal.
    private func fetch(_ mails: [(seq: Int, mail: Mail)], items: String, tag: String) -> [String] {
        var out: [String] = []
        for (seq, m) in mails {
            let header = "Message-ID: \(m.messageID)\r\nSubject: \(m.subject)\r\n\r\n"
            let full = items.uppercased().contains("BODY.PEEK[]")
            let text = full ? header + "body of \(m.subject)\r\n" : header
            let key = full ? "BODY[]" : "BODY[HEADER.FIELDS (MESSAGE-ID SUBJECT)]"
            out.append("* \(seq) FETCH (UID \(m.uid) FLAGS (\(m.deleted ? "\\Deleted" : "")) \(key) {\(text.utf8.count)}")
            out += text.components(separatedBy: "\r\n").dropLast()
            out.append(")")
        }
        return out + ["\(tag) OK"]
    }

    private static func uidSet(_ s: String) -> Set<UInt32> {
        var out = Set<UInt32>()
        for part in s.split(separator: ",") {
            let r = part.split(separator: ":").compactMap { UInt32($0) }
            if r.count == 2 { for u in r[0]...r[1] { out.insert(u) } } else if let u = r.first { out.insert(u) }
        }
        return out
    }

    private func handle(_ line: String) -> [String] {
        log.append(line)
        if let tag = appendTag {
            if appendMessageID.isEmpty, line.lowercased().hasPrefix("message-id:") {
                appendMessageID = line.dropFirst("message-id:".count).trimmingCharacters(in: .whitespaces)
            }
            if appendRemaining > 0 {
                appendRemaining -= line.utf8.count + 2
                if appendRemaining >= 0 { return [] }
            }
            appendTag = nil
            if let refuseAppend { return ["\(tag) NO \(refuseAppend)"] }
            guard folders[appendFolder] != nil else { return ["\(tag) NO [TRYCREATE] Mailbox doesn't exist: \(appendFolder)"] }
            let uid = nextUID
            nextUID += 1
            folders[appendFolder, default: []].append(Mail(uid: uid, messageID: appendMessageID))
            return [uidplus ? "\(tag) OK [APPENDUID 1 \(uid)] Append completed" : "\(tag) OK Append completed"]
        }
        let parts = line.split(separator: " ", maxSplits: 2).map(String.init)
        guard parts.count >= 2 else { return [] }
        let tag = parts[0], rest = parts.count > 2 ? parts[2] : ""
        switch parts[1].uppercased() {
        case "CAPABILITY":
            return ["* CAPABILITY IMAP4rev1 LITERAL+ IDLE\(uidplus ? " UIDPLUS" : "")", "\(tag) OK"]
        case "LOGIN": return ["\(tag) OK logged in"]
        case "LIST": return list + ["\(tag) OK"]
        case "CREATE":
            let name = FakeIMAPStore.quoted(Substring(rest)) ?? rest
            guard name.hasPrefix(createPrefix) else { return ["\(tag) NO Invalid mailbox name"] }
            folders[name] = folders[name] ?? []
            return ["\(tag) OK"]
        case "SELECT", "EXAMINE":
            selected = FakeIMAPStore.quoted(Substring(rest)) ?? rest
            return ["* \(folders[selected!]?.count ?? 0) EXISTS", "* OK [UIDVALIDITY \(uidValidity)] ok", "* OK [UIDNEXT \(nextUID)] ok", "\(tag) OK [READ-WRITE] selected"]
        case "APPEND":
            appendTag = tag
            appendFolder = FakeIMAPStore.quoted(Substring(rest)) ?? ""
            appendMessageID = ""
            if let open = rest.lastIndex(of: "{"), let n = Int(rest[rest.index(after: open)...].filter(\.isNumber)) { appendRemaining = n }
            return []
        case "EXPUNGE":
            folders[selected ?? ""]?.removeAll { $0.deleted }
            return ["\(tag) OK"]
        case "FETCH":
            // FETCH low:high items (sequence numbers)
            let a = rest.split(separator: " ", maxSplits: 1).map(String.init)
            let r = (a.first ?? "").split(separator: ":").compactMap { Int($0) }
            let list = folders[selected ?? ""] ?? []
            let lo = r.first ?? 1, hi = r.last ?? lo
            let hits = list.enumerated().filter { $0.offset + 1 >= lo && $0.offset + 1 <= hi }.map { ($0.offset + 1, $0.element) }
            return fetch(hits, items: a.count > 1 ? a[1] : "", tag: tag)
        case "UID":
            guard let f = selected else { return ["\(tag) BAD no mailbox"] }
            let args = rest.split(separator: " ", maxSplits: 1).map(String.init)
            switch args.first?.uppercased() {
            case "SEARCH":
                let q = args.count > 1 ? args[1] : ""
                let hits: [UInt32]
                if q.uppercased().hasPrefix("HEADER MESSAGE-ID") || q.uppercased().hasPrefix("OR HEADER MESSAGE-ID") {
                    let ids = FakeIMAPStore.allQuoted(q)
                    hits = (folders[f] ?? []).filter { m in ids.contains { m.messageID.lowercased().contains($0.lowercased()) } }.map(\.uid) // SEARCH ignores case
                } else if q.uppercased() == "DELETED" {
                    hits = (folders[f] ?? []).filter(\.deleted).map(\.uid)
                } else {
                    hits = []
                }
                return ["* SEARCH" + hits.map { " \($0)" }.joined(), "\(tag) OK"]
            case "STORE":
                let a = (args.count > 1 ? args[1] : "").split(separator: " ", maxSplits: 1).map(String.init)
                let set = FakeIMAPStore.uidSet(a.first ?? "")
                let add = a.count > 1 && a[1].hasPrefix("+")
                if a.count > 1, a[1].contains("\\Deleted") {
                    for i in folders[f]!.indices where set.contains(folders[f]![i].uid) { folders[f]![i].deleted = add }
                }
                return ["\(tag) OK"]
            case "FETCH":
                let a = (args.count > 1 ? args[1] : "").split(separator: " ", maxSplits: 1).map(String.init)
                let set = FakeIMAPStore.uidSet(a.first ?? "")
                let hits = (folders[f] ?? []).enumerated().filter { set.contains($0.element.uid) }.map { ($0.offset + 1, $0.element) }
                return fetch(hits, items: a.count > 1 ? a[1] : "", tag: tag)
            case "COPY", "MOVE":
                let a = (args.count > 1 ? args[1] : "").split(separator: " ", maxSplits: 1).map(String.init)
                let set = FakeIMAPStore.uidSet(a.first ?? "")
                let target = FakeIMAPStore.quoted(Substring(a.count > 1 ? a[1] : "")) ?? (a.count > 1 ? a[1] : "")
                let moving = (folders[f] ?? []).filter { set.contains($0.uid) }
                if args.first?.uppercased() == "MOVE" { folders[f]?.removeAll { set.contains($0.uid) } }
                for var m in moving { m.uid = nextUID; nextUID += 1; m.deleted = false; folders[target, default: []].append(m) }
                return ["\(tag) OK"]
            case "EXPUNGE":
                guard uidplus else { return ["\(tag) BAD no UIDPLUS"] }
                let set = FakeIMAPStore.uidSet(args.count > 1 ? args[1] : "")
                folders[f]?.removeAll { $0.deleted && set.contains($0.uid) }
                return ["\(tag) OK"]
            default: return ["\(tag) OK"]
            }
        case "LOGOUT": return ["* BYE", "\(tag) OK"]
        default: return ["\(tag) OK"]
        }
    }
}

/// Saving drafts: every autosave replaces the previous copy, with or without UIDPLUS (APPENDUID).
final class DraftTests: XCTestCase {
    override func tearDown() { Transport.factory = nil }

    let account = AccountSettings(email: "r4@example.com", displayName: "", imap: ServerEndpoint(host: "imap.test", port: 143, security: .plain),
                                  smtp: ServerEndpoint(host: "smtp.test", port: 25, security: .plain), caldavURL: "")

    func smtpServer() -> ScriptedServer {
        var inData = false
        return ScriptedServer(greeting: "220 smtp.test ready") { line in
            if inData {
                if line == "." { inData = false; return ["250 queued"] }
                return []
            }
            let cmd = line.split(separator: " ").first.map { String($0).uppercased() } ?? ""
            switch cmd {
            case "EHLO": return ["250-smtp.test", "250 AUTH PLAIN"]
            case "AUTH": return ["235 ok"]
            case "DATA": inData = true; return ["354 go ahead"]
            case "QUIT": return ["221 bye"]
            default: return ["250 ok"]
            }
        }
    }

    func setUp(_ store: FakeIMAPStore) {
        let smtp = smtpServer()
        Transport.factory = { ep in ep.host == "smtp.test" ? smtp : store.server() }
    }

    func draft(_ id: String = "<draft-1@example.com>", text: String) -> OutgoingMessage {
        OutgoingMessage(from: EmailAddress(address: "r4@example.com"), to: [EmailAddress(address: "x@example.com")],
                        subject: "Draft", text: text, messageID: id)
    }

    func testAutosavesWithoutUIDPLUSLeaveOneDraft() async throws {
        let store = FakeIMAPStore(uidplus: false)
        setUp(store)
        let mail = MailService(account: account, password: "secret")
        let first = try await mail.saveDraft(draft(text: "one"), replacing: nil)
        XCTAssertNotNil(first, "UID found by Message-ID when APPEND reports none")
        let second = try await mail.saveDraft(draft(text: "two"), replacing: first)
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(store.live("Drafts"), [second].compactMap { $0 }, "the previous copy is replaced")
        XCTAssertEqual(store.live("Drafts").count, 1, "one draft after two autosaves")
        // Even if the caller lost the UID, the old copies go (found by Message-ID). Without UIDPLUS they are only marked
        // \Deleted (hidden in Mailr), never removed with a mailbox-wide EXPUNGE.
        let third = try await mail.saveDraft(draft(text: "three"), replacing: nil)
        XCTAssertEqual(store.live("Drafts"), [third].compactMap { $0 })
        XCTAssertEqual(store.live("Drafts").count, 1)
        await mail.disconnect()
    }

    func testOtherDraftsStay() async throws {
        let store = FakeIMAPStore(uidplus: false)
        setUp(store)
        let mail = MailService(account: account, password: "secret")
        let other = try await mail.saveDraft(draft("<other@example.com>", text: "other"), replacing: nil)
        let a = try await mail.saveDraft(draft(text: "one"), replacing: nil)
        let b = try await mail.saveDraft(draft(text: "two"), replacing: a)
        XCTAssertEqual(store.live("Drafts"), [other, b].compactMap { $0 })
        XCTAssertEqual(store.live("Drafts").count, 2)
        await mail.disconnect()
    }

    func testSendRemovesDraftWithoutUIDPLUS() async throws {
        let store = FakeIMAPStore(uidplus: false)
        setUp(store)
        let mail = MailService(account: account, password: "secret")
        let uid = try await mail.saveDraft(draft(text: "one"), replacing: nil)
        _ = try await mail.saveDraft(draft(text: "two"), replacing: uid)
        // The UID got lost (e.g. older app state): the draft is still found by its Message-ID.
        try await mail.send(draft(text: "final"), replacingDraft: nil)
        XCTAssertEqual(store.live("Drafts"), [], "no draft copy left after sending")
        XCTAssertEqual(store.uids("Sent").count, 1)
        await mail.disconnect()
    }

    /// "Drafts don't delete": sending with a known draft UID also removes an older copy with the same Message-ID
    /// (left by a failed expunge); before, it stayed and showed in Drafts in place of the sent draft.
    func testSendRemovesEveryCopyOfTheDraft() async throws {
        let store = FakeIMAPStore(uidplus: true)
        setUp(store)
        let mail = MailService(account: account, password: "secret")
        let uid = try await mail.saveDraft(draft(text: "one"), replacing: nil)
        store.folders["Drafts"]?.insert(.init(uid: 99, messageID: "<draft-1@example.com>", subject: "Draft"), at: 0) // a stray older copy
        try await mail.send(draft(text: "final"), replacingDraft: uid)
        XCTAssertEqual(store.uids("Drafts"), [], "no copy of the sent draft is left")
        await mail.disconnect()
    }

    func testUIDPLUSUsesAppendUID() async throws {
        let store = FakeIMAPStore(uidplus: true)
        setUp(store)
        let mail = MailService(account: account, password: "secret")
        let first = try await mail.saveDraft(draft(text: "one"), replacing: nil)
        let searched = store.log.count
        let second = try await mail.saveDraft(draft(text: "two"), replacing: first)
        XCTAssertEqual(store.uids("Drafts"), [second].compactMap { $0 })
        XCTAssertFalse(store.log.dropFirst(searched).contains { $0.contains("SEARCH") }, "the UID is known: no search")
        try await mail.send(draft(text: "final"), replacingDraft: second)
        XCTAssertEqual(store.uids("Drafts"), [])
        await mail.disconnect()
    }
}

/// Drafts count bug ("Drafts 2" over an empty list): replaced and discarded copies must really leave Drafts.
final class DraftExpungeTests: XCTestCase {
    override func tearDown() { Transport.factory = nil }

    let account = AccountSettings(email: "r4@example.com", displayName: "", imap: ServerEndpoint(host: "imap.test", port: 143, security: .plain),
                                  smtp: ServerEndpoint(host: "smtp.test", port: 25, security: .plain), caldavURL: "")

    func draft(_ id: String = "<draft-1@example.com>", text: String) -> OutgoingMessage {
        OutgoingMessage(from: EmailAddress(address: "r4@example.com"), to: [EmailAddress(address: "x@example.com")],
                        subject: "Draft", text: text, messageID: id)
    }

    /// The state behind the report: drafts flagged \Deleted but not expunged still count (SELECT/STATUS: 2) and
    /// come back in the page, flagged, for the app to hide (and not to count).
    func testDeletedButNotExpungedDraftsStillCount() async throws {
        let store = FakeIMAPStore(uidplus: true)
        store.folders["Drafts"] = [.init(uid: 1, messageID: "<a@x>", deleted: true, subject: "A"), .init(uid: 2, messageID: "<b@x>", deleted: true, subject: "B")]
        Transport.factory = { _ in store.server() }
        let mail = MailService(account: account, password: "secret")
        let r = try await mail.messages(in: "Drafts", page: 0)
        XCTAssertEqual(r.total, 2, "the server still counts both")
        XCTAssertEqual(r.messages.count, 2)
        XCTAssertTrue(r.messages.allSatisfy { $0.flags.contains("\\Deleted") })
        await mail.disconnect()
    }

    /// With UIDPLUS but without the previous UID (a recovered draft), the older copy is found by its Message-ID and
    /// removed with UID EXPUNGE; before, it stayed and Drafts counted one draft more than it listed.
    func testUIDPLUSSaveWithoutPreviousUIDRemovesOlderCopies() async throws {
        let store = FakeIMAPStore(uidplus: true)
        Transport.factory = { _ in store.server() }
        let mail = MailService(account: account, password: "secret")
        _ = try await mail.saveDraft(draft(text: "one"), replacing: nil)
        let other = try await mail.saveDraft(draft("<other@example.com>", text: "other"), replacing: nil)
        let again = try await mail.saveDraft(draft(text: "two"), replacing: nil) // the UID of "one" was lost
        XCTAssertEqual(store.uids("Drafts"), [other, again].compactMap { $0 }, "one copy per draft")
        XCTAssertTrue(store.log.contains { $0.contains("UID EXPUNGE") })
        XCTAssertFalse(store.log.contains { $0.hasSuffix(" EXPUNGE") && !$0.contains("UID EXPUNGE") }, "never a plain EXPUNGE with UIDPLUS")
        await mail.disconnect()
    }

    /// Without UIDPLUS the replaced copy is only marked \Deleted: a plain EXPUNGE could take along drafts other
    /// clients only marked, so it is never sent.
    func testSaveWithoutUIDPLUSOnlyMarksItsOwnCopy() async throws {
        let store = FakeIMAPStore(uidplus: false)
        store.folders["Drafts"] = [.init(uid: 1, messageID: "<theirs@x>", deleted: true, subject: "Theirs")]
        store.nextUID = 2
        Transport.factory = { _ in store.server() }
        let mail = MailService(account: account, password: "secret")
        let first = try await mail.saveDraft(draft(text: "one"), replacing: nil)
        let second = try await mail.saveDraft(draft(text: "two"), replacing: first)
        XCTAssertEqual(store.uids("Drafts"), [1, first, second].compactMap { $0 }, "nothing removed")
        XCTAssertEqual(store.live("Drafts"), [second].compactMap { $0 }, "the replaced copy is marked deleted")
        XCTAssertEqual(store.folders["Drafts"]?.first?.deleted, true, "the other client's stays marked")
        try await mail.deleteDraft(messageID: "<draft-1@example.com>", uid: second)
        XCTAssertEqual(store.live("Drafts"), [], "Discard leaves no visible copy")
        XCTAssertFalse(store.log.contains { $0.hasSuffix(" EXPUNGE") }, "never a mailbox-wide EXPUNGE")
        await mail.disconnect()
    }
}

extension FakeIMAPStore {
    /// UIDs in a folder that are not marked \Deleted (what Mailr lists).
    func live(_ folder: String) -> [UInt32] { (folders[folder] ?? []).filter { !$0.deleted }.map(\.uid) }
}

/// UIDPLUS path on the local Dovecot (the local SMTP sink only knows alice/bob, so no send here).
final class DraftIntegrationTests: XCTestCase {
    func testAutosaveReplacesDraft() async throws {
        let acc = try TestAccount.local("r4@example.com")
        let mail = acc.mail()
        let subject = acc.tagged("Draft autosave")
        var msg = OutgoingMessage(from: acc.address, to: [acc.address], subject: subject, text: "one")
        let first = try await mail.saveDraft(msg, replacing: nil)
        XCTAssertNotNil(first)
        msg.text = "two"
        let second = try await mail.saveDraft(msg, replacing: first)
        XCTAssertNotNil(second)
        let drafts = try await mail.folderPath(.drafts)
        let copies = try await mail.messages(in: drafts, page: 0).messages.filter { $0.subject == subject }
        XCTAssertEqual(copies.map(\.uid), [second].compactMap { $0 }, "one draft after two autosaves")
        await acc.cleanUp(mail)
        await mail.disconnect()
    }
}

final class TrashUndoIntegrationTests: XCTestCase {
    /// Delete moves one message to the Trash; undo moves it back to its folder; the other message is untouched.
    func testRestoreFromTrash() async throws {
        let acc = try TestAccount.local("r9@example.com")
        let mail = acc.mail()
        let imap = try await acc.imap()
        let keep = OutgoingMessage(from: acc.address, to: [acc.address], subject: acc.tagged("keep"), text: "stays")
        let gone = OutgoingMessage(from: acc.address, to: [acc.address], subject: acc.tagged("undo me"), text: "comes back")
        _ = try await imap.append(folder: "INBOX", message: keep.render())
        _ = try await imap.append(folder: "INBOX", message: gone.render())
        await imap.logout()

        let inbox = try await mail.messages(in: "INBOX", page: 0).messages
        let target = try XCTUnwrap(inbox.first { $0.subject == gone.subject })
        try await mail.delete([target])
        var now = try await mail.messages(in: "INBOX", page: 0).messages
        XCTAssertFalse(now.contains { $0.subject == gone.subject })
        XCTAssertTrue(now.contains { $0.subject == keep.subject })

        let restored = try await mail.restoreFromTrash([target])
        XCTAssertEqual(restored, 1)
        now = try await mail.messages(in: "INBOX", page: 0).messages
        XCTAssertTrue(now.contains { $0.subject == gone.subject }, "back in the Inbox")
        let trash = try await mail.folderPath(.trash)
        let inTrash = try await mail.messages(in: trash, page: 0).messages
        XCTAssertFalse(inTrash.contains { $0.subject == gone.subject }, "no copy left in the Trash")
        await acc.cleanUp(mail)
        await mail.disconnect()
    }
}

final class UnreadFilterIntegrationTests: XCTestCase {
    func testUnreadReturnsOnlyUnseen() async throws {
        let acc = try TestAccount.local("r9@example.com")
        let mail = acc.mail()
        let imap = try await acc.imap()
        let a = OutgoingMessage(from: acc.address, to: [acc.address], subject: acc.tagged("unread one"), text: "x")
        let b = OutgoingMessage(from: acc.address, to: [acc.address], subject: acc.tagged("read one"), text: "y")
        _ = try await imap.append(folder: "INBOX", message: a.render())
        _ = try await imap.append(folder: "INBOX", message: b.render(), flags: ["\\Seen"])
        await imap.logout()
        let unread = try await mail.unread(in: "INBOX").filter { $0.subject.contains(acc.token) }
        XCTAssertEqual(unread.map(\.subject), [a.subject])
        await acc.cleanUp(mail)
        await mail.disconnect()
    }
}

final class PhraseSearchIntegrationTests: XCTestCase {
    func testQuotedPhraseOnTheServer() async throws {
        let acc = try TestAccount.local("r9@example.com")
        let mail = acc.mail()
        let imap = try await acc.imap()
        let inOrder = OutgoingMessage(from: acc.address, to: [acc.address], subject: acc.tagged("one"), text: "We offer private CLOUD AI for SMEs.")
        let reversed = OutgoingMessage(from: acc.address, to: [acc.address], subject: acc.tagged("two"), text: "AI in the cloud, not the other way.")
        _ = try await imap.append(folder: "INBOX", message: inOrder.render())
        _ = try await imap.append(folder: "INBOX", message: reversed.render())
        await imap.logout()
        let phrase = try await mail.search(in: "INBOX", text: "\"cloud ai\"").filter { $0.subject.contains(acc.token) }
        XCTAssertEqual(phrase.map(\.subject), [inOrder.subject], "the phrase, any case")
        let words = try await mail.search(in: "INBOX", text: "cloud ai").filter { $0.subject.contains(acc.token) }
        XCTAssertEqual(Set(words.map(\.subject)), [inOrder.subject, reversed.subject], "loose words: both")
        await acc.cleanUp(mail)
        await mail.disconnect()
    }
}

final class DiscardDraftIntegrationTests: XCTestCase {
    func testDeleteDraftRemovesAllCopies() async throws {
        let acc = try TestAccount.local("r4@example.com")
        let mail = acc.mail()
        let msg = OutgoingMessage(from: acc.address, to: [acc.address], subject: acc.tagged("discard me"), text: "x")
        let imap = try await acc.imap()
        let drafts = try await mail.folderPath(.drafts)
        _ = try await imap.append(folder: drafts, message: msg.render(), flags: ["\\Draft"]) // a stray autosave copy
        await imap.logout()
        let uid = try await mail.saveDraft(msg, replacing: nil)
        try await mail.deleteDraft(messageID: msg.messageID, uid: uid)
        let left = try await mail.messages(in: drafts, page: 0).messages.filter { $0.subject == msg.subject }
        XCTAssertTrue(left.isEmpty, "every copy with that Message-ID is gone")
        await acc.cleanUp(mail)
        await mail.disconnect()
    }
}
