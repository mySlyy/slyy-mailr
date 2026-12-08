import Foundation
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Images and files that come into the writer by ⌘V or drag and drop, not the attach button: a screenshot copied to the clipboard (⌃⇧⌘4),
/// an image copied in Preview, Safari or Slack, an image dragged from a browser. The text editors are plain text and take none of these.
enum ClipboardAttachment {
    /// What ⌘V in the mail text does with what is on the clipboard.
    enum Kind: Equatable {
        /// Files copied in the Finder (with their name as text and their icon as image): the files are attached.
        case files
        /// Image data without text (or only with the image's web address, as browsers copy it): attached as an image.
        case image
        /// Anything with text (also text with a picture of it, as Word and Pages copy): pasted as text, as before.
        case text
    }

    static func kind(of types: [String]) -> Kind {
        let utis = types.compactMap { UTType($0) }
        if utis.contains(where: { $0.conforms(to: .fileURL) }) { return .files }
        guard pick(types) != nil else { return .text }
        // "Copy Image" in a browser also puts the image's address on the clipboard, as text: the image wins.
        let web = utis.contains { $0.conforms(to: .url) }
        return utis.contains(where: { $0.conforms(to: .plainText) }) && !web ? .text : .image
    }

    /// The image type to take from what is offered, and whether it becomes PNG first. PNG, JPEG and GIF go as they are (a photo as PNG
    /// would be several times larger, a GIF would stop moving); TIFF (Preview, Safari, Mac screenshots), HEIC and other types become PNG.
    static func pick(_ types: [String]) -> (type: String, convert: Bool)? {
        for keep in [UTType.png, .jpeg, .gif] { if let t = types.first(where: { UTType($0) == keep }) { return (t, false) } }
        if let t = types.first(where: { UTType($0)?.conforms(to: .image) == true }) { return (t, true) }
        return nil
    }

    /// "Pasted image 1.png", "Pasted image 2.png", …: the first number not taken by an attachment of the mail.
    /// A name the source suggests (a dragged image's file name) is kept, with the extension of the data sent.
    static func filename(base: String, suggested: String? = nil, ext: String, existing: [String]) -> String {
        if let s = suggested.map({ ($0 as NSString).deletingPathExtension.trimmingCharacters(in: .whitespacesAndNewlines) }), !s.isEmpty {
            return "\(s).\(ext)"
        }
        var n = 1
        while existing.contains("\(base) \(n).\(ext)") { n += 1 }
        return "\(base) \(n).\(ext)"
    }

    /// The image data to attach, of the type `pick` chose: converted to PNG when `convert` says so; nil if it can't be
    /// read as an image. Converting a large TIFF takes a moment: call it off the main thread.
    static func image(_ data: Data, type: String, convert: Bool) -> (data: Data, type: UTType)? {
        guard convert else { return (data, UTType(type) ?? .png) }
        #if os(macOS)
        guard let png = NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:]) else { return nil }
        #else
        guard let png = UIImage(data: data)?.pngData() else { return nil }
        #endif
        return (png, .png)
    }

    static func fileExtension(_ type: UTType) -> String { type == .jpeg ? "jpg" : type.preferredFilenameExtension ?? "png" }
}

#if os(macOS)
/// ⌘V of copied rich text into my text (see `ComposeView.pasteRichText`): bold, italic, links, lists and headings (a clearly larger bold
/// paragraph, as HTML h1 … h3) become the Markdown the writer sends. Line breaks stay; markers never go around spaces; nothing is escaped.
enum RichTextMarkdown {
    static func markdown(_ s: NSAttributedString) -> String {
        let ns = s.string as NSString, all = NSRange(location: 0, length: ns.length)
        var sizes: [CGFloat: Int] = [:], lines: [String] = [], number = 0
        s.enumerateAttribute(.font, in: all) { f, r, _ in sizes[(f as? NSFont)?.pointSize ?? 12, default: 0] += r.length }
        let base = sizes.max { $0.value < $1.value }?.key ?? 12 // the body text's size: the most characters have it
        ns.enumerateSubstrings(in: all, options: [.byLines, .substringNotRequired]) { _, line, _, _ in
            var r = line, prefix = ""
            if r.length > 0, let list = (s.attribute(.paragraphStyle, at: r.location, effectiveRange: nil) as? NSParagraphStyle)?.textLists.last {
                // The list's own marker ("\t•\t", "\t1.\t") is in the text: it makes way for the Markdown one.
                let marker = (ns.substring(with: r) as NSString).range(of: "^\t?[^\t]*\t", options: .regularExpression)
                if marker.location != NSNotFound { r = NSRange(location: r.location + marker.length, length: r.length - marker.length) }
                number = list.marker(forItemNumber: 1) != list.marker(forItemNumber: 2) ? number + 1 : 0
                prefix = number > 0 ? "\(number). " : "- "
            } else { number = 0 }
            var runs: [(text: String, bold: Bool, italic: Bool, link: String?, size: CGFloat)] = []
            s.enumerateAttributes(in: r) { a, rr, _ in
                let font = a[.font] as? NSFont, traits = font?.fontDescriptor.symbolicTraits ?? []
                let run = (text: ns.substring(with: rr), bold: traits.contains(.bold), italic: traits.contains(.italic),
                           link: (a[.link] as? URL)?.absoluteString ?? a[.link] as? String, size: font?.pointSize ?? base)
                if let last = runs.last, (last.bold, last.italic, last.link) == (run.bold, run.italic, run.link) { runs[runs.count - 1].text += run.text } else { runs.append(run) }
            }
            let shown = runs.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }, size = shown.first?.size ?? 0
            let heading = prefix.isEmpty && !shown.isEmpty && shown.allSatisfy { $0.bold } && size >= base * 1.15
            if heading { prefix = String(repeating: "#", count: size >= base * 1.8 ? 1 : size >= base * 1.4 ? 2 : 3) + " " }
            let text = runs.map { run -> String in
                let core = run.text.trimmingCharacters(in: .whitespaces), mark = (run.bold && !heading ? "**" : "") + (run.italic ? "*" : "")
                guard !core.isEmpty, let at = run.text.range(of: core) else { return run.text }
                let md = mark + core + String(mark.reversed())
                return run.text.replacingCharacters(in: at, with: run.link.map { $0 == core ? md : "[\(md)](\($0))" } ?? md)
            }.joined()
            lines.append(prefix.isEmpty ? text : prefix + text.trimmingCharacters(in: .whitespaces))
        }
        return lines.joined(separator: "\n").replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
    }
}
#endif
