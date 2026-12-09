import XCTest
@testable import SlyyMailKit

final class ThreadTests: XCTestCase {
    func summary(_ uid: UInt32, _ subject: String, id: String?, inReplyTo: String? = nil, refs: [String]? = nil, minutes: Double, from: String = "a@x.de", seen: Bool = true) -> MessageSummary {
        MessageSummary(uid: uid, folder: "INBOX", flags: seen ? ["\\Seen"] : [], date: Date(timeIntervalSince1970: minutes * 60), size: 1,
                       from: [EmailAddress(address: from)], subject: subject, messageID: id, inReplyTo: inReplyTo, references: refs)
    }

    /// Inbox has only Ashant's latest; my two replies are in Sent: still a conversation of 3, but no Sent-only conversations.
    func testInboxConversationIncludesMyRepliesFromSent() {
        func sent(_ uid: UInt32, _ subject: String, id: String, inReplyTo: String?, refs: [String], minutes: Double) -> MessageSummary {
            var m = summary(uid, subject, id: id, inReplyTo: inReplyTo, refs: refs, minutes: minutes, from: "ach@slyy.ai")
            m.folder = "Sent"
            return m
        }
        let inbox = [
            summary(10, "Re: Deployed: PR #471", id: "<3@x>", inReplyTo: "<2@x>", refs: ["<1@x>", "<2@x>"], minutes: 30, from: "ach@slyy.ai", seen: false),
            summary(11, "Slyy.AI Introduction", id: "<r1@x>", minutes: 5, from: "robbie@x.de"),
        ]
        let sentBox = [
            sent(1, "Deployed: PR #471", id: "<1@x>", inReplyTo: nil, refs: [], minutes: 10),
            sent(2, "Re: Deployed: PR #471", id: "<2@x>", inReplyTo: "<1@x>", refs: ["<1@x>"], minutes: 20),
            sent(3, "Unrelated", id: "<u@x>", inReplyTo: nil, refs: [], minutes: 25),
            // A Bcc copy that is in the inbox too: shown once.
            sent(4, "Re: Deployed: PR #471", id: "<3@x>", inReplyTo: "<2@x>", refs: ["<1@x>", "<2@x>"], minutes: 30),
        ]
        let threads = MessageThreads.group(inbox, companions: sentBox)
        XCTAssertEqual(threads.count, 2, "the Sent-only conversation stays out")
        let pr = threads.first { $0.subject == "Deployed: PR #471" }
        XCTAssertEqual(pr?.count, 3)
        XCTAssertEqual(pr?.messages.map(\.uid), [1, 2, 10])
        XCTAssertEqual(pr?.messages.filter { $0.folder == "INBOX" }.count, 1)
        XCTAssertEqual(MessageThreads.group(inbox, companions: []).count, 2)
    }

    /// The list and the reader group by one rule: my two replies minutes apart (one without threading headers, joined by subject, then
    /// answered), my last reply in Sent and as a Bcc copy in the Inbox: six mails in both; the lookup alone (header search) reaches four.
    func testListAndReaderShowTheSameConversation() {
        func mail(_ uid: UInt32, _ folder: String, id: String, refs: [String] = [], minutes: Double) -> MessageSummary {
            var m = summary(uid, uid == 1 ? "Odoo" : "Re: Odoo", id: id, inReplyTo: refs.last, refs: refs.isEmpty ? nil : refs, minutes: minutes)
            m.folder = folder
            return m
        }
        let inbox = [mail(1, "INBOX", id: "<n1@x>", minutes: 660), mail(2, "INBOX", id: "<n2@x>", refs: ["<n1@x>", "<m1@x>"], minutes: 986),
                     mail(9, "INBOX", id: "<m3@x>", refs: ["<n1@x>", "<n2@x>"], minutes: 1296)]
        let sent = [mail(4, "Sent", id: "<m1@x>", refs: ["<n1@x>"], minutes: 732), mail(5, "Sent", id: "<m2@x>", minutes: 746),
                    mail(7, "Sent", id: "<r2@x>", refs: ["<m2@x>"], minutes: 800), mail(6, "Sent", id: "<m3@x>", refs: ["<n1@x>", "<n2@x>"], minutes: 1296)]
        let row = MessageThreads.group(inbox, companions: sent).map { $0.messages.map(\.id) }
        XCTAssertEqual(row, [["INBOX#1", "Sent#4", "Sent#5", "Sent#7", "INBOX#2", "INBOX#9"]])
        let lookup = inbox + [sent[0], sent[3]], listed = inbox + sent
        for s in listed { XCTAssertEqual(MessageThreads.conversation(of: s, among: listed + lookup).map(\.id), row[0]) }
        XCTAssertEqual(MessageThreads.conversation(of: sent[3], among: lookup).count, 4)
        XCTAssertEqual(MessageThreads.conversation(of: summary(7, "Other", id: "<o@x>", minutes: 1), among: listed).count, 1)
    }

