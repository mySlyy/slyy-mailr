import XCTest
@testable import SlyyMailKit

/// Hands out a fixed byte sequence in irregular chunk sizes (never more than asked for).
final class ChunkedStream: ByteStream, @unchecked Sendable {
    var readTimeout: TimeInterval = 5
    private let bytes: [UInt8]
    private var pos = 0
    private var n = 0

    init(_ data: Data) { bytes = [UInt8](data) }

    func read(maxLength: Int) async throws -> Data {
        guard pos < bytes.count else { throw TransportError.closed }
        n += 1
        let size = min(maxLength, [1, 2, 7, 64, 997, 4096, 70_000][n % 7], bytes.count - pos)
        defer { pos += size }
        return Data(bytes[pos..<(pos + size)])
    }

    func write(_ data: Data) async throws {}
    func startTLS() async throws {}
    func close() {}
}

final class ParsingCRIETests: XCTestCase {
    // MARK: CR23 one content-line parser for iCalendar and vCard

    func testQuotedParamsWithColonAndSemicolon() {
        let line = #"item1.ATTENDEE;CN="Doe; John: Jr.";DELEGATED-TO="mailto:a@x.de","mailto:b@x.de";X-Q=a"b;c"d:mailto:j@x.de"#
        guard let ical = ICalComponent.parseLine(line), let vcard = VCard.parseLine(line) else { return XCTFail() }
        XCTAssertEqual(ical.value, "mailto:j@x.de")
        XCTAssertEqual(ical.param("CN"), "Doe; John: Jr.")
        XCTAssertEqual(ical.param("DELEGATED-TO"), "mailto:a@x.de,mailto:b@x.de")
        XCTAssertEqual(ical.param("X-Q"), "ab;cd")
        XCTAssertEqual(vcard.name, "ATTENDEE")
        XCTAssertEqual(vcard.value, ical.value)
        XCTAssertEqual(vcard.params["CN"], ["Doe; John: Jr."])
        XCTAssertEqual(vcard.params["DELEGATED-TO"], ["mailto:a@x.de", "mailto:b@x.de"])
        XCTAssertEqual(vcard.params["X-Q"], ["ab;cd"]) // was a"b;c"d in vCard, ab;cd in iCalendar

        let card = VCard.parseOne("BEGIN:VCARD\r\nVERSION:3.0\r\nFN:A\r\nEMAIL;TYPE=\"work,pref\";X-L=\"a:b\":a@x.de\r\nEND:VCARD\r\n")
        XCTAssertEqual(card?.emails.first?.value, "a@x.de")
        XCTAssertEqual(card?.emails.first?.types, ["work", "pref"])
    }

    func testTrailingBackslashSameInBoth() {
        let ics = "BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\nUID:1\r\nDTSTART:20261201T100000Z\r\nDTEND:20261201T110000Z\r\nSUMMARY:x\r\nDESCRIPTION:Folder C:\\\\Temp\\, see \r\n D:\\\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n"
        let vcf = "BEGIN:VCARD\r\nVERSION:3.0\r\nFN:A\r\nNOTE:Folder C:\\\\Temp\\, see \r\n D:\\\r\nEND:VCARD\r\n"
        let event = ICalComponent.parse(ics)?.children("VEVENT").first?.first("DESCRIPTION")?.text
        XCTAssertEqual(event, "Folder C:\\Temp, see D:\\")
        XCTAssertEqual(VCard.parseOne(vcf)?.note, event)
        XCTAssertEqual(ContentLine.unescape("a\\nb\\"), "a\nb\\")
    }

    // MARK: CR26 buffered reading

    func testManyLinesAndLargeLiteralAcrossChunks() async throws {
        var wire = Data()
        for i in 0..<3000 { wire.append(Data("* \(i) FETCH (UID \(i))\(i % 3 == 0 ? "\n" : "\r\n")".utf8)) }
        var body = [UInt8]()
        for i in 0..<300_000 { body.append(i % 101 == 0 ? 0x0A : UInt8(0x20 + i % 90)) }
        wire.append(Data("* 1 FETCH (UID 7 BODY[] {\(body.count)}\r\n".utf8))
        wire.append(contentsOf: body)
        wire.append(Data(")\r\nA1 OK done\r\n".utf8))

        let io = BufferedStream(ChunkedStream(wire))
        for i in 0..<3000 {
            let line = try await io.readLine()
            XCTAssertEqual(String(decoding: line, as: UTF8.self), "* \(i) FETCH (UID \(i))")
        }
        // As IMAPClient.readResponse assembles a response with a literal.
        var raw: [UInt8] = []
        while true {
            let line = try await io.readLine()
            raw.append(contentsOf: line)
            guard let n = IMAPParser.trailingLiteralLength(line) else { break }
            raw.append(contentsOf: [0x0D, 0x0A])
            try await io.readExactly(n, appendingTo: &raw)
        }
        guard case .untagged(let v) = IMAPParser.parse(raw), case .list(let items) = v[2] else { return XCTFail() }
        XCTAssertEqual(items.last?.data, Data(body))
        let last = try await io.readLine()
        XCTAssertEqual(String(decoding: last, as: UTF8.self), "A1 OK done")
        var tail: [UInt8] = []
        try await io.readExactly(0, appendingTo: &tail)
        XCTAssertEqual(tail, [])
    }

    // MARK: CR27 static regular expressions (same output as before)

    func testHTMLAndLinkHelpers() {
        let html = "<html><head><title>T</title></head><body class=x><!-- c --><p onclick=\"x()\">Hi&nbsp;&amp; <b>you</b></p><script>bad()</script><ul><li>a</li></ul></body></html>"
        XCTAssertEqual(HTMLText.toPlain(html), "Hi & you\n\n- a")
        XCTAssertEqual(HTMLText.quoteBlock(html), "<blockquote type=\"cite\" style=\"margin:0 0 0 .8ex;border-left:1px solid #ccc;padding-left:1ex\"><p>Hi&nbsp;&amp; <b>you</b></p><ul><li>a</li></ul></blockquote>")
        XCTAssertEqual(LinkMarkup.parse("[Doc](https://x.de/a)")?.url, "https://x.de/a")
        XCTAssertNil(LinkMarkup.parse("see [Doc](https://x.de/a)"))
        XCTAssertEqual(JitsiRoom.findLink(in: "Join https://meet.jit.si/Room1. Thanks")?.absoluteString, "https://meet.jit.si/Room1")
    }
}
