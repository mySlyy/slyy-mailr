import XCTest
@testable import SlyyMailKit

// MARK: - AsyncLock: cancellable, FIFO

final class AsyncLockCancellationTests: XCTestCase {
    actor Log {
        var items: [Int] = []
        func add(_ i: Int) { items.append(i) }
    }

    /// Polls until `cond` holds (or fails after 5 s).
    func until(_ what: String, _ cond: @escaping () async -> Bool) async {
        for _ in 0..<2500 {
            if await cond() { return }
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
        XCTFail("timed out waiting for \(what)")
    }

    func testWaitersAreServedInOrder() async throws {
        let lock = AsyncLock()
        let log = Log()
        try await lock.acquire()
        var tasks: [Task<Void, Error>] = []
        for i in 0..<8 {
            tasks.append(Task {
                try await lock.acquire()
                await log.add(i)
                await lock.release()
            })
            await until("waiter \(i) queued") { await lock.waiting == i + 1 }
        }
        await lock.release()
        for t in tasks { try await t.value }
        let order = await log.items
        XCTAssertEqual(order, Array(0..<8))
    }

    func testCancelWhileWaitingLeavesTheQueueAndTheNextWaiterStillGetsTheLock() async throws {
        let lock = AsyncLock()
        try await lock.acquire()
        let cancelled = Task { try await lock.run { XCTFail("a cancelled waiter must not run") } }
        await until("waiter queued") { await lock.waiting == 1 }
        let next = Task { try await lock.run { 42 } }
        await until("second waiter queued") { await lock.waiting == 2 }
        cancelled.cancel()
        do {
            try await cancelled.value
            XCTFail("expected CancellationError")
        } catch is CancellationError {}
        let waiting = await lock.waiting
        XCTAssertEqual(waiting, 1, "the cancelled waiter left the queue")
        await lock.release()
        let v = try await next.value
        XCTAssertEqual(v, 42, "no wakeup lost: the remaining waiter got the lock")
        // Free again: acquiring does not wait.
        try await lock.acquire()
        await lock.release()
    }

    func testAlreadyCancelledTaskDoesNotTakeTheLock() async throws {
        let lock = AsyncLock()
        let t = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await lock.acquire()
        }
        do { try await t.value; XCTFail("expected CancellationError") } catch is CancellationError {}
        try await lock.acquire() // still free
        await lock.release()
    }

    func testCancelAfterAcquireKeepsTheLockUntilRelease() async throws {
        let lock = AsyncLock()
        let log = Log()
        try await lock.acquire()
        let holder = Task {
            try await lock.acquire()
            await log.add(1)
            // Cancelled from here on: the lock stays held until released.
            while !Task.isCancelled { try? await Task.sleep(nanoseconds: 1_000_000) }
            try? await Task.sleep(nanoseconds: 50_000_000)
            await log.add(2)
            await lock.release()
        }
        await until("holder queued") { await lock.waiting == 1 }
        let other = Task { try await lock.run { await log.add(3) } }
        await until("other queued") { await lock.waiting == 2 }
        await lock.release() // hands the lock to `holder`
        await until("holder has the lock") { await log.items == [1] }
        holder.cancel()
        try await holder.value
        try await other.value
        let order = await log.items
        XCTAssertEqual(order, [1, 2, 3], "the cancelled holder kept the lock until it released it")
    }

    /// Many tasks, half of them cancelled at random moments: never two holders at once, every task either ran or
    /// threw CancellationError, and the lock ends free (no lost wakeup, no double resume — that would trap).
    func testStressReleaseOrderingWithCancellation() async throws {
        let lock = AsyncLock()
        actor Counter {
            var now = 0, peak = 0, ran = 0, cancelled = 0
            func enter() { now += 1; peak = max(peak, now) }
            func leave() { now -= 1; ran += 1 }
            func cancel() { cancelled += 1 }
        }
        let c = Counter()
        let n = 300
        var tasks: [Task<Void, Never>] = []
        for i in 0..<n {
            let t = Task {
                do {
                    try await lock.run {
                        await c.enter()
                        if i % 7 == 0 { await Task.yield() }
                        await c.leave()
                    }
                } catch is CancellationError {
                    await c.cancel()
                } catch {
                    XCTFail("unexpected \(error)")
                }
            }
            tasks.append(t)
            if i % 2 == 1 { tasks[Int.random(in: 0...i)].cancel() }
        }
        for t in tasks { await t.value }
        let (peak, ran, cancelled) = await (c.peak, c.ran, c.cancelled)
        XCTAssertEqual(peak, 1)
        XCTAssertEqual(ran + cancelled, n)
        let waiting = await lock.waiting
        XCTAssertEqual(waiting, 0)
        let free = Task { try await lock.acquire() }
        try await free.value
    }
}

