import XCTest
@testable import SlyyMailKit

final class DateMentionsTests: XCTestCase {
    var cal: Calendar = {
        var c = Calendar.gregorian(TimeZone(identifier: "Europe/Amsterdam")!)
        c.locale = Locale(identifier: "en_US_POSIX")
        return c
    }()

    func day(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0) -> Date { cal.day(y, m, d, h, min) }

    /// Friday 27 November 2026, 10:00.
    var sent: Date { day(2026, 11, 27, 10) }

    func find(_ text: String, sentAt: Date? = nil) -> [DateMention] {
        let s = sentAt ?? sent
        return DateMentions.find(in: text, sentAt: s, now: s, calendar: cal)
    }

    /// The first date found in `text`: its kind, its day and the reminder offered; `only`: it is the only one.
    func check(_ text: String, _ kind: DateMention.Kind, _ date: Date, reminder: Date? = nil, only: Bool = false, line: UInt = #line) {
        let found = find(text)
        XCTAssertEqual(found.first?.kind, kind, "\(found)", line: line)
        XCTAssertEqual(found.first?.date, date, "\(found)", line: line)
        if let reminder { XCTAssertEqual(found.first?.suggestedReminder, reminder, line: line) }
        if only { XCTAssertEqual(found.count, 1, "\(found)", line: line) }
    }

    func testOutOfOfficeExample() {
        let text = "Thank you for your email. I am currently on PTO and I'll be back on Monday December 7th, so please expect a delayed response. If your message is urgent, please call me on +31 615 945 988. Otherwise, I will get back to you after my return."
        check(text, .returning, day(2026, 12, 7), reminder: day(2026, 12, 7, 9), only: true)
        XCTAssertEqual(find(text).first?.phrase, "Monday December 7th")
    }

    func testGermanOutOfOffice() {
        // Fri 4 Dec + 1 = Saturday → Monday
        check("Vielen Dank für Ihre Nachricht. Ich bin bis einschließlich 4. Dezember im Urlaub und ab Montag, 7. Dezember wieder im Büro.",
              .returning, day(2026, 12, 7), only: true)
        check("Ich bin derzeit nicht im Büro. Ab dem 07.12.2026 bin ich wieder erreichbar. In dringenden Fällen wenden Sie sich an meine Kollegin.",
              .returning, day(2026, 12, 7), reminder: day(2026, 12, 7, 9), only: true)
        check("Guten Morgen, ich bin bis 9.12. abwesend.", .returning, day(2026, 12, 10), only: true) // "Guten Morgen" is not "tomorrow"
        check("Ich bin am 7.12. wieder zurück.", .returning, day(2026, 12, 7))
    }

    func testAbsenceRangeEnglish() {
        let text = "I'm out of the office from December 1 until December 4 with limited access to email."
        check(text, .returning, day(2026, 12, 7)) // Fri 4 → back Monday
        XCTAssertEqual(find(text).dropFirst().first?.kind, .other) // the absence starts 1 Dec
    }

    func testDeadline() {
        check("Hi Ann,\nplease send the signed contract by Friday, December 4. Thanks!", .deadline, day(2026, 12, 4), reminder: day(2026, 12, 4, 9), only: true)

        let de = find("Bitte schicken Sie uns die Unterlagen bis spätestens 15.12. zurück.")
        // "zurück" refers to the documents here, but sending them back is still about that day.
        XCTAssertEqual(de.first?.date, day(2026, 12, 15))

        check("Die Frist endet am 10. Dezember 2026.", .deadline, day(2026, 12, 10))
    }

    func testOtherAndSorting() {
        let r = find("Let's meet on 2026-12-15. By the way I'm on vacation and back on Dec 9.")
        XCTAssertEqual(r.map(\.kind), [.returning, .other])
        XCTAssertEqual(r.map(\.date), [day(2026, 12, 9), day(2026, 12, 15)])
    }

    func testQuotedOlderMailIsIgnored() {
        let text = """
        Sounds good, thanks.

        On Tue, Nov 3, 2026 at 10:00 AM, Ann Lee <ann@example.com> wrote:
        > I am out of office until December 7.
        > Back on Monday December 7th.
        """
        XCTAssertEqual(find(text), [])

        let german = """
        Danke!

        Am 03.11.2026 um 10:00 schrieb Ann Lee <ann@example.com>:
        Ich bin bis 9.12. im Urlaub.
        """
        XCTAssertEqual(find(german), [])

        let outlook = """
        Passt.

        From: Ann Lee <ann@example.com>
        Sent: Tuesday, November 3, 2026 10:00
        Subject: Urlaub
        I'm on vacation until December 9.
        """
        XCTAssertEqual(find(outlook), [])

        XCTAssertEqual(find("> back on December 7th\n> thanks"), [])
    }

