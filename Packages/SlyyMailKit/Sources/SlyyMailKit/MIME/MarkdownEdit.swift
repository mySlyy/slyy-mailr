import Foundation

/// ⌘B, ⌘I, ⌘E, ⇧⌘8, ⇧⌘7, ⇧⌘9, ⌥⌘C and ⌥⌘1 … ⌥⌘4 in the writer: the Markdown for my selection, as one replacement (one undo step).
/// Ranges are UTF-16, like NSTextView's. Pressing the same key again takes the markers away.
public enum MarkdownEdit {
    public enum Action: Sendable, Equatable { case bold, italic, code, bullets, numbers, quote, codeBlock, heading(Int) }

    public struct Change: Equatable, Sendable {
        /// Replace this part of the text …
        public var range: NSRange
        /// … with this, then select `selection`.
        public var text: String
        public var selection: NSRange
    }

    public static func apply(_ action: Action, to text: String, selection: NSRange) -> Change {
        let ns = text as NSString
        let at = min(max(selection.location, 0), ns.length)
        let sel = NSRange(location: at, length: min(max(selection.length, 0), ns.length - at))
        switch action {
        case .bold: return emphasis(2, ns, sel)
        case .italic: return emphasis(1, ns, sel)
        case .code: return emphasis(1, ns, sel, marks: "`")
        case .bullets: return lines(ns, sel, listMarker, { $0[1].isEmpty == false }) { _ in "- " }
        case .numbers: return lines(ns, sel, listMarker, { $0[1].isEmpty }) { "\($0). " }
        case .quote: return lines(ns, sel, quoteMarker, { _ in true }) { _ in "> " }
        case .codeBlock: return fence(ns, sel)
        case .heading(let n): return lines(ns, sel, headingMarker, { $0[1].count == n }) { _ in String(repeating: "#", count: n) + " " }
        }
    }

    /// A run of `r` equal markers carries italics when odd (*x*, ***x***), bold when two or more.
    private static func carries(_ n: Int, _ r: Int) -> Bool { n == 1 ? r % 2 == 1 : r >= 2 }