// MARK: - Scripted IMAP server

/// A scripted IMAP server: every connection answers from the same script and logs its commands with its number.
final class ReaderTestServer: @unchecked Sendable {
    private let lock = NSLock()
    private var _log: [(conn: Int, line: String)] = []
    private var _connections = 0
    /// While true, a UID SEARCH gets no answer (a long-running background command); `releaseSearch()` answers it.
    var holdSearch = false
    private var searchReleased = false
    /// UID FETCH is never answered (a stalled server).
    var silentFetch = false
    /// Section fetches (BODY.PEEK[1.1] …) fail with NO.
    var refuseSections = false
    var readTimeout: TimeInterval = 5
    /// Reads ignore task cancellation, like the real transports (they end only on data, close or the read timeout).
    var uncancellableReads = false

    var structure: String
    var header = "From: Anna <anna@example.com>\r\nTo: r7@example.com\r\nCc: c@example.com\r\nSubject: Rechnung\r\nDate: Tue, 1 Dec 2026 10:00:00 +0100\r\nMessage-ID: <m1@example.com>\r\nIn-Reply-To: <m0@example.com>\r\nReferences: <m0@example.com>\r\n\r\n"
    var source: String
    var sections: [String: String]

    init(structure: String, source: String, sections: [String: String]) {
        self.structure = structure
        self.source = source
        self.sections = sections
    }

    var connections: Int { lock.withLock { _connections } }
    var log: [(conn: Int, line: String)] { lock.withLock { _log } }
    func lines(_ containing: String) -> [(conn: Int, line: String)] { log.filter { $0.line.contains(containing) } }
    var searchStarted: Bool { !lines("UID SEARCH").isEmpty }
    func releaseSearch() { lock.withLock { searchReleased = true } }
    var isSearchReleased: Bool { lock.withLock { searchReleased } }

    func connect() -> ByteStream {
        let n = lock.withLock { _connections += 1; return _connections }
        let c = ScriptedReaderConnection(server: self) { [self] line in respond(n, line) }
        c.readTimeout = readTimeout
        return c
    }

    static func literal(_ s: String) -> String { "{\(s.utf8.count)}\r\n\(s)" }

    /// Replies to one command line; `.held` replies wait for `releaseSearch()`.
    private func respond(_ conn: Int, _ line: String) -> (now: [String], held: [String]) {
        let parts = line.split(separator: " ", maxSplits: 2).map(String.init)
        guard parts.count >= 2, parts[0].hasPrefix("S") else { return ([], []) }
        lock.withLock { _log.append((conn, line)) }
        let tag = parts[0]
        var cmd = parts[1].uppercased()
        if cmd == "UID", parts.count > 2 { cmd += " " + (parts[2].split(separator: " ").first.map { $0.uppercased() } ?? "") }
        switch cmd {
        case "CAPABILITY": return (["* CAPABILITY IMAP4rev1 UIDPLUS MOVE", "\(tag) OK"], [])
        case "SELECT": return (["* 1 EXISTS", "* OK [UIDVALIDITY 1] ok", "\(tag) OK [READ-WRITE] selected"], [])
        case "LOGOUT": return (["* BYE", "\(tag) OK"], [])
        case "UID SEARCH":
            let r = ["* SEARCH", "\(tag) OK"]
            return holdSearch ? ([], r) : (r, [])
        case "UID FETCH":
            if silentFetch { return ([], []) }
            if line.contains("BODYSTRUCTURE") {
                return (["* 1 FETCH (UID 7 BODYSTRUCTURE \(structure) BODY[HEADER] \(Self.literal(header)))", "\(tag) OK"], [])
            }
            if line.contains("BODY.PEEK[]") {
                return (["* 1 FETCH (UID 7 BODY[] \(Self.literal(source)))", "\(tag) OK"], [])
            }
            if refuseSections { return (["\(tag) NO cannot fetch that"], []) }
            var items = ["UID 7"]
            var rest = Substring(line)
            while let open = rest.range(of: "BODY.PEEK["), let close = rest[open.upperBound...].firstIndex(of: "]") {
                let s = String(rest[open.upperBound..<close])
                if let body = sections[s] { items.append("BODY[\(s)] \(Self.literal(body))") }
                rest = rest[rest.index(after: close)...]
            }
            return (["* 1 FETCH (\(items.joined(separator: " ")))", "\(tag) OK"], [])
        default: return (["\(tag) OK"], [])
        }
    }
}

