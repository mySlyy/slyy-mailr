import XCTest
@testable import SlyyMailKit

/// Settings export/import (#200): the file format, the merge with the accounts on this device, the connection checklist's classification.
final class SettingsTransferTests: XCTestCase {
    func account(_ email: String, host: String = "mail.example.com", label: String? = nil, color: String? = nil, caldav: String = "") -> AccountSettings {
        var a = AccountSettings(email: email, displayName: "Anna", imap: ServerEndpoint(host: host, port: 993, security: .tls),
                                smtp: ServerEndpoint(host: host, port: 587, security: .startTLS), caldavURL: caldav)
        a.label = label
        a.colorHex = color
        a.aliases = [SenderIdentity(name: "Info", email: "info@" + (email.split(separator: "@").last.map(String.init) ?? ""), signature: "Info sig")]
        a.signature = "-- Anna"
        return a
    }

    func sample() -> SettingsTransfer {
        let work = account("anna@slyy.ai", label: "Work", color: "#2B3BFF", caldav: "https://dav.slyy.ai/")
        let home = account("anna@posteo.de", host: "posteo.de")
        let payload = SettingsTransfer.Payload(
            accounts: [work, home], defaultAccount: home.id,
            preferences: .init(threaded: false, bodyZoom: 1.15, blueReplies: true, replyColor: "#112233", autoSave: true,
                               sendDelay: 20, notifyNewMail: false, hiddenCalendarAccounts: [home.id],
                               signatureColor: "#1F5F6B"),
            local: .init(imageSenders: ["news@shop.de"], notJunkSenders: ["boss@firma.de"],
                         recentRecipients: [EmailAddress(name: "Bob", address: "bob@example.com")]),
            secrets: .init(passwords: [work.id.uuidString: "pw1", home.id.uuidString: "pw2"]),
            signatures: [Signature(id: "s1", name: "Work", text: "Anna")],
            signatureRules: [SignatureRule(recipient: "@x.de", signatureID: "s1")])
        return SettingsTransfer(payload: payload, appVersion: "0.12.18 (900)", platform: "macOS",
                                exportedAt: Date(timeIntervalSince1970: 1_796_000_000))
    }

    // MARK: File format

