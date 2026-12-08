import XCTest
@testable import SlyyMailKit

/// My text's HTML part: a small, safe Markdown subset (fromPlain with markdown: true).
final class MarkdownHTMLTests: XCTestCase {
    /// The HTML inside the pre-wrap div.
    func md(_ s: String) -> String {
        let html = HTMLText.fromPlain(s, markdown: true)
        return String(html.dropFirst("<div style=\"white-space:pre-wrap\">".count).dropLast("</div>".count))
    }

    func testEmphasisAndCode() {
        XCTAssertEqual(md("**fett** und __auch__"), "<strong>fett</strong> und <strong>auch</strong>")
        XCTAssertEqual(md("*kursiv* und _auch_."), "<em>kursiv</em> und <em>auch</em>.")
        XCTAssertEqual(md("Grüße an **Jörg Müller**!"), "Grüße an <strong>Jörg Müller</strong>!")
        XCTAssertEqual(md("*a **b** c*"), "<em>a <strong>b</strong> c</em>")
        XCTAssertEqual(md("(*so*)"), "(<em>so</em>)")
        XCTAssertEqual(md("Run `make *all*` now"), "Run <code>make *all*</code> now", "nothing inside code")
        XCTAssertEqual(md("`<b>`"), "<code>&lt;b&gt;</code>")
    }

    func testNotEmphasis() {
        for s in ["snake_case and file_name_here", "2*3*4 = 24", "2 * 3 * 4", "a * b", "Preis* (zzgl.)", "**offen", "*offen", "_offen",
                  "max_muster@beispiel.de oder max_muster_2@x.de", "a**b**c", "** x **", "`offen"] {
            XCTAssertEqual(md(s), HTMLText.escape(s), s)
        }
        XCTAssertEqual(md("*eins\nzwei*"), "*eins<br>zwei*", "not across lines")
    }

    func testURLsAndLinksKeepTheirMarkers() {
        XCTAssertEqual(md("https://x.de/a_b_c/*x*"), "<a href=\"https://x.de/a_b_c/*x*\">https://x.de/a_b_c/*x*</a>")
        XCTAssertEqual(md("[mein_plan_v2](https://x.de/my_file_1.pdf) _ok_"),
                       "<a href=\"https://x.de/my_file_1.pdf\">mein_plan_v2</a> <em>ok</em>")
        XCTAssertEqual(md("**[Angebot](https://x.de/a_b)**"), "<strong><a href=\"https://x.de/a_b\">Angebot</a></strong>")
        XCTAssertEqual(md("`https://x.de`"), "<code>https://x.de</code>", "no link inside code")
    }

    func testNoHTMLInjection() {
        let html = md("**<script>alert(1)</script>** <img src=x onerror=y> [a\"b](https://x.de/\"><b>) # <i>")
        XCTAssertFalse(html.contains("<script"))
        XCTAssertFalse(html.contains("<img"))
        XCTAssertFalse(html.contains("<b>"))
        XCTAssertFalse(html.contains("<i>"))
        XCTAssertEqual(md("# <h1>x</h1>"), "<h1 style=\"font-size:20px;margin:0.6em 0 0.3em\">&lt;h1&gt;x&lt;/h1&gt;</h1>")
    }

    func testLists() {
        let ul = "<ul style=\"margin:0;padding-left:1.5em\">"
        XCTAssertEqual(md("Punkte:\n- eins\n* zwei\n+ drei\nEnde"), "Punkte:<br>\(ul)<li>eins</li><li>zwei</li><li>drei</li></ul>Ende")
        XCTAssertEqual(md("- a\n\n- b"), "\(ul)<li>a</li></ul><br>\(ul)<li>b</li></ul>", "a blank line ends a list and stays a line")
        XCTAssertEqual(md("Text\n\n1. eins\n2) zwei"),
                       "Text<br><br><ol style=\"margin:0;padding-left:1.5em\"><li>eins</li><li>zwei</li></ol>")
        XCTAssertEqual(md("3. drei\n4. vier"), "<ol start=\"3\" style=\"margin:0;padding-left:1.5em\"><li>drei</li><li>vier</li></ol>")
        XCTAssertEqual(md("1. a\n- b"), "<ol style=\"margin:0;padding-left:1.5em\"><li>a</li></ol>\(ul)<li>b</li></ul>")
        XCTAssertEqual(md("* *wichtig* und **mehr**"), "\(ul)<li><em>wichtig</em> und <strong>mehr</strong></li></ul>", "a * bullet, not italics")
        for s in ["-nicht", "-- \nSignatur", "2026 war gut", "1.5 Liter", "#hashtag", "##### fünf", "- "] {
            XCTAssertFalse(md(s).contains("<ul") || md(s).contains("<ol") || md(s).contains("<h"), s)
        }
    }