final class ScriptedReaderConnection: ByteStream, @unchecked Sendable {
    var readTimeout: TimeInterval = 5
    private let lock = NSLock()
    private var outbox = Data("* OK ready\r\n".utf8)
    private var held: [String] = []
    private var inbox = Data()
    private var closed = false
    private let server: ReaderTestServer
    private let handler: (String) -> (now: [String], held: [String])

    init(server: ReaderTestServer, handler: @escaping (String) -> (now: [String], held: [String])) {
        self.server = server
        self.handler = handler
    }

    func read(maxLength: Int) async throws -> Data {
        let deadline = Date().addingTimeInterval(readTimeout)
        while Date() < deadline {
            let chunk: Data? = try lock.withLock {
                if !held.isEmpty, server.isSearchReleased {
                    for r in held { outbox.append(Data((r + "\r\n").utf8)) }
                    held = []
                }
                if !outbox.isEmpty {
                    let c = outbox.prefix(maxLength)
                    outbox = Data(outbox.dropFirst(c.count))
                    return Data(c)
                }
                if closed { throw TransportError.closed }
                return nil
            }
            if let chunk { return chunk }
            if server.uncancellableReads { usleep(2000) } else { try await Task.sleep(nanoseconds: 2_000_000) }
        }
        throw TransportError.timeout
    }

    func write(_ data: Data) async throws {
        try lock.withLock {
            if closed { throw TransportError.closed }
            inbox.append(data)
            while let nl = inbox.firstIndex(of: 0x0A) {
                var line = String(decoding: inbox[inbox.startIndex..<nl], as: UTF8.self)
                if line.hasSuffix("\r") { line.removeLast() }
                inbox = Data(inbox[(nl + 1)...])
                let r = handler(line)
                for l in r.now { outbox.append(Data((l + "\r\n").utf8)) }
                held += r.held
            }
        }
    }

    func startTLS() async throws {}
    func close() { lock.withLock { closed = true } }
}

// MARK: - BODYSTRUCTURE, text first, reader connection

final class TextFirstTests: XCTestCase {
    override func tearDown() { Transport.factory = nil }

    static func structure(_ s: String) -> BodyStructure? {
        guard case .untagged(let v) = IMAPParser.parse(Array("* 1 FETCH (BODYSTRUCTURE \(s))".utf8)), let items = v.last?.list else { return nil }
        return IMAPClient.fetchMap(items)["BODYSTRUCTURE"].flatMap(BodyStructure.parse)
    }

    /// Outlook: multipart/mixed( multipart/alternative(text/plain, text/html), application/pdf ), RFC 2231 file name.
    static let outlook = #"((("text" "plain" ("charset" "utf-8") NIL NIL "quoted-printable" 14 1 NIL NIL NIL NIL)("text" "html" ("charset" "utf-8") NIL NIL "quoted-printable" 24 1 NIL NIL NIL NIL) "alternative" ("boundary" "_alt_") NIL NIL NIL)("application" "pdf" ("name" "Rechnung.pdf") NIL NIL "base64" 400000 NIL ("attachment" ("filename*" "UTF-8''%C3%9Cbersicht.pdf" "size" "300000")) NIL NIL) "mixed" ("boundary" "_mix_") NIL "de-DE")"#

    /// HTML with a small inline cid image (multipart/related) and a PDF.
    static let inlineHTML = #"((("text" "plain" ("charset" "us-ascii") NIL NIL "7bit" 5 1 NIL NIL NIL NIL)(("text" "html" ("charset" "us-ascii") NIL NIL "7bit" 40 1 NIL NIL NIL NIL)("image" "png" ("name" "logo.png") "<logo@x>" NIL "base64" 8 NIL ("inline" ("filename" "logo.png")) NIL NIL) "related" ("boundary" "r") NIL NIL NIL) "alternative" ("boundary" "a") NIL NIL NIL)("application" "pdf" ("name" "a.pdf") NIL NIL "base64" 1000 NIL ("attachment" ("filename" "a.pdf")) NIL NIL) "mixed" ("boundary" "m") NIL NIL NIL)"#