    func testIDsAndBaseSubject() {
        XCTAssertEqual(MessageThreads.ids(in: "<a@x>  <b@y>\r\n <c@z>"), ["<a@x>", "<b@y>", "<c@z>"])
        XCTAssertEqual(MessageThreads.baseSubject("Re: AW: Fwd: Angebot"), "Angebot")
        XCTAssertEqual(MessageThreads.baseSubject("RE[2]: Planung"), "Planung")
        XCTAssertEqual(MessageThreads.baseSubject("WG: Lieferavis"), "Lieferavis")
        XCTAssertEqual(MessageThreads.baseSubject("aw (3) :  Re[2]: Tür"), "Tür")
        XCTAssertEqual(MessageThreads.baseSubject("Angebot Re[2]: x"), "Angebot Re[2]: x")
    }

    func testGroupsByHeaders() {
        let list = [
            summary(1, "Angebot", id: "<1@x>", minutes: 1, from: "j@schott.de"),
            summary(2, "Re: Angebot", id: "<2@x>", inReplyTo: "<1@x>", refs: ["<1@x>"], minutes: 5, from: "anna@slyy.ai"),
            summary(3, "Re: Angebot", id: "<3@x>", inReplyTo: "<2@x>", refs: ["<1@x>", "<2@x>"], minutes: 9, from: "j@schott.de", seen: false),
            summary(4, "Lieferavis", id: "<4@x>", minutes: 7),
            // missing root (deleted): still one thread via the shared reference
            summary(5, "Re: Planung", id: "<5@x>", inReplyTo: "<gone@x>", refs: ["<gone@x>"], minutes: 2),
            summary(6, "Re: Planung", id: "<6@x>", inReplyTo: "<5@x>", refs: ["<gone@x>", "<5@x>"], minutes: 3),
        ]
        let threads = MessageThreads.group(list)
        XCTAssertEqual(threads.count, 3)
        let angebot = threads[0]
        XCTAssertEqual(angebot.messages.map(\.uid), [1, 2, 3])
        XCTAssertEqual(angebot.subject, "Angebot")
        XCTAssertEqual(angebot.unreadCount, 1)
        XCTAssertEqual(angebot.participants(mine: ["anna@slyy.ai"]), ["j@schott.de", "Me"])
        XCTAssertEqual(threads[1].messages.map(\.uid), [4])
        XCTAssertEqual(threads[2].messages.map(\.uid), [5, 6])
    }

    func testSubjectFallbackOnlyForHeaderlessReplies() {
        let list = [
            summary(1, "Termin", id: "<1@x>", minutes: 1),
            summary(2, "AW: Termin", id: "<2@x>", minutes: 2),           // client stripped headers → joins
            summary(3, "Termin", id: "<3@x>", minutes: 3),               // a new mail with the same subject → separate
        ]
        let threads = MessageThreads.group(list)
        XCTAssertEqual(threads.count, 2)
        XCTAssertTrue(threads.contains { $0.messages.map(\.uid) == [1, 2] })
    }

    func testOldCacheWithoutThreadFieldsStillDecodes() throws {
        let json = #"[{"uid":1,"folder":"INBOX","flags":[],"date":0,"size":1,"from":[],"to":[],"cc":[],"subject":"x","hasAttachments":false,"isInvite":false}]"#
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .secondsSince1970
        let list = try dec.decode([MessageSummary].self, from: Data(json.utf8))
        XCTAssertNil(list[0].references)
    }
}

final class SearchResultsTests: XCTestCase {
    func summary(_ uid: UInt32, from: String, subject: String, id: String?, day: Int) -> MessageSummary {
        MessageSummary(uid: uid, folder: "INBOX", date: Date(timeIntervalSince1970: TimeInterval(day * 86400)),
                       from: [EmailAddress(name: from, address: "x@y.de")], subject: subject, messageID: id)
    }