    func testHeadings() {
        XCTAssertEqual(md("# Eins\n\nText\n## Zwei\n### Drei"), "<h1 style=\"font-size:20px;margin:0.6em 0 0.3em\">Eins</h1>Text<br>"
                       + "<h2 style=\"font-size:17px;margin:0.6em 0 0.3em\">Zwei</h2><h3 style=\"font-size:15px;margin:0.6em 0 0.3em\">Drei</h3>")
        XCTAssertEqual(md("#### Vier"), "<h4 style=\"font-size:14px;margin:0.6em 0 0.3em\">Vier</h4>")
        XCTAssertEqual(md("Hallo\n\n## *Plan*"), "Hallo<br><h2 style=\"font-size:17px;margin:0.6em 0 0.3em\"><em>Plan</em></h2>")
    }

    func testInsideQuotes() {
        let html = md("> **wichtig**\n> - eins\n> - zwei\nAntwort")
        XCTAssertTrue(html.contains("<strong>wichtig</strong><br><ul"), html)
        XCTAssertTrue(html.contains("<li>zwei</li></ul></blockquote>Antwort"), html)
    }

    func testCodeBlocks() {
        XCTAssertEqual(md("Bitte:\n```swift\nlet a = **b** < c\n> d https://x.de\n```\nDanke"),
                       "Bitte:<br><pre style=\"margin:0\"><code>let a = **b** &lt; c\n&gt; d https://x.de</code></pre>Danke", "as written, escaped")
        XCTAssertEqual(md("```\n```"), "<pre style=\"margin:0\"><code></code></pre>")
        XCTAssertEqual(md("```\noffen"), "```<br>offen", "no closing fence: not a block")
    }

    func testPlainModeAndPlainPartUnchanged() {
        XCTAssertEqual(HTMLText.fromPlain("**x** - y\n- z"), "<div style=\"white-space:pre-wrap\">**x** - y<br>- z</div>", "received text mail as written")
        XCTAssertEqual(LinkMarkup.toPlain("**x** [a](https://b.de)\n- z"), "**x** a (https://b.de)\n- z")
    }
}

/// The writer's shortcuts as text changes (applied with one insertText on the Mac).
final class MarkdownEditTests: XCTestCase {
    /// Applies the change; "|" marks the cursor, "[…]" the selection, in input and result.
    func run(_ action: MarkdownEdit.Action, _ marked: String) -> String {
        var text = marked, sel = NSRange(location: 0, length: 0)
        if let a = text.range(of: "["), let b = text.range(of: "]") {
            let start = (String(text[..<a.lowerBound]) as NSString).length
            let len = (String(text[a.upperBound..<b.lowerBound]) as NSString).length
            text = text.replacingOccurrences(of: "[", with: "").replacingOccurrences(of: "]", with: "")
            sel = NSRange(location: start, length: len)
        } else if let c = text.range(of: "|") {
            sel = NSRange(location: (String(text[..<c.lowerBound]) as NSString).length, length: 0)
            text.removeSubrange(c)
        }
        let c = MarkdownEdit.apply(action, to: text, selection: sel)
        let out = (text as NSString).replacingCharacters(in: c.range, with: c.text) as NSString
        if c.selection.length == 0 { return out.replacingCharacters(in: c.selection, with: "|") }
        return out.substring(to: c.selection.location) + "[" + out.substring(with: c.selection) + "]" + out.substring(from: NSMaxRange(c.selection))
    }