    func testParsesOutlookMixedWithAlternativeAndPDF() throws {
        let s = try XCTUnwrap(Self.structure(Self.outlook))
        XCTAssertEqual(s.type, "multipart/mixed")
        XCTAssertEqual(s.section, "")
        XCTAssertEqual(s.children.map(\.type), ["multipart/alternative", "application/pdf"])
        XCTAssertEqual(s.leaves.map(\.section), ["1.1", "1.2", "2"])
        XCTAssertEqual(s.leaves.map(\.type), ["text/plain", "text/html", "application/pdf"])
        let pdf = s.leaves[2]
        XCTAssertEqual(pdf.encoding, "base64")
        XCTAssertEqual(pdf.size, 400000)
        XCTAssertEqual(pdf.disposition, "attachment")
        XCTAssertEqual(pdf.filename, "Übersicht.pdf")
        XCTAssertEqual(s.leaves[0].params["charset"], "utf-8")
        let plan = try XCTUnwrap(TextFirst.plan(s))
        XCTAssertEqual(plan.fetch.map(\.section), ["1.1", "1.2"])
        XCTAssertEqual(plan.pending.map(\.section), ["2"])
    }

    func testParsesNestedMessageRFC822AsOneAttachment() throws {
        let raw = #"(("text" "plain" ("charset" "us-ascii") NIL NIL "7bit" 20 1 NIL NIL NIL NIL)("message" "rfc822" NIL NIL NIL "7bit" 900 ("Mon, 30 Nov 2026 10:00:00 +0100" "=?utf-8?q?Fw:_Pl=C3=A4ne?=" ((NIL NIL "a" "example.com")) ((NIL NIL "a" "example.com")) ((NIL NIL "a" "example.com")) ((NIL NIL "b" "example.com")) NIL NIL NIL "<x@y>") (("text" "plain" ("charset" "utf-8") NIL NIL "7bit" 10 1 NIL NIL NIL NIL)("application" "pdf" NIL NIL NIL "base64" 100 NIL NIL NIL NIL) "mixed" ("boundary" "in") NIL NIL NIL) 30 NIL ("attachment" NIL) NIL NIL)("image" "png" ("name" "a.png") NIL NIL "base64" 52 NIL NIL NIL NIL) "mixed" ("boundary" "out") NIL NIL NIL)"#
        let s = try XCTUnwrap(Self.structure(raw))
        XCTAssertEqual(s.leaves.map(\.section), ["1", "2", "3"], "the attached mail is one leaf; numbering continues after it")
        XCTAssertEqual(s.leaves.map(\.type), ["text/plain", "message/rfc822", "image/png"])
        XCTAssertEqual(s.leaves[1].disposition, "attachment")
        let plan = try XCTUnwrap(TextFirst.plan(s))
        XCTAssertEqual(plan.fetch.map(\.section), ["1"])
        let m = try XCTUnwrap(TextFirst.message(header: Data("Subject: x\r\n\r\n".utf8), structure: s, plan: plan, bodies: ["1": Data("hello".utf8)]))
        XCTAssertEqual(m.textBody, "hello")
        XCTAssertEqual(m.pendingAttachments.map(\.filename), ["Fw- Pläne.eml", "a.png"])
        XCTAssertEqual(m.pendingAttachments.map(\.part), ["2", "3"])
        XCTAssertEqual(m.pendingAttachments[1].size, 39)
        XCTAssertTrue(m.pendingAttachments[0].isMessage)
    }