    func testNoFalsePositives() {
        let text = """
        Call me on +31 615 945 988 or 030 1234 5678.
        The meeting is at 10:30 or 14.30 Uhr.
        We shipped version 0.7.1 and 1.12.2 last week; also v2.10.15 and 10.0.0.1.
        The price is 7.12 EUR, about 3/4 of last year. 12/7 is ambiguous.
        Guten Morgen! Am Morgen gehe ich laufen.
        You may 5 times ask.
        """
        let r = find(text)
        XCTAssertEqual(r, [], "\(r)")
    }

    func testYearInference() {
        // A December date in a January mail is the same year; a January date in a December mail is the next.
        let jan = day(2026, 1, 10, 9)
        XCTAssertEqual(find("Back on December 7th, I'm on vacation.", sentAt: jan).first?.date, day(2026, 12, 7))
        let dec = day(2026, 12, 20, 9)
        XCTAssertEqual(find("I am on holiday until January 6.", sentAt: dec).first?.date, day(2027, 1, 7))
        // A weekday that only fits next year moves it there.
        XCTAssertEqual(find("See you Monday 4 January.", sentAt: dec).first?.date, day(2027, 1, 4))
    }

    func testWindow() {
        // Too far ahead, or already past (relative to now), is not offered.
        XCTAssertEqual(find("The contract runs until 2028-06-30."), [])
        XCTAssertEqual(DateMentions.find(in: "Back on March 10.", sentAt: day(2025, 3, 1, 9), now: sent, calendar: cal), [])
    }

    func testRelativeWords() {
        XCTAssertEqual(find("Can you send it tomorrow?").first?.date, day(2026, 11, 28))
        XCTAssertEqual(find("Ich schicke es dir morgen.").first?.date, day(2026, 11, 28))
        check("Ich bin nächste Woche wieder im Büro.", .returning, day(2026, 11, 30)) // Monday after Fri 27 Nov
        XCTAssertEqual(find("Let's talk next week.").first?.date, day(2026, 11, 30))
        check("I'm away, back on Wednesday.", .returning, day(2026, 12, 2))
    }

    func testMoreFormats() {
        for text in ["Termin: 7 December 2026", "Termin: Dec 7", "on the 7th of December", "Mo., 7.12. passt",
                     "Back on Mon 7 Dec, I'm away", "Lunch on 7 December 12:00?"] {
            XCTAssertEqual(find(text).first?.date, day(2026, 12, 7), text)
        }
        XCTAssertEqual(find("Am 31.11. geht nicht"), []) // no such day
    }

    func testLongTextIsCapped() {
        let filler = String(repeating: "Lorem ipsum dolor sit amet. ", count: 400)
        XCTAssertEqual(find(filler + "Back on December 7th."), [])
        XCTAssertEqual(find("Back on December 7th. " + filler).first?.date, day(2026, 12, 7))
    }

    /// The picker's typed day: the app runs find(in: "on " + text) and takes the first date (days only).
    func testTypedDayForPicker() {
        let now = day(2026, 12, 4, 11, 20) // Friday
        func typed(_ text: String) -> Date? { find("on " + text, sentAt: now).first?.date }
        XCTAssertEqual(typed("Friday"), day(2026, 12, 11)) // the next one, not today
        XCTAssertEqual(typed("Freitag"), day(2026, 12, 11))
        XCTAssertEqual(typed("Monday"), day(2026, 12, 7))
        XCTAssertEqual(typed("7.12."), day(2026, 12, 7))
        XCTAssertEqual(typed("7 Dec"), day(2026, 12, 7))
        XCTAssertEqual(typed("morgen"), day(2026, 12, 5))
        XCTAssertEqual(typed("tomorrow"), day(2026, 12, 5))
        XCTAssertEqual(typed("Morgen"), nil) // capitalised only counts at a sentence start: the app also tries lowercased
        XCTAssertEqual(typed("Morgen".lowercased()), day(2026, 12, 5))
        XCTAssertEqual(typed("Fri 10:00"), nil) // days only
        XCTAssertEqual(typed("soon"), nil)
    }
}
