import XCTest
@testable import SlyyMailKit

/// CR13 (one Message-ID normalizer), CR14 (UIDVALIDITY and the cache), CR21 (one SEARCH for restore), CR22 (one SMTP path).
final class MailCoreCRIETests: TransportTestCase {
    let account = AccountSettings.test("r6@example.com")

    final class SMTPLog: @unchecked Sendable { var lines: [String] = []; var failRcpt = false }

    func smtpServer(_ log: SMTPLog) -> ScriptedServer {
        .smtp(rcpt: { log.failRcpt ? "550 no such user" : "250 ok" }, log: { log.lines.append($0) })
    }

    func use(_ store: FakeIMAPStore, smtp log: SMTPLog = SMTPLog()) {
        Transport.factory = { [self] ep in ep.host == "smtp.test" ? smtpServer(log) : store.server() }
    }

    // MARK: CR13

    func testMessageIDsParsedTheSameWayEverywhere() {
        let raw = "Message-ID:  <M1@Example.com> \r\nIn-Reply-To: <p@x> (Anna's mail)\r\nReferences: <a@x>,<b@y>\r\n\t<c@z>\r\nSubject: x\r\n\r\nbody"
        let p = ParsedMessage(data: Data(raw.utf8))
        XCTAssertEqual(p.messageID, "<M1@Example.com>")
        XCTAssertEqual(p.inReplyTo, "<p@x>", "comments after the id are not part of it")
        XCTAssertEqual(p.references, ["<a@x>", "<b@y>", "<c@z>"], "comma-separated ids are split, not passed on to outgoing References")

        let literal = "Message-ID:  <M1@Example.com> \r\nIn-Reply-To: <p@x> (Anna's mail)\r\nReferences: <a@x>,<b@y>\r\n\t<c@z>\r\n\r\n"
        let line: [IMAPValue] = [.atom("1"), .atom("FETCH"), .list([.atom("UID"), .atom("7"), .atom("BODY[HEADER.FIELDS (MESSAGE-ID)]"), .string(Data(literal.utf8))])]
        let s = IMAPClient.summary(from: line, folder: "INBOX")
        XCTAssertEqual(s?.messageID, p.messageID)
        XCTAssertEqual(s?.inReplyTo, p.inReplyTo)
        XCTAssertEqual(s?.references, p.references)
        XCTAssertEqual(s?.threadKey, "<m1@example.com>")
    }

    func summary(_ uid: UInt32, id: String?, inReplyTo: String? = nil, date: TimeInterval) -> MessageSummary {
        MessageSummary(uid: uid, folder: "INBOX", date: Date(timeIntervalSince1970: date), subject: "Plan", messageID: id,
                       inReplyTo: inReplyTo)
    }

    func testComparisonsIgnoreCaseAndWhitespace() {
        // An old cached summary kept the raw header (" <A@x> "); the server's copy has "<a@x>".
        let hits = [summary(1, id: " <A@x> ", date: 1), summary(2, id: "<a@x>", date: 2)]
        XCTAssertEqual(SearchResults(query: "plan", hits: hits).all.count, 1, "one message, listed once")
        // The reply's clock is behind, but it answers <A@x>: it sorts after the original.
        let original = summary(1, id: "<A@x>", date: 100)
        let thread = MessageThreads.group([summary(2, id: "<r@x>", inReplyTo: "<a@x>", date: 50), original])
        XCTAssertEqual(thread.count, 1)
        XCTAssertEqual(thread.first?.messages.map(\.uid), [1, 2])
    }

    // MARK: CR14

    func testCacheDroppedWhenUIDValidityChanges() async throws {
        let cache = tempCache()
        let (store, mail) = FakeIMAPStore.service(uidplus: true, account, cache: cache)
        store.folders["INBOX"] = [.init(uid: 1, messageID: "<old@x>", subject: "old")]
        store.nextUID = 2

        let before = try await mail.messages(in: "INBOX", page: 0).messages
        let first = try await mail.message(XCTUnwrap(before.first), markSeen: false)
        XCTAssertEqual(first.subject, "old")
        XCTAssertNotNil(cache.body(uid: 1, folder: "INBOX", account: account.id))

        // The server recreated the mailbox: UID 1 is now another message.
        store.uidValidity = 2
        store.folders["INBOX"] = [.init(uid: 1, messageID: "<new@x>", subject: "new")]
        let after = try await mail.messages(in: "INBOX", page: 0).messages
        XCTAssertEqual(after.map(\.subject), ["new"])
        let second = try await mail.message(XCTUnwrap(after.first), markSeen: false)
        XCTAssertEqual(second.subject, "new", "the cached body of the old UID 1 is not shown")
        XCTAssertEqual(cache.summaries(folder: "INBOX", account: account.id).map(\.subject), ["new"])
        await mail.disconnect()
    }