    /// `marks`: the characters that count as markers ("*_" for emphasis, "`" for code); the first one is written.
    private static func emphasis(_ n: Int, _ ns: NSString, _ sel: NSRange, marks: String = "*_") -> Change {
        let marker = String(repeating: marks.first!, count: n), selected = ns.substring(with: sel)
        // Markers right outside the selection (or around the cursor): take them away.
        for c in marks.utf16 {
            var before = 0, after = 0
            while sel.location - before > 0, ns.character(at: sel.location - before - 1) == c { before += 1 }
            while NSMaxRange(sel) + after < ns.length, ns.character(at: NSMaxRange(sel) + after) == c { after += 1 }
            if carries(n, min(before, after)) {
                return Change(range: NSRange(location: sel.location - n, length: sel.length + 2 * n), text: selected,
                              selection: NSRange(location: sel.location - n, length: sel.length))
            }
        }
        guard !selected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            let at = NSMaxRange(sel)
            return Change(range: NSRange(location: at, length: 0), text: marker + marker, selection: NSRange(location: at + n, length: 0))
        }
        // Each line on its own (emphasis never spans lines), list and quote markers and spaces outside.
        let atLineStart = sel.location == 0 || ns.character(at: sel.location - 1) == 10
        let lines = selected.components(separatedBy: "\n").enumerated().map { i, line -> (head: String, core: String, tail: String) in
            let p = i > 0 || atLineStart ? (linePrefix.groups(line)?[0] ?? "") : ""
            let rest = String(line.dropFirst(p.count))
            let core = rest.trimmingCharacters(in: .whitespaces)
            guard !core.isEmpty, let r = rest.range(of: core) else { return (line, "", "") }
            return (p + rest[..<r.lowerBound], core, String(rest[r.upperBound...]))
        }
        let cores = lines.map(\.core).filter { !$0.isEmpty }
        let unwrap = cores.allSatisfy { core in
            guard let c = core.first, marks.contains(c) else { return false }
            let r = min(core.prefix(while: { $0 == c }).count, core.reversed().prefix(while: { $0 == c }).count)
            return core.count > 2 * r && carries(n, r)
        }
        var out = "", first: NSRange?
        for (i, l) in lines.enumerated() {
            if i > 0 { out += "\n" }
            out += l.head
            guard !l.core.isEmpty else { continue }
            let core = unwrap ? String(l.core.dropFirst(n).dropLast(n)) : l.core
            let start = (out as NSString).length + (unwrap ? 0 : n)
            out += unwrap ? core : marker + core + marker
            if first == nil { first = NSRange(location: sel.location + start, length: (core as NSString).length) }
            out += l.tail
        }
        let whole = NSRange(location: sel.location, length: (out as NSString).length)
        return Change(range: sel, text: out, selection: cores.count == 1 ? first ?? whole : whole)
    }

    /// Indentation, quote markers and a list or heading marker at the start of a line.
    private static let linePrefix = NSRegularExpression(constant: "^[ \\t]*(?:>[ \\t]?)*(?:[-*+] +|[0-9]{1,3}[.)] +|#{1,4} +)?")
    private static let listMarker = NSRegularExpression(constant: "^(?:([-*+])|[0-9]{1,3}[.)]) +")
    private static let headingMarker = NSRegularExpression(constant: "^(#{1,6}) +")
    private static let quoteMarker = NSRegularExpression(constant: "^> ?")

    /// The selected lines, whole, without the break after the last one (whole lines selected with their break: not the next line too).
    private static func wholeLines(_ ns: NSString, _ sel: NSRange) -> NSRange {
        let ends = sel.length > 0 && ns.character(at: NSMaxRange(sel) - 1) == 10
        var range = ns.lineRange(for: NSRange(location: sel.location, length: sel.length - (ends ? 1 : 0)))
        if range.length > 0, ns.character(at: NSMaxRange(range) - 1) == 10 { range.length -= 1 }
        return range
    }

    /// The selected lines between ``` lines; off again when they are fenced already (the fences selected or right around them).
    private static func fence(_ ns: NSString, _ sel: NSRange) -> Change {
        let range = wholeLines(ns, sel), text = ns.substring(with: range)
        func isFence(_ r: NSRange) -> Bool { ns.substring(with: r).trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("```") }
        let ls = text.components(separatedBy: "\n")
        if ls.count > 1, let f = ls.first, let l = ls.last, isFence(NSRange(location: range.location, length: (f as NSString).length)),
           isFence(NSRange(location: NSMaxRange(range) - (l as NSString).length, length: (l as NSString).length)) {
            let inner = ls.dropFirst().dropLast().joined(separator: "\n")
            return Change(range: range, text: inner, selection: NSRange(location: range.location, length: (inner as NSString).length))
        }
        if range.location > 0, NSMaxRange(range) < ns.length {
            let before = ns.lineRange(for: NSRange(location: range.location - 1, length: 0))
            let after = ns.lineRange(for: NSRange(location: NSMaxRange(range) + 1, length: 0))
            if isFence(before), after.length > 0, isFence(after) {
                let out = text + (ns.character(at: NSMaxRange(after) - 1) == 10 ? "\n" : "")
                return Change(range: NSUnionRange(before, after), text: out, selection: NSRange(location: before.location, length: range.length))
            }
        }
        return Change(range: range, text: "```\n" + text + "\n```", selection: NSRange(location: range.location + 4, length: range.length))
    }

    /// A line marker (`marker(n)` for the n-th filled line: "- ", "1. ", "## ") on the selected lines, blank lines left alone; off again
    /// when all already carry that kind (`same`). Another marker of `rx` is replaced: a bullet becomes a number, an H1 an H2, and back.
    private static func lines(_ ns: NSString, _ sel: NSRange, _ rx: NSRegularExpression, _ same: ([String]) -> Bool,
                              marker: (Int) -> String) -> Change {
        let range = wholeLines(ns, sel)
        let lines = ns.substring(with: range).components(separatedBy: "\n")
        let filled = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let off = !filled.isEmpty && filled.allSatisfy { rx.groups($0).map(same) ?? false }
        var number = 0
        let out = lines.map { line -> String in
            if !filled.isEmpty && line.trimmingCharacters(in: .whitespaces).isEmpty { return line }
            let bare = String(line.dropFirst(rx.groups(line)?[0].count ?? 0))
            if off { return bare }
            number += 1
            return marker(number) + bare
        }.joined(separator: "\n")
        let delta = ((out.components(separatedBy: "\n").first ?? "") as NSString).length - ((lines.first ?? "") as NSString).length
        let selection = sel.length == 0 ? NSRange(location: max(range.location, sel.location + delta), length: 0)
            : NSRange(location: range.location, length: (out as NSString).length)
        return Change(range: range, text: out, selection: selection)
    }
}