    func testBoldAndItalicToggle() {
        XCTAssertEqual(run(.bold, "ein [Wort] hier"), "ein **[Wort]** hier")
        XCTAssertEqual(run(.bold, "ein **[Wort]** hier"), "ein [Wort] hier", "again: off")
        XCTAssertEqual(run(.bold, "ein [**Wort**] hier"), "ein [Wort] hier", "markers inside the selection")
        XCTAssertEqual(run(.bold, "ein __[Wort]__"), "ein [Wort]")
        XCTAssertEqual(run(.italic, "[Grüße] "), "*[Grüße]* ")
        XCTAssertEqual(run(.italic, "*[Grüße]*"), "[Grüße]")
        XCTAssertEqual(run(.italic, "**[x]**"), "***[x]***", "italic inside bold")
        XCTAssertEqual(run(.italic, "***[x]***"), "**[x]**")
        XCTAssertEqual(run(.bold, "***[x]***"), "*[x]*")
        XCTAssertEqual(run(.bold, "ein[ Wort ]hier"), "ein **[Wort]** hier", "spaces stay outside")
    }

    func testCursorWithoutSelection() {
        XCTAssertEqual(run(.bold, "Hallo |"), "Hallo **|**")
        XCTAssertEqual(run(.bold, "Hallo **|**"), "Hallo |", "again: off")
        XCTAssertEqual(run(.italic, "a|"), "a*|*")
        XCTAssertEqual(run(.italic, "😀|"), "😀*|*", "UTF-16 offsets")
    }

    func testInlineCode() {
        XCTAssertEqual(run(.code, "Run [make all] now"), "Run `[make all]` now")
        XCTAssertEqual(run(.code, "Run `[make all]` now"), "Run [make all] now", "again: off")
        XCTAssertEqual(run(.code, "Run [`make`]"), "Run [make]")
        XCTAssertEqual(run(.code, "a |"), "a `|`")
        XCTAssertEqual(run(.code, "[- eins]"), "- `[eins]`", "the bullet stays outside")
    }

    func testQuoteAndCodeBlock() {
        XCTAssertEqual(run(.quote, "[a\n- b]"), "[> a\n> - b]")
        XCTAssertEqual(run(.quote, "[> a\n>b]"), "[a\nb]", "again: off")
        XCTAssertEqual(run(.quote, "x|"), "> x|")
        XCTAssertEqual(run(.codeBlock, "x\n[a\nb]\ny"), "x\n```\n[a\nb]\n```\ny")
        XCTAssertEqual(run(.codeBlock, "x\n```\n[a\nb]\n```\ny"), "x\n[a\nb]\ny", "again: off")
        XCTAssertEqual(run(.codeBlock, "[```\na\n```]"), "[a]", "the fences selected too")
        XCTAssertEqual(run(.codeBlock, "|"), "```\n|\n```")
    }

    func testEmphasisPerLine() {
        XCTAssertEqual(run(.bold, "[eins\n\n- zwei]"), "[**eins**\n\n- **zwei**]")
        XCTAssertEqual(run(.bold, "[**eins**\n- **zwei**]"), "[eins\n- zwei]")
    }

    func testLists() {
        XCTAssertEqual(run(.bullets, "eins|"), "- eins|")
        XCTAssertEqual(run(.bullets, "- ei|ns"), "ei|ns", "again: off")
        XCTAssertEqual(run(.bullets, "-| eins"), "|eins", "cursor in the marker goes to the line start")
        XCTAssertEqual(run(.bullets, "|"), "- |")
        XCTAssertEqual(run(.numbers, "x\n[a\n\nb\n]y"), "x\n[1. a\n\n2. b]\ny", "blank lines skipped; the line after the selected break untouched")
        XCTAssertEqual(run(.numbers, "[1. a\n2) b]"), "[a\nb]")
        XCTAssertEqual(run(.bullets, "[1. a\n* b]"), "[- a\n- b]", "numbers become bullets")
        XCTAssertEqual(run(.numbers, "[- a\nb]"), "[1. a\n2. b]")
        XCTAssertEqual(run(.bullets, "Ü|ber"), "- Ü|ber")
    }

    func testHeadingsToggle() {
        XCTAssertEqual(run(.heading(1), "Ti|tel"), "# Ti|tel")
        XCTAssertEqual(run(.heading(1), "# Ti|tel"), "Ti|tel", "again: off")
        XCTAssertEqual(run(.heading(4), "## Ti|tel"), "#### Ti|tel", "another level replaces it")
        XCTAssertEqual(run(.heading(2), "x\n[a\n\nb]"), "x\n[## a\n\n## b]", "blank lines skipped")
        XCTAssertEqual(run(.bold, "### [Titel]"), "### **[Titel]**", "the marker stays outside")
    }
}