    func testHeaderHitsFirstMentionsAfterNoDuplicates() {
        let hits = [
            summary(1, from: "Main Capital Partners", subject: "Confirmation", id: "<a@x>", day: 17),
            summary(2, from: "SICOS BW Event-Team", subject: "KI Kompetenz", id: "<b@x>", day: 26),
            summary(3, from: "Sebastian Schumann", subject: "Danke für unser Gespräch", id: "<c@x>", day: 25),
            summary(4, from: "Sebastian Schumann", subject: "Danke für unser Gespräch", id: "<C@x>", day: 25), // label copy
            summary(2, from: "SICOS BW Event-Team", subject: "KI Kompetenz", id: "<b@x>", day: 26),             // same UID again
            summary(5, from: "Anna", subject: "Re: sicos workshop", id: nil, day: 20),
        ]
        let r = SearchResults(query: "Sicos", hits: hits)
        XCTAssertEqual(r.direct.map(\.uid), [2, 5], "sender or subject contains the word (any case)")
        XCTAssertEqual(r.mentions.map(\.uid), [3, 1], "the rest only mention it in the text; one Schumann copy")
        XCTAssertEqual(SearchResults(query: "schumann gesprach", hits: hits).direct.map(\.uid), [3], "all words, accents ignored")
    }
}

final class SearchQueryTests: XCTestCase {
    func testQuotedPhrasesAndWords() {
        XCTAssertEqual(SearchQuery("\"Cloud AI\"").terms, ["Cloud AI"])
        XCTAssertEqual(SearchQuery("\"Cloud   AI\" invoice 2026").terms, ["Cloud AI", "invoice", "2026"])
        XCTAssertEqual(SearchQuery("„Private Cloud“ rechnung").terms, ["Private Cloud", "rechnung"])
        XCTAssertEqual(SearchQuery("  ").terms, [])
        XCTAssertEqual(SearchQuery("\"unclosed phrase").terms, ["unclosed phrase"])
    }

    func testPhraseMatchesInOrderIgnoringCase() {
        func m(_ uid: UInt32, _ subject: String) -> MessageSummary {
            MessageSummary(uid: uid, folder: "INBOX", date: Date(timeIntervalSince1970: TimeInterval(uid)),
                           from: [EmailAddress(name: "X", address: "x@y.de")], subject: subject)
        }
        let hits = [m(1, "Our cloud ai offer"), m(2, "AI for the cloud"), m(3, "Private CLOUD  AI day")]
        let phrase = SearchResults(query: "\"Cloud AI\"", hits: hits)
        XCTAssertEqual(phrase.direct.map(\.uid), [3, 1], "both words in that order, any case")
        XCTAssertEqual(phrase.mentions.map(\.uid), [2], "words present but not as the phrase")
        XCTAssertEqual(SearchResults(query: "cloud ai", hits: hits).direct.count, 3, "loose words: any order")
    }

    /// An unread copy in Sent joins the conversation but does not make it unread in the Inbox list.
    func testUnreadCompanionDoesNotCountInTheFolder() {
        func m(_ uid: UInt32, _ folder: String, seen: Bool, id: String, reply: String? = nil) -> MessageSummary {
            MessageSummary(uid: uid, folder: folder, flags: seen ? ["\\Seen"] : [], date: Date(timeIntervalSince1970: Double(uid)), size: 1,
                           subject: "Advisory", messageID: id, inReplyTo: reply, references: reply.map { [$0] })
        }
        let inbox = [m(1, "INBOX", seen: true, id: "<a@x>")]
        let sent = [m(2, "Sent", seen: false, id: "<b@x>", reply: "<a@x>")]
        let threads = MessageThreads.group(inbox, companions: sent)
        XCTAssertEqual(threads.count, 1)
        XCTAssertEqual(threads[0].count, 2, "my reply is shown in the conversation")
        XCTAssertEqual(threads[0].unreadCount, 0, "but its unread flag in Sent does not count in the Inbox")
        let unreadInbox = [m(3, "INBOX", seen: false, id: "<c@x>")]
        XCTAssertEqual(MessageThreads.group(unreadInbox, companions: sent)[0].unreadCount, 1)
    }
}