    /// BUG-0001: a folder opened again shows its stored list first, and mail read since was unread in it until the fetch ended.
    func testStoredListFollowsFlagChanges() async throws {
        let cache = tempCache()
        let (store, mail) = FakeIMAPStore.service(uidplus: true, account, cache: cache)
        store.folders["INBOX"] = [.init(uid: 1, messageID: "<a@x>"), .init(uid: 2, messageID: "<b@x>")]
        let list = try await mail.messages(in: "INBOX", page: 0).messages
        func read() -> [UInt32] { cache.summaries(folder: "INBOX", account: account.id).filter(\.isSeen).map(\.uid) }
        try await mail.setFlag("\\Seen", on: true, for: list.filter { $0.uid == 2 })
        XCTAssertEqual(read(), [2])
        try await mail.setFlag("\\Seen", on: false, for: list)
        XCTAssertEqual(read(), [])
        await mail.disconnect()
    }

    /// BUG-0001: a list asked for before a flag was changed here must not undo it; one asked for afterwards is the newer state.
    func testListAskedForBeforeAFlagChangeDoesNotUndoIt() {
        let list = [summary(1, id: "<a@x>", date: 1), summary(2, id: "<b@x>", date: 2)]
        var own = OwnFlagChanges()
        own.add("\\Seen", on: true, ids: [list[0].id], at: Date(timeIntervalSince1970: 100))
        func read(asked: Double) -> [Bool] { own.applied(to: list, since: Date(timeIntervalSince1970: asked)).map(\.isSeen) }
        XCTAssertEqual(read(asked: 99), [true, false], "only the changed message")
        XCTAssertEqual(read(asked: 101), [false, false], "another device's later change counts")
        own.add("\\Seen", on: false, ids: [list[0].id], at: Date(timeIntervalSince1970: 102))
        XCTAssertEqual(read(asked: 99), [false, false], "the last change counts")
    }

    /// BUG-0001: mail of two folders marked read; a list fetched after the first folder's STORE showed the second one's mail unread again.
    func testNoListIsFetchedBetweenTheFlagsOfTwoFolders() async throws {
        let (store, mail) = FakeIMAPStore.service(uidplus: true, account)
        for f in ["INBOX", "Sent"] { store.folders[f] = [.init(uid: 1, messageID: "<\(f)@x>")] }
        let list = ["INBOX", "Sent"].map { MessageSummary(uid: 1, folder: $0, date: Date(), subject: "") }
        let held = Locked<[String]?>(nil), answer = store.server().handler
        let server = ScriptedServer(greeting: "* OK ready") { line in
            let reply = answer(line)
            guard held.value == nil, line.contains("UID STORE") else { return reply }
            held.value = reply
            return []
        }
        Transport.factory = { _ in server }
        let marked = Task { try await mail.setFlag("\\Seen", on: true, for: list) }
        try await waitUntil("the first STORE") { held.value != nil }
        let fetched = Task { try await mail.messages(in: "INBOX", page: 0).messages }
        try await Task.sleep(nanoseconds: 50_000_000) // the fetch waits for the connection
        server.push(held.value ?? [])
        try await marked.value
        _ = try await fetched.value
        XCTAssertEqual(store.log.filter { $0.contains("STORE") || $0.contains("FETCH") }.map { $0.contains("STORE") }, [true, true, false],
                       "both folders' flags, then the list")
        await mail.disconnect()
    }

    func testCacheValidateKeepsSameValidity() {
        let cache = tempCache()
        let id = UUID()
        cache.validate(uidValidity: 5, folder: "INBOX", account: id)
        cache.storeBody(Data("x".utf8), uid: 3, folder: "INBOX", account: id)
        cache.validate(uidValidity: 5, folder: "INBOX", account: id)
        cache.validate(uidValidity: 0, folder: "INBOX", account: id)
        XCTAssertNotNil(cache.body(uid: 3, folder: "INBOX", account: id))
        cache.validate(uidValidity: 6, folder: "INBOX", account: id)
        XCTAssertNil(cache.body(uid: 3, folder: "INBOX", account: id))
    }