    func testRoundTripKeepsEverything() throws {
        let t = sample()
        let data = try t.encoded()
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains("\"format\" : \"slyy-mailr-settings\""))
        XCTAssertTrue(text.contains("\"version\" : 1"))
        XCTAssertTrue(text.contains("\"exportedAt\" : \"20"), "ISO 8601 date")
        let back = try SettingsTransfer.decode(data)
        XCTAssertEqual(back, t)
        XCTAssertEqual(back.payload.accounts.map(\.email), ["anna@slyy.ai", "anna@posteo.de"], "list order kept")
        XCTAssertEqual(back.payload.accounts[0].aliases?.first?.signature, "Info sig", "aliases with their signature travel")
        XCTAssertEqual(back.payload.signatureRules?.first?.signatureID, back.payload.signatures?.first?.id,
                       "the library and its rules")
        XCTAssertEqual(back.password(for: t.payload.accounts[1].id), "pw2")
        XCTAssertTrue(back.containsPasswords)
        XCTAssertEqual(back.payload.preferences.skippedKeys, 0)
    }

    func testUnknownKeysAreIgnoredAndNewPreferencesCounted() throws {
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: sample().encoded()) as? [String: Any])
        json["futureTopLevel"] = ["x": 1]
        var payload = try XCTUnwrap(json["payload"] as? [String: Any])
        payload["futurePart"] = true
        var prefs = try XCTUnwrap(payload["preferences"] as? [String: Any])
        prefs["swipeActions"] = "archive"
        prefs["fontFamily"] = "Hanken"
        prefs["sendDelay"] = "soon" // wrong type: skipped, not fatal
        payload["preferences"] = prefs
        var accounts = try XCTUnwrap(payload["accounts"] as? [[String: Any]])
        accounts[0]["futureAccountField"] = 42
        payload["accounts"] = accounts
        json["payload"] = payload
        let t = try SettingsTransfer.decode(JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(t.payload.accounts.count, 2)
        XCTAssertEqual(t.payload.preferences.skippedKeys, 2)
        XCTAssertNil(t.payload.preferences.sendDelay)
        XCTAssertEqual(t.payload.preferences.threaded, false)
    }

    func testNewerVersionForeignAndBrokenFilesAreRefused() throws {
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: sample().encoded()) as? [String: Any])
        json["version"] = 2
        XCTAssertThrowsError(try SettingsTransfer.decode(JSONSerialization.data(withJSONObject: json))) {
            XCTAssertEqual($0 as? SettingsTransfer.FileError, .newerVersion(2))
            XCTAssertEqual(($0 as? LocalizedError)?.errorDescription, "This file is from a newer Slyy Mailr. Update Mailr, then open it again.")
        }
        XCTAssertThrowsError(try SettingsTransfer.decode(Data("hello".utf8))) {
            XCTAssertEqual($0 as? SettingsTransfer.FileError, .notSettingsFile)
        }
        XCTAssertThrowsError(try SettingsTransfer.decode(Data(#"{"format":"other","version":1}"#.utf8))) {
            XCTAssertEqual($0 as? SettingsTransfer.FileError, .notSettingsFile)
        }
        XCTAssertThrowsError(try SettingsTransfer.decode(Data(#"{"format":"slyy-mailr-settings","version":1}"#.utf8))) {
            XCTAssertEqual($0 as? SettingsTransfer.FileError, .damaged("payload"))
        }
        json["version"] = 1
        var payload = try XCTUnwrap(json["payload"] as? [String: Any])
        payload["accounts"] = [["email": "x@y.z"]]
        json["payload"] = payload
        XCTAssertThrowsError(try SettingsTransfer.decode(JSONSerialization.data(withJSONObject: json))) {
            guard case .damaged = $0 as? SettingsTransfer.FileError else { return XCTFail("\($0)") }
        }
        XCTAssertThrowsError(try SettingsTransfer.decode(Data(count: SettingsTransfer.maxSize + 1))) {
            XCTAssertEqual($0 as? SettingsTransfer.FileError, .tooLarge(SettingsTransfer.maxSize + 1))
        }
    }

    func testMinimalFileOfTheSameVersionLoads() throws {
        let data = Data(#"{"format":"slyy-mailr-settings","version":1,"exportedAt":"2026-12-01T10:15:00Z","appVersion":"0.12.18","payload":{"accounts":[],"preferences":{},"local":{}}}"#.utf8)
        let t = try SettingsTransfer.decode(data)
        XCTAssertTrue(t.payload.accounts.isEmpty)
        XCTAssertTrue(t.payload.preferences.isEmpty)
        XCTAssertTrue(t.payload.local.isEmpty)
        XCTAssertFalse(t.containsPasswords)
        XCTAssertNil(t.platform)
        XCTAssertEqual(SettingsTransfer.migrate(["version": 1], from: 1)["version"] as? Int, 1)
    }

    // MARK: Merge

    func testEmptyDeviceTakesTheFilesOrderDefaultAndColours() {
        let t = sample()
        let r = SettingsMerge.merge(t.payload.accounts, into: [], fileDefault: t.payload.defaultAccount)
        XCTAssertEqual(r.accounts.map(\.id), t.payload.accounts.map(\.id), "ids kept on a device without them")
        XCTAssertEqual(r.added, r.accounts.map(\.id))
        XCTAssertEqual(r.imported, r.added)
        XCTAssertEqual(r.active, t.payload.defaultAccount, "opens on the account shown on the other device")
        XCTAssertEqual(r.accounts[0].colorHex, "#2B3BFF")
        XCTAssertEqual(r.accounts[1].colorHex, AccountList.palette[1], "the palette colour it showed there, by its place")
        XCTAssertEqual(SettingsMerge.remap(t.payload.preferences.hiddenCalendarAccounts ?? [], with: r.idMap), [t.payload.accounts[1].id])
    }

    func testSameAddressKeepsMineByDefaultOrReplacesUnderTheLocalID() {
        let t = sample()
        var mine = account("ANNA@slyy.ai", host: "old.slyy.ai", label: "Mine")
        mine.colorHex = "#8E44AD"
        let other = account("r1@example.com")
        let existing = [other, mine]
        let fileWork = t.payload.accounts[0], fileHome = t.payload.accounts[1]

        XCTAssertEqual(SettingsMerge.match(fileWork, in: existing)?.id, mine.id, "matched case-insensitively by address")
        XCTAssertTrue(SettingsMerge.serversDiffer(fileWork, mine))

        let keep = SettingsMerge.merge(t.payload.accounts, into: existing, currentActive: other.id)
        XCTAssertEqual(keep.kept, [mine.id])
        XCTAssertEqual(keep.accounts.map(\.id), [other.id, mine.id, fileHome.id], "new accounts go to the end")
        XCTAssertEqual(keep.accounts[1], mine, "kept untouched")
        XCTAssertEqual(keep.imported, [fileHome.id])
        XCTAssertNil(keep.idMap[fileWork.id], "a kept account gets nothing from the file")
        XCTAssertEqual(keep.active, other.id, "the shown account stays")

        let replace = SettingsMerge.merge(t.payload.accounts, into: existing, choices: [fileWork.id: .replace, fileHome.id: .skip], currentActive: other.id)
        XCTAssertEqual(replace.accounts.map(\.id), [other.id, mine.id], "replaced in place, unticked account not imported")
        XCTAssertEqual(replace.accounts[1].imap.host, "mail.example.com", "the imported servers")
        XCTAssertEqual(replace.accounts[1].label, "Work")
        XCTAssertEqual(replace.replaced, [mine.id])
        XCTAssertEqual(replace.idMap[fileWork.id], mine.id, "the file's password goes to the local id")
        XCTAssertTrue(replace.added.isEmpty)
    }

    func testClashingIDGetsANewOneAndDuplicatesInTheFileMeetOnce() {
        let t = sample()
        var clash = account("someone@else.de")
        clash.id = t.payload.accounts[1].id
        let r = SettingsMerge.merge(t.payload.accounts, into: [clash], currentActive: clash.id)
        XCTAssertEqual(r.accounts.count, 3)
        let newID = r.idMap[t.payload.accounts[1].id]
        XCTAssertNotNil(newID)
        XCTAssertNotEqual(newID, clash.id, "never two accounts with one id")
        XCTAssertEqual(r.accounts.last?.id, newID)

        var twice = t.payload.accounts[0]
        twice.id = UUID()
        let d = SettingsMerge.merge([t.payload.accounts[0], twice], into: [], choices: [twice.id: .replace])
        XCTAssertEqual(d.accounts.count, 1, "never two accounts with one address")
        XCTAssertEqual(d.added, [t.payload.accounts[0].id])
        XCTAssertTrue(d.replaced.isEmpty && d.kept.isEmpty)
    }

    // MARK: Connection checklist

    func probes(imap: Set<String> = ["IMAP4REV1", "IDLE"], imapError: Error? = nil, smtpError: Error? = nil,
                calendars: Int = 3, calError: Error? = nil, books: Int = 1, bookError: Error? = nil, delay: UInt64 = 0) -> AccountCheck.Probes {
        AccountCheck.Probes(
            imap: { _, _ in
                if delay > 0 { try await Task.sleep(nanoseconds: delay) }
                if let imapError { throw imapError }
                return imap
            },
            smtp: { _, _ in if let smtpError { throw smtpError } },
            calendars: { _, _, _ in if let calError { throw calError }; return calendars },
            addressBooks: { _, _, _ in if let bookError { throw bookError }; return books })
    }

    func statuses(_ rows: [AccountCheck.Result]) -> [AccountCheck.Status] { rows.map(\.status) }

    func testChecklistClassification() async {
        let dav = account("anna@slyy.ai", caldav: "https://dav.slyy.ai/")
        let allGreen = await AccountCheck.run(dav, password: "pw", probes: probes())
        XCTAssertEqual(allGreen.map(\.kind), [.incoming, .outgoing, .calendar, .contacts])
        XCTAssertEqual(statuses(allGreen), [.ok, .ok, .ok, .ok])
        XCTAssertEqual(allGreen[2].summary, "3 calendars found")
        XCTAssertEqual(allGreen[0].host, "mail.example.com")
        XCTAssertEqual(allGreen[2].host, "dav.slyy.ai")

        let noIdle = await AccountCheck.run(dav, password: "pw", probes: probes(imap: ["IMAP4REV1"], calendars: 0))
        XCTAssertEqual(statuses(noIdle), [.warning, .ok, .warning, .ok], "no IDLE and no calendars: amber, not red")

        let refused = await AccountCheck.run(dav, password: "pw", probes: probes(
            imapError: IMAPError.authenticationFailed("bad"),
            smtpError: SMTPError.unexpectedReply(command: "AUTH PLAIN", code: 535, text: "no"),
            calError: CalDAVError.http(401, "x"), bookError: CardDAVError.http(401, "x")))
        XCTAssertEqual(statuses(refused), [.failed, .failed, .failed, .failed])
        XCTAssertTrue(refused.allSatisfy { AccountCheck.isAuthFailure($0.error!) })

        let noCardDAV = await AccountCheck.run(dav, password: "pw", probes: probes(bookError: CardDAVError.discoveryFailed("none")))
        XCTAssertEqual(noCardDAV[3].status, .warning, "a calendar server without address books is not broken")

        let noDAV = await AccountCheck.run(account("anna@gmail.com"), password: "pw", probes: probes())
        XCTAssertEqual(statuses(noDAV), [.ok, .ok, .notSetUp, .notSetUp], "no calendar server: grey")

        let noPassword = await AccountCheck.run(dav, password: nil, probes: probes(imapError: TransportError.closed))
        XCTAssertEqual(statuses(noPassword), [.failed, .failed, .failed, .failed])
        XCTAssertTrue(noPassword[0].error as? AccountCheck.Problem == .noPassword, "nothing is sent without a password")
    }

    func testSlowServerTimesOutAndAccountsRunTogether() async {
        let a = account("a@slyy.ai"), b = account("b@slyy.ai")
        let start = Date()
        let rows = await AccountCheck.runAll([(a, "pw"), (b, "pw")], timeout: 0.2, probes: probes(delay: 5_000_000_000))
        XCTAssertLessThan(Date().timeIntervalSince(start), 2, "the deadline holds, both accounts at once")
        XCTAssertEqual(Set(rows.keys), [a.id, b.id])
        for id in [a.id, b.id] {
            let r = rows[id]![0]
            XCTAssertEqual(r.status, .failed)
            XCTAssertEqual(r.error as? TransportError, .timeout)
            XCTAssertEqual(rows[id]![1].status, .ok, "the other checks are not held up")
        }
    }

    /// The live probes with scripted servers: IMAP without IDLE is amber; SMTP refusing AUTH is red; no mail is sent.
    func testLiveProbesAgainstScriptedServers() async {
        defer { Transport.factory = nil }
        var a = account("anna@example.com")
        a.imap = ServerEndpoint(host: "imap.test", port: 143, security: .plain)
        a.smtp = ServerEndpoint(host: "smtp.test", port: 25, security: .plain)
        let imap = ScriptedServer(greeting: "* OK ready") { line in
            guard case let (tag, cmd, _)? = imapCommand(line) else { return [] }
            return imapOK(tag, cmd, caps: "IMAP4rev1 LITERAL+")
        }
        let smtp = ScriptedServer(greeting: "220 smtp.test ready") { line in
            if line.hasPrefix("EHLO") { return ["250-smtp.test", "250 AUTH PLAIN LOGIN"] }
            if line.hasPrefix("AUTH") { return ["535 5.7.8 Authentication failed"] }
            if line == "QUIT" { return ["221 bye"] }
            return ["250 OK"]
        }
        Transport.factory = { ep in ep.host == "imap.test" ? imap : smtp }
        let rows = await AccountCheck.run(a, password: "pw")
        XCTAssertEqual(rows[0].status, .warning, "signed in, but no IDLE")
        XCTAssertTrue(imap.received.contains { $0.contains("LOGIN") })
        XCTAssertEqual(rows[1].status, .failed)
        XCTAssertTrue(AccountCheck.isAuthFailure(rows[1].error!))
        XCTAssertFalse(smtp.received.contains { $0.hasPrefix("MAIL FROM") || $0.hasPrefix("DATA") }, "nothing is sent")
        XCTAssertEqual(rows[2].status, .notSetUp)
    }
}