    func testSinglePartTextNeedsNoTextFirst() throws {
        let s = try XCTUnwrap(Self.structure(#"("text" "plain" ("charset" "utf-8") NIL NIL "7bit" 5 1 NIL NIL NIL NIL)"#))
        XCTAssertEqual(s.section, "1")
        XCTAssertEqual(s.type, "text/plain")
        XCTAssertFalse(s.isMultipart)
        XCTAssertNil(TextFirst.plan(s), "a single part is fetched whole")
    }

    func testInlineCIDImagesWithinBudgetAreFetchedWithTheText() throws {
        let s = try XCTUnwrap(Self.structure(Self.inlineHTML))
        XCTAssertEqual(s.leaves.map(\.section), ["1.1", "1.2.1", "1.2.2", "2"])
        XCTAssertEqual(s.leaves[2].id, "<logo@x>")
        XCTAssertEqual(s.leaves[2].disposition, "inline")
        let plan = try XCTUnwrap(TextFirst.plan(s))
        XCTAssertEqual(plan.fetch.map(\.section), ["1.1", "1.2.1", "1.2.2"])
        XCTAssertEqual(plan.pending.map(\.section), ["2"])
        // Over the budget: the image waits too, the text still comes first.
        let big = try XCTUnwrap(Self.structure(Self.inlineHTML.replacingOccurrences(of: #""base64" 8 NIL"#, with: #""base64" 600000 NIL"#)))
        let bigPlan = try XCTUnwrap(TextFirst.plan(big))
        XCTAssertEqual(bigPlan.fetch.map(\.section), ["1.1", "1.2.1"])
        XCTAssertEqual(bigPlan.pending.map(\.section), ["1.2.2", "2"])
        // Only text and small inline images: nothing to leave out, so the whole message is fetched (and cached).
        let noPDF = try XCTUnwrap(Self.structure("(" + Self.inlineHTML.dropFirst().components(separatedBy: #"("application""#)[0] + #" "mixed" ("boundary" "m") NIL NIL NIL)"#))
        XCTAssertEqual(noPDF.leaves.count, 3)
        XCTAssertNil(TextFirst.plan(noPDF))
    }

    func testUnexpectedStructureIsRejected() {
        XCTAssertNil(Self.structure("NIL"))
        XCTAssertNil(Self.structure(#"("text")"#))
        XCTAssertNil(Self.structure(#"(("text" "plain" NIL NIL NIL "7bit" 5 1) )"#), "a multipart without subtype")
    }

    // MARK: MailService

    let account = AccountSettings(email: "r7@example.com", imap: ServerEndpoint(host: "imap.test", port: 143, security: .plain), smtp: ServerEndpoint(host: "smtp.test", port: 587, security: .plain))
    let summary = MessageSummary(uid: 7, folder: "INBOX", flags: ["\\Seen"], date: Date(), size: 1, from: [], to: [], cc: [], subject: "Rechnung", messageID: "<m1@example.com>", hasAttachments: true, isInvite: false)

    static let pdfBytes = Data("%PDF-1.4 test".utf8)
    static let outlookSource = "Subject: Rechnung\r\nContent-Type: multipart/mixed; boundary=\"_mix_\"\r\n\r\n--_mix_\r\nContent-Type: text/plain\r\n\r\nHallo Welt!\r\n--_mix_\r\nContent-Type: application/pdf; name=\"Rechnung.pdf\"\r\nContent-Disposition: attachment; filename=\"Rechnung.pdf\"\r\nContent-Transfer-Encoding: base64\r\n\r\n\(pdfBytes.base64EncodedString())\r\n--_mix_--\r\n"

    func outlookServer() -> ReaderTestServer {
        ReaderTestServer(structure: Self.outlook, source: Self.outlookSource, sections: [
            "1.1": "Hallo Welt=21\r\n",
            "1.2": "<p>Hallo <b>Welt</b>=21</p>",
            "2.MIME": "Content-Type: application/pdf\r\nContent-Transfer-Encoding: base64\r\n\r\n",
            "2": Self.pdfBytes.base64EncodedString(),
        ])
    }

    func service(_ server: ReaderTestServer, cache: MessageCache? = nil) -> MailService {
        Transport.factory = { _ in server.connect() }
        return MailService(account: account, password: "secret", cache: cache)
    }

    func tempCache() -> MessageCache {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("slyy-textfirst-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return MessageCache(root: dir)
    }

    func testTextFirstFetchesOnlyTheTextParts() async throws {
        let server = outlookServer()
        let cache = tempCache()
        let mail = service(server, cache: cache)
        let m = try await mail.messageText(summary)
        let fetches = server.lines("UID FETCH").map { $0.line.split(separator: " ", maxSplits: 1)[1] }
        XCTAssertEqual(fetches, ["UID FETCH 7 (UID BODYSTRUCTURE BODY.PEEK[HEADER])", "UID FETCH 7 (UID BODY.PEEK[1.1] BODY.PEEK[1.2])"])
        XCTAssertEqual(m.textBody, "Hallo Welt!\r\n")
        XCTAssertEqual(m.htmlBody, "<p>Hallo <b>Welt</b>!</p>")
        XCTAssertEqual(m.subject, "Rechnung")
        XCTAssertEqual(m.from.first?.address, "anna@example.com")
        XCTAssertEqual(m.to.map(\.address), ["r7@example.com"])
        XCTAssertEqual(m.cc.map(\.address), ["c@example.com"])
        XCTAssertNotNil(m.date)
        XCTAssertEqual(m.messageID, "<m1@example.com>")
        XCTAssertEqual(m.inReplyTo, "<m0@example.com>")
        XCTAssertEqual(m.references, ["<m0@example.com>"])
        XCTAssertTrue(m.attachments.isEmpty)
        XCTAssertFalse(m.isComplete)
        XCTAssertEqual(m.pendingAttachments, [AttachmentInfo(part: "2", filename: "Übersicht.pdf", mimeType: "application/pdf", size: 300000, contentID: nil, isInline: false)])
        XCTAssertNil(cache.body(uid: 7, folder: "INBOX", account: account.id), "a partial message is not cached as the source")
        XCTAssertEqual(server.connections, 1, "only the reader connection was opened")

        // The attachment on demand, transfer-decoded.
        let pdf = try await mail.attachmentData(summary, part: "2")
        XCTAssertEqual(pdf, Self.pdfBytes)
        XCTAssertEqual(server.lines("UID FETCH").last?.line.hasSuffix("UID FETCH 7 (UID BODY.PEEK[2.MIME] BODY.PEEK[2])"), true)

        // The full fetch (reply/forward with attachments) caches the source; text-first and attachments then come from it.
        let full = try await mail.message(summary, markSeen: false, priority: .interactive)
        XCTAssertTrue(full.isComplete)
        XCTAssertEqual(full.attachments.first?.data, Self.pdfBytes)
        XCTAssertNotNil(cache.body(uid: 7, folder: "INBOX", account: account.id))
        let before = server.lines("UID FETCH").count
        let again = try await mail.messageText(summary)
        XCTAssertTrue(again.isComplete)
        let cachedPDF = try await mail.attachmentData(summary, part: "2")
        XCTAssertEqual(cachedPDF, Self.pdfBytes)
        XCTAssertEqual(server.lines("UID FETCH").count, before, "served from the cache")
        await mail.disconnect()
    }

    func testInlineImageComesWithTheTextAndResolves() async throws {
        let png = Data([0x89, 0x50, 0x4E, 0x47, 1, 2])
        let server = ReaderTestServer(structure: Self.inlineHTML, source: "", sections: [
            "1.1": "Hallo", "1.2.1": "<p><img src=\"cid:logo@x\"></p>", "1.2.2": png.base64EncodedString(),
        ])
        let mail = service(server)
        let m = try await mail.messageText(summary)
        XCTAssertEqual(server.lines("UID FETCH").last?.line.contains("(UID BODY.PEEK[1.1] BODY.PEEK[1.2.1] BODY.PEEK[1.2.2])"), true)
        XCTAssertEqual(m.attachments.first?.data, png)
        XCTAssertEqual(m.attachments.first?.contentID, "logo@x")
        XCTAssertTrue(m.files.isEmpty, "the referenced inline image is no file chip")
        XCTAssertTrue(InlineImages.resolve(m.htmlBody ?? "", attachments: m.attachments).contains("data:image/png;base64,"))
        XCTAssertEqual(m.pendingAttachments.map(\.filename), ["a.pdf"])
    }

    func testSinglePartAndUnexpectedAnswersFallBackToTheFullFetch() async throws {
        let source = "Subject: Plain\r\nContent-Type: text/plain\r\n\r\nJust text\r\n"
        for (structure, refuse) in [(#"("text" "plain" ("charset" "utf-8") NIL NIL "7bit" 11 1 NIL NIL NIL NIL)"#, false), ("NIL", false), (Self.outlook, true)] {
            let server = ReaderTestServer(structure: structure, source: source, sections: [:])
            server.refuseSections = refuse
            let cache = tempCache()
            let mail = service(server, cache: cache)
            let m = try await mail.messageText(summary)
            XCTAssertEqual(m.textBody, "Just text\r\n", structure)
            XCTAssertTrue(m.isComplete)
            XCTAssertEqual(server.lines("BODY.PEEK[]").count, 1, "fell back to the full fetch")
            XCTAssertNotNil(cache.body(uid: 7, folder: "INBOX", account: account.id), "the full source is cached")
        }
    }

    func testMissingSectionFallsBackToTheFullFetch() async throws {
        let server = outlookServer()
        server.sections["1.2"] = nil
        let mail = service(server)
        let m = try await mail.messageText(summary)
        XCTAssertTrue(m.isComplete)
        XCTAssertEqual(m.attachments.first?.data, Self.pdfBytes)
    }

    func testInvalidPartIsRefused() async throws {
        let mail = service(outlookServer())
        do {
            _ = try await mail.attachmentData(summary, part: "2] BODY[")
            XCTFail("expected an error")
        } catch IMAPError.protocolError {}
    }

    /// The reader's connection is not blocked by a long-running background command on the main connection.
    func testInteractiveReadIsNotBlockedByBackgroundWork() async throws {
        let server = outlookServer()
        server.holdSearch = true
        let mail = service(server)
        let search = Task { try await mail.search(in: "INBOX", text: "Rechnung") }
        for _ in 0..<2500 where !server.searchStarted { try await Task.sleep(nanoseconds: 2_000_000) }
        XCTAssertTrue(server.searchStarted)

        let m = try await mail.messageText(summary)
        XCTAssertEqual(m.textBody, "Hallo Welt!\r\n")
        let full = try await mail.message(summary, markSeen: false, priority: .interactive)
        XCTAssertEqual(full.attachments.count, 1)
        XCTAssertEqual(server.connections, 2, "main + reader")
        let searchConn = try XCTUnwrap(server.lines("UID SEARCH").first?.conn)
        XCTAssertTrue(server.lines("UID FETCH").allSatisfy { $0.conn != searchConn }, "reads ran on the reader connection")

        server.releaseSearch()
        _ = try await search.value
        await mail.disconnect()
        XCTAssertEqual(server.lines("LOGOUT").count, 2, "disconnect closes both connections")
    }

    /// A stalled interactive read throws at once (the reader shows Try again); background reads still retry once.
    func testInteractiveTimeoutIsNotRetried() async throws {
        let server = outlookServer()
        server.silentFetch = true
        server.readTimeout = 0.3
        let mail = service(server)
        do {
            _ = try await mail.messageText(summary)
            XCTFail("expected a timeout")
        } catch TransportError.timeout {}
        XCTAssertEqual(server.lines("UID FETCH").count, 1)
        XCTAssertEqual(server.connections, 1)

        do {
            _ = try await mail.message(summary, markSeen: false, priority: .background)
            XCTFail("expected a timeout")
        } catch TransportError.timeout {}
        XCTAssertEqual(server.lines("UID FETCH").count, 3, "background: one retry on a new connection")
        XCTAssertEqual(server.connections, 3)
    }

    /// A stale body load cancelled while queued behind background work gives up without sending anything.
    func testCancelledReadLeavesTheQueue() async throws {
        let server = outlookServer()
        server.holdSearch = true
        let mail = service(server)
        let search = Task { try await mail.search(in: "INBOX", text: "x") }
        for _ in 0..<2500 where !server.searchStarted { try await Task.sleep(nanoseconds: 2_000_000) }
        let stale = Task { try await mail.message(summary, markSeen: false) } // background: queued behind the search
        try await Task.sleep(nanoseconds: 50_000_000)
        stale.cancel()
        do { _ = try await stale.value; XCTFail("expected CancellationError") } catch is CancellationError {}
        XCTAssertTrue(server.lines("BODY.PEEK[]").isEmpty)
        server.releaseSearch()
        _ = try await search.value
    }
}

// MARK: - Integration with the reader (app side)

extension TextFirstTests {
    /// Try again after a timeout, a stale body load, a closed window: cancelling an interactive read that is waiting
    /// for a stalled server ends it at once and frees the reader, instead of holding it until the read timeout.
    func testCancelledInteractiveReadClosesTheReaderAtOnce() async throws {
        for uncancellable in [false, true] { try await cancelStalledRead(uncancellableReads: uncancellable) }
    }

    func cancelStalledRead(uncancellableReads: Bool) async throws {
        let server = outlookServer()
        server.silentFetch = true
        server.readTimeout = 5
        server.uncancellableReads = uncancellableReads
        let mail = service(server)
        let stalled = Task { try await mail.messageText(summary) }
        for _ in 0..<2500 where server.lines("UID FETCH").isEmpty { try await Task.sleep(nanoseconds: 2_000_000) }
        XCTAssertEqual(server.lines("UID FETCH").count, 1)
        let start = Date()
        stalled.cancel()
        do { _ = try await stalled.value; XCTFail("expected CancellationError") } catch is CancellationError {}
        XCTAssertLessThan(Date().timeIntervalSince(start), 2, "ended at once, not after the 5 s read timeout")
        XCTAssertEqual(server.lines("UID FETCH").count, 1, "a cancelled read is not retried")

        server.silentFetch = false
        let m = try await mail.messageText(summary)
        XCTAssertEqual(m.textBody, "Hallo Welt!\r\n")
        XCTAssertEqual(server.connections, 2, "the fresh read runs on a new reader connection")
        await mail.disconnect()
    }

    /// A finished interactive read leaves the connection open for the next one, also when its task is cancelled later.
    func testCancellingAfterTheReadKeepsTheConnection() async throws {
        let server = outlookServer()
        let mail = service(server)
        let done = Task { try await mail.messageText(summary) }
        _ = try await done.value
        done.cancel()
        try await Task.sleep(nanoseconds: 50_000_000)
        _ = try await mail.attachmentData(summary, part: "2")
        XCTAssertEqual(server.connections, 1)
        await mail.disconnect()
    }

    /// Inline images over the budget: no chips while pending (the reader loads the full message for them); the PDF is a
    /// chip and becomes an Attachment once its data is loaded.
    func testLargeInlineImagesArePendingWithoutChips() async throws {
        let big = Self.inlineHTML.replacingOccurrences(of: #""base64" 8 NIL ("inline""#, with: #""base64" 600000 NIL ("inline""#)
        XCTAssertNotEqual(big, Self.inlineHTML)
        let server = ReaderTestServer(structure: big, source: "", sections: ["1.1": "Hallo", "1.2.1": "<p><img src=\"cid:logo@x\"></p>"])
        let mail = service(server)
        let m = try await mail.messageText(summary)
        XCTAssertEqual(m.pendingAttachments.map(\.filename), ["logo.png", "a.pdf"])
        XCTAssertEqual(m.pendingInlineImages.map(\.filename), ["logo.png"])
        XCTAssertEqual(m.pendingFiles.map(\.filename), ["a.pdf"])
        XCTAssertEqual(RenderedMessage(m).pendingFiles, m.pendingFiles, "the reader's chips, computed once per message")
        let a = try XCTUnwrap(m.pendingFiles.first).attachment(Data("x".utf8), id: 9)
        XCTAssertEqual(a.filename, "a.pdf")
        XCTAssertEqual(a.mimeType, "application/pdf")
        XCTAssertEqual(a.id, 9)
        XCTAssertEqual(a.data, Data("x".utf8))

        // Not referenced by the HTML: an inline image is a chip like `files` makes it.
        var unreferenced = m
        unreferenced.htmlBody = "<p>no image</p>"
        XCTAssertTrue(unreferenced.pendingInlineImages.isEmpty)
        XCTAssertEqual(unreferenced.pendingFiles.count, 2)
        await mail.disconnect()
    }

    /// Reply or forward of a selection carries no attachments, so a text-first message needs no full fetch for it.
    func testQuotingASelectionIsComplete() async throws {
        let mail = service(outlookServer())
        let m = try await mail.messageText(summary)
        XCTAssertFalse(m.isComplete)
        XCTAssertTrue(m.quoting("Hallo").isComplete)
        XCTAssertFalse(m.quoting("  ").isComplete, "no selection: the whole message, still partial")
        await mail.disconnect()
    }
}

extension TextFirstTests {
    /// An invitation with a PDF: the text/calendar part comes with the text (Add to Calendar, Accept, REPLY/CANCEL
    /// handling work at once); only the PDF is left for later.
    func testInvitationComesWithTheText() async throws {
        let structure = #"((("text" "plain" ("charset" "utf-8") NIL NIL "7bit" 5 1 NIL NIL NIL NIL)("text" "calendar" ("charset" "utf-8" "method" "REQUEST") NIL NIL "7bit" 120 4 NIL NIL NIL NIL) "alternative" ("boundary" "a") NIL NIL NIL)("application" "pdf" ("name" "Agenda.pdf") NIL NIL "base64" 400000 NIL ("attachment" ("filename" "Agenda.pdf")) NIL NIL) "mixed" ("boundary" "m") NIL NIL NIL)"#
        let ics = "BEGIN:VCALENDAR\r\nMETHOD:REQUEST\r\nBEGIN:VEVENT\r\nUID:x1\r\nDTSTART:20261210T090000Z\r\nDTEND:20261210T100000Z\r\nSUMMARY:Planung\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n"
        let server = ReaderTestServer(structure: structure, source: "", sections: ["1.1": "Hallo", "1.2": ics])
        let mail = service(server)
        let m = try await mail.messageText(summary)
        XCTAssertEqual(server.lines("UID FETCH").last?.line.contains("(UID BODY.PEEK[1.1] BODY.PEEK[1.2])"), true)
        XCTAssertEqual(m.calendarParts.count, 1)
        XCTAssertEqual(RenderedMessage(m).invite?.event.summary, "Planung")
        XCTAssertEqual(RenderedMessage(m).invite?.method, "REQUEST")
        XCTAssertEqual(m.pendingFiles.map(\.filename), ["Agenda.pdf"])
        await mail.disconnect()
    }
}