    // MARK: CR21

    func testRestoreFromTrashSearchesOnce() async throws {
        let (store, mail) = FakeIMAPStore.service(uidplus: true, account)
        store.folders["Trash"] = [.init(uid: 10, messageID: "<a@x>", subject: "a"), .init(uid: 11, messageID: "<b@x>", subject: "b"),
                                  .init(uid: 12, messageID: "<a@x>", subject: "a"), .init(uid: 13, messageID: "<c@x>", subject: "c")]
        store.nextUID = 20
        let restored = try await mail.restoreFromTrash([summary(1, id: "<a@x>", date: 1), summary(2, id: "<B@x>", date: 2), summary(3, id: nil, date: 3)])
        XCTAssertEqual(restored, 2)
        XCTAssertEqual(store.log.filter { $0.contains("SEARCH") }.count, 1, "one SEARCH for all Message-IDs")
        XCTAssertEqual(Set(store.folders["Trash"]!.map(\.uid)), [10, 13], "the newest copy of <a@x> and <b@x> came back")
        XCTAssertEqual(Set(store.folders["INBOX"]!.map(\.subject)), ["a", "b"])
        await mail.disconnect()
    }

    // MARK: CR22

    func testVerifyGreetsWithTheAccountDomain() async throws {
        let log = SMTPLog()
        use(FakeIMAPStore(uidplus: true), smtp: log)
        try await MailService.verify(account, password: "secret")
        XCTAssertEqual(log.lines.first { $0.hasPrefix("EHLO") }, "EHLO example.com")
    }

    func testCalendarMailQuitsBeforeReturning() async throws {
        let log = SMTPLog()
        use(FakeIMAPStore(uidplus: true), smtp: log)
        let mail = MailService(account: account, password: "secret")
        try await mail.sendCalendarMail(to: [EmailAddress(address: "x@example.com")], subject: "Invite", text: "hi", method: "REQUEST", ics: "BEGIN:VCALENDAR\r\nEND:VCALENDAR")
        XCTAssertEqual(log.lines.last, "QUIT")
        XCTAssertEqual(log.lines.first { $0.hasPrefix("EHLO") }, "EHLO example.com")
        log.lines = []
        log.failRcpt = true
        await assertThrows("RCPT refused") {
            try await mail.sendCalendarMail(to: [EmailAddress(address: "x@example.com")], subject: "Invite", text: "hi", method: "REQUEST", ics: "")
        }
        XCTAssertEqual(log.lines.last, "QUIT", "a failed send still quits, awaited")
    }

    /// A server refusing the From address at RCPT (Postfix: "Sender address rejected") blames the sender, not the recipient.
    func testSenderRejectedAtRCPT() async throws {
        for (reply, sender) in [("553 5.7.1 <info@x.com>: Sender address rejected: not owned by user c@y.de", true), ("550 5.1.1 no such user", false)] {
            Transport.factory = { _ in ScriptedServer.smtp(rcpt: { reply }) }
            let smtp = SMTPClient(endpoint: ServerEndpoint(host: "smtp.test", port: 25, security: .plain))
            try await smtp.connect(user: "c@y.de", password: "pw")
            let e = await assertThrows { try await smtp.send(from: "info@x.com", recipients: ["a@b.com"], data: Data("x".utf8)) } as? SMTPError
            let text = String(reply.dropFirst(4)) // without the code
            XCTAssertEqual(e, sender ? .senderRejected("info@x.com", text) : .recipientRejected("a@b.com", text))
        }
    }

    /// CRIE-CG-004: a UID outside 1 … UInt32.max is rejected (the line is skipped), never trapped on.
    func testMalformedFetchUIDIsRejected() {
        func line(_ uid: String) -> [IMAPValue] { [.atom("1"), .atom("FETCH"), .list([.atom("UID"), .atom(uid), .atom("FLAGS"), .list([])])] }
        for bad in ["0", "4294967296", "-3"] { XCTAssertNil(IMAPClient.summary(from: line(bad), folder: "INBOX"), bad) }
        XCTAssertEqual(IMAPClient.summary(from: line("4294967295"), folder: "INBOX")?.uid, UInt32.max)
        XCTAssertEqual(IMAPClient.summary(from: line("1"), folder: "INBOX")?.uid, 1)
    }
}
